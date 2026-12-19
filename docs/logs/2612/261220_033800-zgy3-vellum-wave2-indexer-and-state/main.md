---
run_id: 261220_033800-zgy3
span_id: main
parent_span: none
model: Gemini
started_at: '2026-12-20T02:58:00+08:00'
status: done
worklog: ['261220']
continues: 261220_023000-zgy2
affected_projects: ['Vellum']
tags: [architecture, ssot, performance, fail-closed, invariants, testing]
ended_at: '2026-12-20T03:38:00+08:00'
---

# vellum-wave2-indexer-and-state

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 03:05:00 | Wave 2 全链路静态审计与六项缺陷/瓶颈定位

基于 `main`（`9668465`）创建隔离工作树 `tmp/wt-261220-wave2-arch`（分支 `refactor/261220-wave2-arch`），对 `Sources/VellumCore`（`ResearchDocumentIndexer.swift`、`PageStructuralOps.swift`、`VellumFileSafety.swift`）与 `Sources/Vellum/Models` + `Services` 全量 15 个非视图模块（基线 `5,946` 行，`242,380` B）进行交叉审计，定位六项架构级缺陷与性能瓶颈：

1. **非零 `cropBox` 与旋转页切片失真（`W2-B1`）**：`copyAreaAnnotationAsPNG` 与 `copyAreaAnnotationAsPDFSlice` 直接将原始 `annotation.bounds` 平移后调用 `page.draw(with: .cropBox)`，在 `cropBox.origin != .zero` 或旋转 `{90°, 180°, 270°}` 页面输出空白或错位区域，且与 `HoverPeek`、`DocumentExport` 重复维护三套 CoreGraphics 渲染代码；
2. **导出与持久化绕过原子安全层（`W2-B2`）**：PDF 导出、提取页面、批注 Markdown 导出以及 `PositionStore`/`BookmarkStore` 直接写盘，未走 `VellumFileSafety` 路径遍历/父目录符号链接校验与同目录暂存原子替换，且 `rotateSelectedPages` 手写 `(r + delta + 360) % 360` 在 `delta < -360` 时产生负余数；
3. **已知目标页跳转退化为全书 $O(P)$ 搜索（`W2-B3`）**：`jumpToResearchOccurrence(pageIndex:token:)` 已知精确页码却调用 `doc.findString` 扫描整本 PDF；
4. **学术索引语法分裂、内联散文抢占与 7 遍回溯正则（`W2-B4`）**：`ResearchDocumentIndexer` 独立维护 7 条全文回溯正则（100 页耗时 `35.27 ms`），折行散文 `"Figure 2 shows..."` 与前文 `"Eq. (5)"` 会抢占并屏蔽后续页面的真实定义；
5. **阅读器状态转换散落与旧文档悬停卡片泄漏（`W2-B5`）**：`openFile` 在用户确认未保存修改弹窗前提前篡改状态与历史栈，且 PDF 打开、热重载、分屏同步与 `cleanup()` 漏调 `dismissHoverPeek()`；
6. **SyncTeX 反向搜索缺少源码沙箱与配置外置（`W2-B6`）**：`SyncTeXService` 硬编码编辑器与 `synctex` 路径，且直接对 `.synctex.gz` 返回路径调用 `NSWorkspace.shared.open`，缺少扩展名与目录包拦截。

## 03:25:00 | 公共下沉、表驱动收敛与零回溯单遍索引实现

按单一真相源（SSOT）与零硬编码原则重构 15 个模块：

- **`VellumFileSafety` 统一原子写盘与路径沙箱**：收敛 `validateTargetURL`（修复 `URL(fileURLWithPath:relativeTo:)` 在无尾斜杠目录上的父级截断问题并覆盖父目录符号链接逃逸）、`atomicWriteValidatedBytes`、`atomicWriteValidatedDocument`、`atomicWriteUTF8Text`、`validateSyncTeXSourcePath` 与 `resolveExecutable`（支持 `VELLUM_SYNCTEX_BIN`、`VELLUM_EDITOR_BIN` 与 `$PATH`）；
- **`PageStructuralOps` 统一页面代数与直立双射切片渲染**：整合全部纯内存页面操作、跨页链接预热目标发现与 `renderUprightCGImage` / `renderRawSliceCGImage` / `renderRawSliceVectorPDF`；
- **`ResearchDocumentIndexer` 零回溯 UTF-16 单遍扫描**：以行前缀字符门控复用 `AcademicLayoutGrammar.formalCaptionHeader`，实现 Tier-1 右端独立公式覆盖 Tier-2 内联提及的双层优先级，用 UTF-16 `(` / `[` 锚点直接分发缩略语与文献引用桶，并下沉单页 $O(1)$ `findFirstSelectionOnPage`；
- **`Models` & `Services` 状态机与存储收敛**：抽离 `DebouncedDocumentMapStore`（支持 `VELLUM_DATA_DIR` / `XDG_DATA_HOME`）统一 `PositionStore` 与 `BookmarkStore`；`AppSettings.AnnotationColor` 直接委托 `VellumCore.AnnotationPaletteSlot` 与 `AnnotationPaletteCodec`；`ReaderState` 建立 `installPDFDocument` 与 `teardownTransientOverlays` 显式转换函数，并移除 5 个零引用死函数。12 个应用层状态与服务文件由 `5,259` 行降至 `3,491` 行（`-33.62%`），全 15 模块由 `5,946` 行降至 `4,443` 行（`-25.28%`）。

## 03:36:00 | Phase 8 形式化属性测试与数量级提速实证

新增 `references/document-indexer-and-state-invariants.md`，同步 `AGENTS.md` 测试组数为 `28 组`，并在 `tests/VellumCoreTests/ArchitectureInvariantTests.swift` 固化 5 组 `Phase8` 套件：

1. `Phase8/PageAlgebraPermutationAndGroupHomomorphism(300 trials)`：验证页面多重集守恒、子集与补集保序、`moveChangesOrder` 充要等价性及任意跨圈负角 $\mathbb{Z}_4$ 旋转群同态；
2. `Phase8/UprightSliceExportCropBoxAndRotationInvariance`：在 `cropBox = (50, 60, 400, 600)` 及 `{0°, 90°, 180°, 270°}` 四种旋转下验证光栅 PNG 与矢量 PDF 切片精确命中目标暗色块；
3. `Phase8/FileSafetyAtomicExportsAndSyncTeXSandbox`：验证父目录符号链接逃逸拒止、空文档写盘失败零损毁、无残留 `.vellum-stage-*` 及 `.app`/`.command`/`..` SyncTeX 沙箱拦截；
4. `Phase8/ResearchIndexerFormalPrecedenceAndProperties(200 trials)`：验证形式图注/罗马表/右端公式对折行散文与前文提及的优先级覆盖、缩略语首定义唯一性及引用区间展开上界；
5. `Phase8/SinglePageTokenJumpO1SpeedupBenchmark`：100 页学术索引由 `35.27 ms` 降至 `2.37 ms`（`14.9x` 提速），120 页 PDF 24 次目标页词元定位由 `211.53 ms` 降至 `0.224 ms`（`944.4x` 提速）。`28 passed, 0 failed`，零编译器告警。

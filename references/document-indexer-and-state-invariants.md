# Vellum 文档索引、页面代数、原子安全与阅读器状态机形式化不变量契约

本文档作为 Wave 2 核心模块（`Sources/VellumCore/ResearchDocumentIndexer.swift`、`PageStructuralOps.swift`、`VellumFileSafety.swift` 以及 `Sources/Vellum/Models/` 与 `Services/`）的单一架构契约，与 `tests/VellumCoreTests/ArchitectureInvariantTests.swift`（`Phase8`）严格一一对应。

## 1. 页面重排置换守恒与 $\mathbb{Z}_4$ 旋转群同态（`PageStructuralOps`）

- **多重集与相对序守恒**：对任意页数 $N \ge 2$、选中下标集合 $S \subseteq \{0, \dots, N-1\}$ 与目标槽位 $d \in \mathbb{Z}$，`reorderPages(in:selectedIndices:to:)` 满足：
  1. 页面对象身份多重集严格守恒：$\text{Set}(\text{Pages}_{\text{after}}) = \text{Set}(\text{Pages}_{\text{before}})$ 且 $|\text{Pages}_{\text{after}}| = N$。
  2. 移动子集 $S$ 与补集 $\{0, \dots, N-1\} \setminus S$ 各自内部的先后相对顺序严格保持不变。
  3. **精确变更判定等价律**：`moveChangesOrder(pageCount:selectedIndices:to:) == true` 当且仅当重排后的页面序列不等于恒等序列 $[p_0, \dots, p_{N-1}]$（消除无意义快照压栈）。
- **$\mathbb{Z}_4$ 旋转群同态**：对任意整数圈旋转增量 $\Delta_1, \Delta_2 \in 90\mathbb{Z}$（含跨多圈负角如 $-450^\circ$），`rotatePages` 通过 `UprightPageSpace.normalizeRotation` 满足结合同态 $R(\Delta_2) \circ R(\Delta_1) = R(\Delta_1 + \Delta_2)$ 与严格可逆律 $R(-(\Delta_1 + \Delta_2)) \circ R(\Delta_1 + \Delta_2) = \text{id}$。

## 2. 区域切片导出的非零 `cropBox` 与旋转不变性（`PageStructuralOps`）

- **成立条件**：PDFKit 中 `PDFAnnotation.bounds` 定义于原始 `.cropBox` 坐标系 $B = [x_0, x_0 + W] \times [y_0, y_0 + H]$，而 `PDFPage.draw(with: .cropBox, to:)` 渲染于直立显示空间 $U_\theta = [0, W_\theta] \times [0, H_\theta]$（$\theta \in \{0, 90, 180, 270\}$）。
- **不变量**：`renderRawSliceCGImage`（高清 PNG 导出）与 `renderRawSliceVectorPDF`（单页矢量 PDF 切片导出）均先通过双射 $U = \text{UprightPageSpace}(page).\text{toUpright}(R_{\text{raw}}) \cap U_\theta$ 变换后再执行画布平移 `(-U.minX, -U.minY)`，确保在 $x_0 \neq 0 \lor y_0 \neq 0$ 及 $\theta \in \{0, 90, 180, 270\}$ 下光栅与矢量切片像素/几何中心 100% 命中目标区域。

## 3. 失败闭合原子落盘与 SyncTeX 源码沙箱（`VellumFileSafety`）

- **原子替换不变量**：所有文档保存、页面提取（`atomicWriteValidatedDocument`）、批注 Markdown 导出（`atomicWriteUTF8Text`）、图像导出及元数据 JSON 持久化（`atomicWriteValidatedBytes`）统一遵循：
  1. 原始路径分量含 `..`、扩展名不在白名单、或父目录/目标符号链接解析逃逸出 `allowedRoot` 时立即拒止，零磁盘副作用。
  2. 先写入同目录唯一暂存文件 `.vellum-stage-<uuid>.<ext>` 并校验落盘字节数等于内存缓冲区长度，校验通过后调用 `replaceItemAt` 原子替换；任一环节失败时 `defer` 自动清理暂存文件，原目标文件保持字节级零损毁。
- **SyncTeX 反向搜索沙箱（`validateSyncTeXSourcePath`）**：解析不可信 `.synctex.gz` 返回的 `Input:` 路径时，严格拒止含 `..` 分量、目录包（如 `.app`）及非文稿源码扩展名（仅放行 `tex/sty/cls/bib/bst/ltx/dtx/ins/typ/md/qmd/rmd/rnw/txt` 普通文件），阻断恶意 `.synctex.gz` 诱导 `NSWorkspace.open` 执行任意可执行包。

## 4. 锚点驱动单遍学术索引与形式定义优先律（`ResearchDocumentIndexer`）

- **形式定义优先不变量**：
  1. **图表标题与内联散文隔离**：共享 `AcademicLayoutGrammar.formalCaptionHeader` 语法真源，折行至行首的正文散文（如 `"Figure 2 shows that..."`、`"Table 1 lists..."`）被严格拒绝，绝不抢占后续页面的真实图注/表注，同时原生覆盖罗马数字表（`Table I`–`XII`）、补充图表与中英文编号。
  2. **双层公式优先级**：右端对齐的独立显示公式编号（Tier-1）严格覆盖前文出现的内联提及（Tier-2，如 `"As shown in Eq. (5)..."`）；仅当全文不存在对应 Tier-1 定义时保留 Tier-2 条目作为兜底索引。
  3. **缩略语首定义唯一性与停用词隔离**：每个缩略语仅保留全书首次合法定义页，`PDF/URL/HTTP/DOI` 等停用词恒不入表；文献引用区间 `[a-b]` 仅在 $1 \le a \le b \land b - a \le 25$ 时展开。
- **单页 $O(1)$ 定位等价律（`findFirstSelectionOnPage`）**：已知目标页码 `pageIndex` 的索引跳转仅在该页文本执行 `NSString.range(of:)` + `page.selection(for:)`，与全书 $O(P)$ `PDFDocument.findString` 在目标页的首个命中语义等价，消除跨百页全书扫描开销。

## 5. 阅读器显式状态流转与悬停卡片隔离（`ReaderState`）

- **前置校验零脏写**：`openFile` 必须在目标文件校验与 `PDFDocument` 解析成功、且 `confirmDiscardOrSaveIfDirty()` 确认放行之后才修改任何 `@Published` 属性或重置 `NavigationHistoryStack`；用户点击“取消”时当前会话状态与历史栈保持 100% 原状。
- **瞬态浮层闭合清理**：`openFile`（PDF 与科研素材双分支）、`reloadCurrentDocumentPreservingPosition`、`applySiblingDocumentUpdate` 与 `cleanup` 统一经由 `teardownTransientOverlays` 递增 `hoverPeekGeneration` 并取消未决防抖任务，杜绝旧文档悬停卡片泄漏至新文档视图。

## 6. 外置环境契约补充（Wave 2）

| 外置参数 | 作用范围 | 默认回退行为 |
| --- | --- | --- |
| `VELLUM_DATA_DIR` / `XDG_DATA_HOME` | `PositionStore` 与 `BookmarkStore` 元数据存储根目录 | `~/Library/Application Support/Vellum` |
| `VELLUM_SYNCTEX_BIN` | `SyncTeXService` 反向搜索 `synctex` 可执行文件路径 | 依次检索 `$PATH` 与标准 TeX Live / Homebrew 路径 |
| `VELLUM_EDITOR_BIN` | `SyncTeXService` 自定义源码跳转编辑器 CLI 路径 | 按偏好检索 `$PATH` 与 Cursor / VS Code / Zed / 系统打开 |

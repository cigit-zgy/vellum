# 2026-12-20 Wave 3 视图交互层、拖拽二分索引、零分配命令面板与投稿预检直立几何重构收官日志

- **执行时间**：2026-12-20 04:26:00 +08:00
- **隔离分支与工作树**：`refactor/261220-wave3-views`（相对工作树 `tmp/wt-261220-wave3-views`，基线 `main @ f066353`）
- **目标范围**：
  1. 对 `Sources/Vellum/Views/*.swift` 与 `Sources/Vellum/VellumApp.swift`（共 14 个模块，基线 `8,327` 行 / `369,573` B）实施单一真相源下沉、死代码清除、显式状态机建模与零分号结构性瘦身；
  2. 审计并加固剩余 `Sources/VellumCore` 模块（`PDFPreflightEngine`、`VisualDiffEngine`、`ScientificAssetInspector`、`NavigationHistoryStack`）；
  3. 提取形式化不变量并以 `Phase9` 属性测试与实测基准固化至 `33 / 33` 套件。

## 1. 结构性瘦身与公共下沉实测对比

- **视图与应用入口层（14 个文件，零分号压行）**：由 **`8,327` 行（`369,573` B）** 收敛至 **`5,905` 行（`282,526` B）**，净消减 **`2,422` 行（`-29.09%`）**：
  - `PageThumbnailsView.swift`：`707` -> `296` 行（`-58.13%`）
  - `SidebarView.swift`：`889` -> `519` 行（`-41.62%`）
  - `VellumApp.swift`：`514` -> `317` 行（`-38.33%`）
  - `LiquidGlassModifier.swift`：`266` -> `182` 行（`-31.58%`）
  - `ScientificAssetView.swift`：`279` -> `203` 行（`-27.24%`）
  - `ResearchIndexView.swift`：`414` -> `304` 行（`-26.57%`）
  - `PageDragReorder.swift`：`606` -> `454` 行（`-25.08%`，并承载侧栏与缩图清单共用的 `PageDragSessionController` 与无泄漏 `ThumbnailImageCache`）
  - `PreflightSheetView.swift`：`206` -> `156` 行（`-24.27%`）
  - `CommandPaletteView.swift`：`366` -> `278` 行（`-24.04%`）
  - `VellumPDFView.swift`：`1,177` -> `895` 行（`-23.96%`）
  - `AnnotationOverlays.swift`：`391` -> `302` 行（`-22.76%`）
  - `PreferencesView.swift`：`244` -> `190` 行（`-22.13%`）
  - `ContentView.swift`：`1,828` -> `1,434` 行（`-21.55%`）
  - `PureFullScreenBridge.swift`：`440` -> `375` 行（`-14.77%`）
- **`VellumCore` 新增纯几何与交互内核**：
  - `Sources/VellumCore/PageDragGeometry.swift`（`369` 行）：统一 `ReaderSidebarMetrics`、`PageDragLayoutIndex`、`PageDragHitTest`、`PageDragReflow`（委托 `PageStructuralOps.previewOrder`）与 `TabDragReflow`。
  - `Sources/VellumCore/ViewportInteractionGeometry.swift`（`361` 行）：统一 `LiquidGlassMetrics`、`ViewportOverlayGeometry`、`HoverPeekCardLayout`、`LinkPhraseWindowGeometry` 与 `ScrollChromeTracker`。
- **三轮重构全仓累计体量**：全仓 `Sources/` 由 `21,860` 行收敛至 `15,792` 行（净减 `6,068` 行，`-27.76%`）。

## 2. 根治的 7 项缺陷与数量级加速实测（Release 模式）

1. **W3-BUG1 / W3-B1（目录滚动同步 $O(|T| \cdot P) \to O(\log |T|)$ 与 `⌘[` 历史漏记）**：
   - `ReaderState.rebuildOutlineIndex` 建树时以 `[ObjectIdentifier: Int]` 单遍解析页码并缓存 `OutlineSyncIndex`，点击统一走 `navigateToDestination`（消毒 `/XYZ null` 并记录历史）。
   - 实测（180 页 PDF、120 节目录、200 次滚动同步）：`0.77 ms` -> `0.025 ms`（**`30.9x` 提速**）。
2. **W3-BUG5 / W3-B2（拖拽重排二分命中索引与滚动平移代数对消）**：
   - 消除每帧 `shiftedBaseFrames` 字典重分配与行聚类三重排序，改为 `PageDragLayoutIndex` 二分查找。
   - 实测（240 页二维缩图清单、400 次含边缘自动滚动的拖拽采样）：`7.73 ms` -> `0.050 ms`（**`154.8x` 提速**）。
3. **W3-B3（`⌘K` 命令面板零分配 UTF-8 字节扫描）**：
   - `PreparedCommandPaletteCatalog` 预编码 NFC 小写 UTF-8 字节序列并单遍识别前缀、词界与子串，消除 ICU `CFString` 桥接。
   - 实测（124 项目录与命令、16 次连续按键检索）：`9.14 ms` -> `0.476 ms`（**`19.2x` 提速**）。
4. **W3-BUG2 / W3-B4（120Hz 指针移动链接命中缓存与空白区静默）**：
   - `InteractivePDFView` 缓存已命中链接批注及双栏跨行短语提取结果，空白区移动零回调分配。
5. **W3-BUG3（`ThumbnailImageCache` 元数据字典无限增长泄漏）**：
   - 删除永不清理的 `bucketKeysByPage`，改为 5 档固定分辨率桶 $O(1)$ 查询。
6. **W3-BUG4（`280pt` 窄分屏窗格下批注与悬停气泡右缘溢出裁切）**：
   - `ViewportOverlayGeometry.clampOverlayCenter` 在浮层宽于容器可用内宽时严格对称居中。
7. **W3-BUG6 & W3-BUG7（模态表单 `Esc` 误退全屏、非零 `cropBox`/旋转页面双盲展平裁切及 Quartz `/Producer` 系统构建号指纹泄漏）**：
   - `PureFullScreenBridge` 检测 `window.attachedSheet != nil` 放行表单事件，并按严格栈序处理 `Esc`；
   - `PDFPreflightEngine` 与 `VisualDiffEngine` 统一接入 `UprightPageSpace`，并以等长空格原地抹除 Quartz `/Producer (...)` 系统指纹，保持 `xref` 字节偏移零改动且 `hasIdentifyingMetadata == false`。

## 3. 验证闭环

- 执行命令：`BIN_DIR=$(swift build --disable-sandbox -c release --show-bin-path) && swift build --disable-sandbox -c release && "$BIN_DIR/VellumTestRunner"`
- 实测结果：编译零错误、零源码警告，**`=== Summary: 33 passed, 0 failed ===`**。

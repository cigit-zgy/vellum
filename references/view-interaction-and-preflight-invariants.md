# Vellum 视图交互几何、拖拽置换索引与投稿预检不变量契约（Wave 3）

本文档定义 `Sources/VellumCore/PageDragGeometry.swift`、`Sources/VellumCore/ViewportInteractionGeometry.swift`、`Sources/VellumCore/NavigationHistoryStack.swift`、`Sources/VellumCore/PDFPreflightEngine.swift`、`Sources/VellumCore/VisualDiffEngine.swift` 与 `Sources/Vellum/Views/*` 之间的单一真相源（SSOT）形式化不变量、复杂度上界及安全闭合条件。所有不变量均由 `tests/VellumCoreTests/ArchitectureInvariantTests.swift`（`Phase9`）自动化属性测试与性能基准强制守护。

## 1. 页面拖拽置换同源性与二分命中索引（`PageDragGeometry`）

1. **预览顺序与提交顺序同源双射（Preview-Commit Permutation Bijection）**：
   - `PageDragReflow.previewOrder(pageCount:moving:to:)` 直接委托 `PageStructuralOps.previewOrder`，与落盘重排 `PageStructuralOps.reorderPages` 共享唯一归一化计划 `normalizedMovePlan(pageCount:selectedIndices:destinationSlot:)`。
   - 对任意 $N \ge 1$、任意子集 $M \subseteq \{0, \dots, N-1\}$ 及任意目标槽位 $s \in \mathbb{Z}$，输出恒为 $\{0, \dots, N-1\}$ 上的双射置换，且严格保持 $M$ 与 $\{0, \dots, N-1\} \setminus M$ 各自的内部相对次序；`moveChangesOrder` 为真当且仅当该置换不等于恒等置换。
2. **滚动平移代数对消与零字典拷贝（Scroll-Delta Algebraic Cancellation）**：
   - 对非拖拽页 $i \notin M$ 及其预览槽位 $j = \pi^{-1}(i)$，实时避让位移满足：
     $$\Delta y_{i \to j} = (y_j - \Delta_{\text{scroll}}) - (y_i - \Delta_{\text{scroll}}) = y_j - y_i$$
   - 因此拖拽滚动期间无需在每帧复制偏移字典（消除历史 $O(N)$ `shiftedBaseFrames` 堆分配），仅需在命中查询时执行 $O(1)$ 坐标平移 $y_{\text{doc}} = y_{\text{view}} + \Delta_{\text{scroll}}$，并在 `landingGapRect` 输出时对单矩形施加 $-\Delta_{\text{scroll}}$。
3. **预排序布局索引对数命中（`PageDragLayoutIndex`）**：
   - 拖拽开始时一次性构建不可变 `PageDragLayoutIndex`：一维侧栏按 `midY` 二分查找（$O(\log N)$），二维缩图清单先对视觉行均值 `meanMidY` 二分定位最近行、再在行内按 `midX` 二分查找（$O(\log R + \log C)$）；240 页网格 400 次拖拽与边缘自动滚动实测由 `7.73 ms` 降至 `0.050 ms`（`154.8x` 提速）。
4. **侧栏宽度钳位幂等律（Sidebar Clamping Idempotency）**：
   - `ReaderSidebarMetrics.width(for:availableWidth:)` 恒落在 `[152, 300]` 闭区间内，对 `requestedWidth` 单调非减且严格幂等：$f(f(w, a), a) = f(w, a)$。

## 2. 视口浮层对称钳位、目标点消毒与滚动迟滞状态机（`ViewportInteractionGeometry`）

1. **窄分屏对称居中与顶栏避让（Overlay Containment & Narrow-Pane Symmetry）**：
   - `ViewportOverlayGeometry.clampOverlayCenter` 统一接管 `HoverPeekOverlayCard`、`SelectionAnnotationBubble` 与 `EditAnnotationBubble` 的锚点定位（消除三处分叉实现及 280pt 分屏右缘裁切缺陷）：
     - 当 $W_{\text{card}} + 2m \le W_{\text{pane}}$ 时，浮层水平区间 $[c_x - W_{\text{card}}/2,\, c_x + W_{\text{card}}/2] \subseteq [m,\, W_{\text{pane}} - m]$；
     - 当 $W_{\text{card}} + 2m > W_{\text{pane}}$（窄分屏窗格）时，强制对称居中 $c_x = W_{\text{pane}} / 2$；
     - 垂直方向优先置于锚点上方，若侵入 `[0, topInset + m]` 顶栏区则自动翻转至下方或居中于可用视口 $[topInset + m,\, H_{\text{pane}} - m]$。
2. **`/XYZ null` 目标点失败闭合消毒（Destination Sanitization）**：
   - `sanitizeDestinationPoint(rawPoint:pageBounds:)` 将 `NaN`、`±Inf` 或 $|v| \ge 10^7$ 的未指定 PDF 坐标映射至 `cropBox` 左上角 `(box.minX, box.maxY)`，有限坐标钳位至 `cropBox` 内部；侧栏目录、`⌘K` 命令面板与正文内部链接共享 `ReaderState.navigateToDestination`，统一记录历史锚点并支持 `⌘[` 精确回退。
3. **双栏跨行短语窗口平移协变性（`LinkPhraseWindowGeometry`）**：
   - 跨行引用上下文探测矩形对任意非零 `cropBox.origin` 平移 $(\delta_x, \delta_y)$ 满足严格平移协变：$W(B + \delta, P + \delta) = W(B, P) + \delta$；`InteractivePDFView` 对同一链接批注缓存命中结果，使 120Hz 指针滑过同一链接时保持 $O(1)$ 零 `CGPDFPage` 重复提取。
4. **顶栏自动收起迟滞等价性（`ScrollChromeTracker`）**：
   - 在 `isFlipped == true` 与 `isFlipped == false` 两种 AppKit 文档坐标系下输出恒等；顶部 `<= 24pt` 强制展开，向下累计滚动 `>= 40pt` 且距顶 `> 64pt` 收起，向上累计回滚 `>= 20pt` 重新展开。

## 3. 预构建目录同步索引与零分配 UTF-8 命令面板（`OutlineSyncIndex` · `PreparedCommandPaletteCatalog`）

1. **$O(P)$ 页表建树与 $O(\log |T|)$ 滚动联动**：
   - `ReaderState.rebuildOutlineIndex` 在打开文档与页面结构变更时以单遍 `[ObjectIdentifier: Int]` 哈希表解析全部 `OutlineNode.pageIndex`，消除滚动帧上 $O(|T| \cdot P)$ 的 `PDFDocument.index(for:)` 线性扫描；180 页 120 节目录 200 次滚动同步实测由 `0.77 ms` 降至 `0.025 ms`（`30.9x` 提速）。
2. **零分配 UTF-8 自同步字节匹配（`PreparedCommandPaletteCatalog`）**：
   - 预计算 NFC 归一化小写 UTF-8 字节数组，利用 UTF-8 自同步性质在单遍字节扫描中同时判定精确相等（`1200`）、前缀（`1000 - \Delta L`）、词界（空格/`-`/`/` 后匹配 `750`）与子串（`550`），消除 Foundation `String.contains` 的 ICU `CFString` 桥接与字符串插值分配；124 项面板连续 16 次按键检索由 `9.14 ms` 降至 `0.476 ms`（`19.2x` 提速），排序结果与旧基线 100% 等价。
3. **窗口级模态按键优先级闭合（`PureFullScreenBridge`）**：
   - 本地 `NSEvent` 键盘监听器在 `window.attachedSheet != nil` 时无条件放行系统模态表单事件；`Esc`（`keyCode == 53`）按 `CommandPalette -> ContactSheet -> AnnotationPopovers -> AreaSelection -> SearchBar -> PureFullScreen` 严格单层消解，绝不越级退出纯净全屏。

## 4. 投稿预检展平、系统指纹抹除与视觉差分直立不变量（`PDFPreflightEngine` · `VisualDiffEngine`）

1. **非零 `cropBox.origin` 与旋转页面无损展平**：
   - `PDFPreflightEngine` 与 `VisualDiffEngine` 统一通过 `UprightPageSpace(page:)` 获取直立尺寸 `[0, uprightW] x [0, uprightH]`，不叠加二次 `-cropBox.origin` 平移，确保裁边期刊页与 `{90°, 180°, 270°}` 横向图表页在双盲展平导出与像素级修订对比中零裁切、零重影错位。
2. **Quartz `/Producer` 系统构建号原地等长抹除**：
   - `PDFPreflightEngine.buildAnonymizedFlattenedPDFData` 在生成展平字节流后，将 Quartz 自动写入的 `/Producer (macOS Version ...)` 原地替换为 `()` 加等长 ASCII 空格填充，既保证 `xref` 交叉引用表字节偏移零变动并经 `VellumFileSafety.isValidPDFData` 复核，又确保导出稿件的 `hasIdentifyingMetadata == false`，彻底消除作者操作系统版本指纹泄漏。

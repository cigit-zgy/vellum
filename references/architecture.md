# Vellum 核心架构与几何不变量契约

## 1. 双层模块边界（`VellumCore` vs `Vellum`）

- `Sources/VellumCore/`：与 SwiftUI / 窗口生命周期解耦的纯算法与文档几何单一真相源（SSOT）。所有跨页引用解析、版面检测框融合、韦恩图式标注合并、像素级视觉差分、科研索引与原子文件写回逻辑均在此层实现，并由 `tests/VellumCoreTests/` 独立验证。
- `Sources/Vellum/`：基于 `AppKit` + `SwiftUI` Liquid Glass 的原生阅读器壳层，仅负责窗口标签组、120Hz 视口同步、手势分发与浮层渲染。

## 2. 跨内核坐标系与悬停裁剪不变量

1. **坐标系基准**：
   - `PDFPage.bounds(for: .cropBox)` 采用左下角原点（Bottom-Left Origin，单位 `pt`，`72 pt = 1 inch`）。
   - `Vision` / `CoreML` 归一化输出与位图栅格扫描采用左上角或归一化中心坐标，必须在 `DocLayoutCoreMLEngine` 边界一次性转换为页面 `cropBox` 点坐标。
2. **CoreML + MinerU Vector-Snap 融合流水线**：
   - 先由 `DocLayout-YOLO (1024×1024)` 提取 10 类语义候选框并执行跨栏/正文包裹误检剔除；
   - 再通过 `CGPDFScanner` 解析页面底层矢量路径（`re`/`m`/`l`/`c`/`S`/`f`）与 `Do` XObject 变换矩阵包围盒，结合双栏中缝（gutter）`PDFSelection` 文本跨度切分，将浮动体与完整图注/表注吸附至真实矢量边界；
   - 最后执行页眉/页脚/侧边水印硬裁剪（零豁免）并施加 `12.5 pt` 呼吸留白（独立公式采用波谷钳制的 `8.0 pt` 留白），按 **300 DPI (`4.17×`)** 超采样输出。
3. **多图表并列网格契约**：
   - `HoverPeekTargetClassifier.classifyMulti` 解析范围与并列交叉引用（如 `Figs. 2–4`、`Fig. 2 and 4`、`Tables 1–3`、`Equations (2) and (3)` 及混合引用），同图子面板（`Fig. 2a–c`）自动按基础编号去重，UI 层按单行最多 `3` 张卡片自适应换行排布。

## 3. 文件与导出安全边界

- 标注自动保存与双盲匿名导出统一走同卷临时文件 + `replaceItemAt` 原子替换（`VellumFileSafety`），并在热重载监听中抑制自写事件，杜绝半写损坏与视口闪烁。
- 独立 `.svg` 科研资产预览运行于 `default-src 'none'` 离线沙箱 `WKWebView`，入栈前剥离脚本与事件属性。

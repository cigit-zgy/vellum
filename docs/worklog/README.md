---
label: Worklog
card_format: 2
since: 2026-12-06
---

# Vellum 工作日志

## 主题清单

| Topic | 名称 | 说明 | 状态 | 首张卡片 |
| --- | --- | --- | --- | --- |
| [`native-reader-tabs`](topics/native-reader-tabs.md) | 原生阅读标签 | 阅读窗口、PDF 路由、原生标签组与配对分屏标签验证 | 已结束 | [261206](261206.md) |
| [`claude-ui`](topics/claude-ui.md) | Claude 风格界面 | 以 Preview 布局套用暖色阅读调色板并修复稳定签名、分屏关闭与导出缺陷 | 已结束 | [261208](261208.md) |
| [`preview-alignment`](topics/preview-alignment.md) | 预览原生对齐 | 跟随系统预览语义色、侧栏材质与纯文字菜单顺序，打通标签及缩略图拖拽重排 | 已结束 | [261209](261209.md) |
| [`vellum-ux-fixes`](topics/vellum-ux-fixes.md) | Vellum 交互与视觉精修 | 搜索精确匹配、Contact Sheet 缩放过渡、侧栏满宽圆角高亮与无边框页码浮层 | 已结束 | [261209](261209.md) |
| [`liquid-glass-reflow`](topics/liquid-glass-reflow.md) | 液态玻璃与实动重排 | 统一液态玻璃顶栏、下拉自动收起、滚动联动缩略图、实时避让重排与零水平边距画布 | 已结束 | [261210](261210.md) |
| [`coreml-hover-peek`](topics/coreml-hover-peek.md) | 端侧 CoreML 与 MinerU 矢量悬停预览 | 内置 INT8 DocLayout-YOLO 模型与 MinerU CGPDFScanner 矢量吸附内核，支持 300 DPI 超采样及多图表并列网格预览 | 活跃 | [261219](261219.md) |
| [`indexer-and-state-architecture`](topics/indexer-and-state-architecture.md) | 学术索引、原子安全与状态机架构收敛 | 统一零回溯 UTF-16 单遍学术索引、直立双射页面切片代数、失败闭合原子落盘沙箱与显式阅读器状态流转机 | 活跃 | [261220](261220.md) |
| [`repo-governance`](topics/repo-governance.md) | 仓库目录树与协作治理 | 按 skill-zgy 规范统一七目录结构、登记 SwiftPM 根目录例外、收拢构建产物并无损归档工作与运行日志 | 活跃 | [261220](261220.md) |
| [`psd-quicklook-and-compression`](topics/psd-quicklook-and-compression.md) | 原生 PSD 解码、Quick Look 扩展与压缩归档引擎 | 纯 Swift 有符号 `layerCount` PSD 复合解码、Finder 双 `.appex` 预览扩展与零外部依赖 PDF/PNG8/TIFF/SVG 压缩及多格式归档打包 | 活跃 | [261221](261221.md) |

## 月度索引

- [2026-12 月度索引](months/2612.md)

## 术语表

| 术语 | 定义 | 首次出现 |
| --- | --- | --- |
| `VellumCore` | 与 UI 解耦的纯 Swift 文档几何、版面推理、标注合并与安全文件操作核心库 | [261219](261219.md) |
| `MinerU Vector-Snap` | 基于 `CGPDFScanner` 矢量图元/XObject 包围盒与双栏中缝文本跨度切分的亚点级裁剪吸附内核 | [261220](261220.md) |
| `PSDCompositeDecoder` | 严格遵循 Adobe 有符号 `int16 layerCount` 规范的纯 Swift PSD 复合图像解码器，区分附加选区通道与真实透明通道 | [261221](261221.md) |
| `IndexedPNG8Quantizer` | 纯 Swift 确定性 256 色 RGBA Median-Cut PNG8 量化编码器，完整保留 `PLTE`/`tRNS` 半透明与 `pHYs` 物理 DPI | [261221](261221.md) |
| `PureArchiveCodec` | 基于系统 `libcompression` 的进程内 PKZIP 2.0（`.zip`）与 POSIX `ustar`（`.tar.gz` / `.tar.xz`）防路径穿越归档编解码器 | [261221](261221.md) |

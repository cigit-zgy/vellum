<div align="center">
  <img src="assets/icon.svg" width="108" height="108" alt="Vellum App Icon" />

  <h1>Vellum</h1>

  <p><strong>面向科研人员与 LaTeX / Typst 作者的 macOS 原生学术 PDF 及科研图表阅读器</strong></p>

  <p>
    <a href="../../../releases"><img src="assets/badge-release.svg" alt="Release v2.16.0" /></a>
    <img src="assets/badge-platform.svg" alt="Platform macOS 14.0+" />
    <img src="assets/badge-swift.svg" alt="Swift 6.0" />
    <img src="assets/badge-coreml.svg" alt="CoreML DocLayout-YOLO INT8" />
    <a href="../LICENSE"><img src="assets/badge-license.svg" alt="MIT License" /></a>
  </p>

  <p>
    <a href="../README.md">English</a> · <strong>简体中文</strong> · <a href="README.ja.md">日本語</a>
  </p>
</div>

## 简介

**Vellum** 是一款完全自包含、零外部依赖的 macOS 原生（`Swift 6` · `AppKit` · `PDFKit` · `CoreML`）学术 PDF 与科研图表阅读器，专为 Retina 与 5K 显示器上的高密度文献精读、稿件审校以及 LaTeX / Typst 实时编译写作打造。

它将 **macOS Preview 的原生渲染速度与系统级配色**、**macOS Liquid Glass 液态玻璃交互空间**、**PDF Expert 风格的韦恩图式划词标注与 Contact Sheet 页面管理**、**重编译零闪烁视口保位热重载**，以及**内置于单 `.app` 包内的端侧 `DocLayout-YOLO` CoreML 神经网络版面引擎**融为一体。包含 `19 MB` INT8 量化模型在内的全部能力均封装于单一 `26 MB` 的 `Vellum.app` 中，开箱即用，无需安装 Python、无需后台服务、无需联网下载模型。

## 核心特性

### 1. 印刷级 300 DPI 端侧 AI + MinerU 矢量吸附多图表并列悬停预览（Hover Peek）
- **单包内嵌 CoreML + MinerU 矢量流几何吸附双核**：在 `~26 MB` 的单一 `Vellum.app` 包内融合 INT8 量化 `DocLayout-YOLO (DocStructBench, 1024×1024, 19 MB)` 神经网络与原生移植的 MinerU（`magic-pdf` / `docvortex`）**PDF 矢量流 & 分栏文本块吸附后处理内核**（`CGPDFScanner` 提取 XObject/矢量路径边界、双栏中缝文本行切分、漏检图注矢量补全与段落内折行伪图注排除，单页 `< 0.6 ms`）。
- **印刷级 300 DPI Retina 超清渲染（`4.17×`）**：彻底解除早期像素上限，单卡长边支持至 `3400 px`、多图子卡长边支持至 `2400 px`，开启高质量插值与亚像素字体平滑，矢量细曲线与公式上下标纤毫毕现。
- **多图 / 多表 / 混合多图表自适应九宫格并列预览（一行最多 3 个，多行上下排布）**：自动解析区间、枚举与跨类联合引用（如 `Figs. 2–4`、`Fig. 2 and 4`、`Tables 1–3`、`Tables I–III`、`Equations (2) and (3)`、`Fig. 2 and Table 1`、`图 2–4 和表 1`），跨页定位全部目标图表并在同一悬浮窗并列排布——**严格一行最多排 3 个，超过 3 个自动多行上下匀称换行**（同图多子面板如 `Fig. 2a–c` 自动去重为 1 张完整整图）。
- **整图、整表与纯净公式隔离 + `12.5 pt` 舒适呼吸留白**：
  - **整图完整外包（Figures）**：完整包络全部子面板（`A/B/C/D`）、坐标轴刻度与标签及 100% 满栏图注，杜绝左右边缘或底部刻度截断。
  - **整表含表注 + 90° 横排宽表自动摆正（Tables）**：完整覆盖表题、全表主体与底部表注，自动将 90° 横排宽表水平摆正。
  - **多行分式公式白谷切分（Equations）**：完整保留多层分式与折行右端编号 `(19)`，沿行间纯白带切分连排公式并剔除 `where / 式中` 参数解释行。
- **页眉硬剔除与 100% 可靠点击直达**：对期刊页眉、页码、下载水印与审稿行号列执行零豁免硬剔除，四周保留 **`12.5 pt`** 呼吸白边（公式 `8.0 pt` 白谷限幅），移除右上角冗余提示字样，修复 `/XYZ null` 等特殊锚点点击 100% 可靠直达（热命中仅 **`0.04–0.08 ms`**）。

### 2. 无感热重载保位与双向 SyncTeX 联动
- **重编译精准保位**：每个标签页拥有独立文件系统监听（`0.15 s` 防抖），LaTeX、Typst 或 Pandoc 重编译落盘后原地静默刷新，精准锁定当前页码、缩放倍率与滚动坐标，并自动抑制标注回写触发的自刷新闪烁。
- **反向同步（`⌘⇧ + 单击`）**：基于 `synctex` 从 PDF 点击位置直达 **VS Code、Cursor、Zed、Neovim、Emacs、Sublime Text 或 TeXShop** 的 `.tex` 源码对应行（支持自动识别当前活跃编辑器）。
- **正向同步（`vellum://sync`）**：内置 Fail-Closed 深链路由器，跳转目标坐标后触发 `ForwardSyncPulseBanner` 视觉脉冲定位提示。

### 3. PDF Expert 风格悬浮标注与高清切片导出
- **无常驻冗余栏的悬浮气泡**：划词或区域框选（`⇧⌘B`）即浮出原生 Liquid Glass 气泡工具条，支持**荧光高亮、下划线、删除线、虚线区域框选、一键复制文本与可折叠便签笔记**，默认配备 4 色高辨识度自定义调色板（`#73FDFF`、`#FFFC79`、`#04E472`、`#FF8AD8`）。
- **韦恩图式几何标注融合**：重叠或 `<= 2 pt` 相接的同类文本标注自动按不动点韦恩图并集融合为单条规范标注（满足幂等性与交换律），默认原子回写原 PDF（遵循 ISO 32000 标准，与 Preview / PDF Expert 无缝互通），支持 `⌘Z` 原子撤销。
- **300 DPI 高清 PNG 与无损矢量 PDF 切片**：任意虚线框选区域可一键复制 **300 DPI 高清位图**（粘贴至 Keynote / PPT）或**无损矢量 PDF 切片**（粘贴至 Illustrator / LaTeX），导出时自动隐藏虚线选框。

### 4. 同文档分屏对照、像素级视觉 Diff（`⌥⌘D`）与科研素材预检
- **常驻零跳动标签页与下拉分屏**：所有已打开标签页保持内存挂载，切换标签零滚动跳动；向下拖拽任意标签页即可拆分为**并排配对分屏（`⌘\`）**，支持**左窗页码锁定**（左侧固定图表或化学计量矩阵页，右侧自由滚动阅读正文）。
- **实时像素级视觉 Diff（`⌥⌘D`）**：左右分屏同步翻页比对修订稿差异（单页约 `0.55 ms`），新增墨迹标绿、删减标红、色调变化标琥珀，并实时显示 `Diff X.XX%` 差异率徽章。
- **多格式科研图表预览与期刊印刷预检胶囊**：直接打开 `.psd`、`.svg`（基于禁 JS 离线 `WKWebView`，强制 `default-src 'none'` CSP 与 XSS 净化）、`.tiff`、`.png`、`.jpg`、`.webp` 素材，右下角提供可折叠**期刊印刷预检胶囊**（自动核验 300 DPI 达标状态、RGB/CMYK/灰度色彩空间、位深与透明通道）。

### 5. 全篇科研索引（`⌥⌘7`）、双盲投稿预检（`⇧⌘I`）与 Contact Sheet（`⇧⌘T`）
- **单遍全篇科研索引（`⌥⌘7`）**：按需单遍扫描 100 页长文仅需约 `32 ms`，自动构建三大工作台：
  1. **全篇图 / 表 / 公式索引**（按类别筛选、点击直达）；
  2. **学术缩略语与符号首次定义词典**；
  3. **参考文献双向反查**（自动展开 `[1, 3–5]` 等合并引用区间与作者-年份引用，汇总每条文献在正文中的全部引用页与上下文片段）。
- **双盲投稿预检与匿名展平导出（`⇧⌘I`）**：一键审计混排纸张尺寸（A4 / US Letter）、未展平批注或表单，以及 `Author / Creator / Producer / Title` 等作者身份元数据，支持一键**批注展平 + 元数据彻底剥离**的原子安全导出。
- **Contact Sheet 缩略图管理（`⇧⌘T`）与 5K 护眼画布**：支持多选拖拽重排、外部 PDF 拖入插入、旋转、提取导出，以及 `O(1)` 结构化复制粘贴与撤销（较整文序列化快 `1000×` 以上）；配合无边**完全全屏（`⇧⌘F`）**与**原色 / 暖羊皮纸 / 深色护眼**三种纸张模式（`⇧⌘D`）。

## 安装指南

### 方式一：下载预编译自包含安装包（推荐）

1. 前往 [**Releases**](../../../releases) 页面下载 **`Vellum-2.16.0-macOS-arm64.dmg`**（或 `Vellum-2.16.0-macOS-arm64.zip`）。
2. 双击挂载镜像，将 **`Vellum.app`** 拖入 **`/Applications`（应用程序）** 文件夹。
3. 由于开源社区发行包采用本地签名而非 Apple 公证证书，首次启动前请在终端执行一次隔离属性清理：

```bash
xattr -cr /Applications/Vellum.app
open -a Vellum
```

### 方式二：从源码编译与打包

**环境要求**：macOS 14.0+（Sonoma / Sequoia / Tahoe）及包含 **Swift 6.0+** 的 Xcode 或 Command Line Tools。

```bash
git clone <repository-url> Vellum
cd Vellum

# 编译 Release 二进制、内嵌 CoreML 模型并原子安装至 /Applications/Vellum.app
./scripts/build_app.sh

# 或编译并一键生成带 /Applications 软链与 SHA-256 校验的压缩 .dmg 安装镜像
./scripts/package_dmg.sh

# 运行 17 组确定性属性、安全与性能基准回归测试
swift build -c release --product VellumTestRunner
./.build/release/VellumTestRunner
```

## LaTeX / Typst 正向同步集成（`vellum://`）

在编辑器构建脚本或快捷键中调用 Vellum 的 Fail-Closed `vellum://` 协议路由：

```bash
# 正向同步至 1-based 页码与 PDF 坐标 (x, y)
open "vellum://sync?file=/absolute/path/to/manuscript.pdf&page=6&x=120&y=540&src=/absolute/path/to/main.tex&line=218"

# 直接打开 PDF 或科研素材并定位至指定页
open "vellum://open?file=/absolute/path/to/manuscript.pdf&page=10"
```

## 快捷键速查

| 快捷键 | 功能说明 |
| :--- | :--- |
| `⌘O` / `⌘T` | 打开 PDF 或科研图片素材 / 新建标签页 |
| `⌘K` | 打开快捷命令面板（支持命令模糊检索、目录章节跳转与 `p42` 页码直达） |
| `⌘[` / `⌘]` | 视口跳转历史后退 / 前进 |
| `⌘\` | 将当前文档拆分为左右并排对照分屏 |
| `⌥⌘D` | 在分屏模式下开关实时像素级视觉 Diff 差异高亮层 |
| `⌥⌘7` | 开关右侧「科研索引」侧栏（图表公式目录 / 缩略语词典 / 参考文献双向反查） |
| `⇧⌘T` | 开关 Contact Sheet 全窗口缩略图网格管理 |
| `⇧⌘F` / `Esc` | 进入 / 退出无边「完全全屏」纯净阅读画布 |
| `⇧⌘B` | 开关虚线矩形区域框选模式（支持复制 300 DPI PNG 与无损矢量 PDF 切片） |
| `⇧⌘I` | 打开投稿前预检与双盲匿名展平导出面板 |
| `⇧⌘D` | 循环切换 5K 护眼纸张模式（`原色` → `暖羊皮纸` → `深色护眼`） |
| `⌃⌘S` | 显示 / 隐藏左侧导航侧边栏 |
| `⌘1` / `⌘2` / `⌘3` | 连续滚动 / 单页 / 双页对开视图 |
| `⌘+` / `⌘-` / `⌘0` / `⌘9` | 放大 / 缩小 / 实际大小（100%）/ 适应窗口宽度 |
| `⌘F` / `⌘G` / `⇧⌘G` | 文档内搜索（支持 Exact Match 精确匹配）/ 下一个 / 上一个 |
| `⌘R` | 手动无闪烁重载并保持精确视口坐标 |
| `⌘S` / `⌘Z` | 原子保存标注 / 撤销标注或页面结构操作 |
| `⌘,` | 打开偏好设置（支持界面语言、主题、调色板与热重载配置） |
| `⌘⇧ + 单击` | SyncTeX 反向跳转至 `.tex` 源码对应行 |

## 工程架构与实测性能基准

```text
Vellum/
├── Package.swift                  # Swift 6 包配置（Vellum、VellumCore、VellumTestRunner）
├── assets/
│   └── DocLayoutYOLO.mlmodelc/    # 19 MB INT8 原生 CoreML 版面模型（随 .app 内嵌打包）
├── Sources/
│   ├── VellumCore/                # 与 UI 解耦的单一真相源（SSOT）核心几何与语义引擎
│   └── Vellum/                    # AppKit + SwiftUI Liquid Glass 原生桌面交互层
├── Tests/
│   └── VellumCoreTests/           # 17 组确定性随机属性、安全边界与性能基准测试
└── scripts/
    ├── build_app.sh               # Release 编译、矢量图标生成与 /Applications 原子安装
    └── package_dmg.sh             # 自包含 UDZO .dmg 镜像打包与 SHA-256 校验脚本
```

| 子系统实测基准（Apple Silicon, Release `-O`） | 实测耗时 / 提速倍率 |
| :--- | :--- |
| 预索引热缓存 CoreML 交叉引用悬停预览查询 | **`0.043 ms`**（瞬时弹出） |
| 冷启动单页 `DocLayout-YOLO (1024×1024)` 版面推理组装 | **`~355 ms/页`**（LRU 缓存 192 页） |
| 100 页学术长文单遍全量科研索引（270 组图表公式 + 100 篇文献） | **`32.7 ms`**（打开文件时开销为 `0 ms`） |
| 分屏实时视觉对比 `VisualDiffEngine`（`640 px` vs `2600 px`） | **`0.55 ms/页`**（**`11.2×`** 提速） |
| Contact Sheet 页面复制粘贴（`10 页 × 20` 次） | **`0.124 ms`**（较序列化快 **`128.8×`**） |
| 页面结构编辑撤销快照（`60 页 PDF × 20` 次） | **`0.064 ms`**（较全量快照快 **`1,034×`**） |

## 发行包校验值（`v2.16.0`）

| 发行文件 | 大小 | SHA-256 |
| :--- | :--- | :--- |
| `Vellum-2.16.0-macOS-arm64.dmg` | `17 MB` | `df6fe03bd11f0846843eb8ce48b3c95ecbaaae495e5f14f5377cc5d9b8f10278` |
| `Vellum-2.16.0-macOS-arm64.zip` | `17 MB` | `e4f088a43c80315e88d48d64f32cb489a525c53ead3727c26591110e16d90f07` |

## 开源协议

本项目基于 [MIT License](../LICENSE) 许可发布。

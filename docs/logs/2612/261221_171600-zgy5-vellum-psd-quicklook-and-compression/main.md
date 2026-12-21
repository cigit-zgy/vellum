# 2026-12-21 Phase 10–11：原生 PSD 复合解码、Finder Quick Look 双扩展与零外部依赖压缩归档引擎收官日志

- **执行时间**：2026-12-21 17:16:00 +08:00
- **隔离分支与工作树**：`feat/261221-compression`（相对工作树 `tmp/wt-261221-compression`）、`fix/261221-pkg-ql-sync`（相对工作树 `tmp/wt-261221-pkg-sync`），验证通过后均已 `--ff-only` 合入 `main` 并清理临时工作树。
- **目标范围**：
  1. 根治含附加选区蒙版通道的真实 `.psd` 文件在 macOS `ImageIO` 下被镂空及无法通过 Finder 空格预览的问题；
  2. 为 Vellum 引入零外部二进制、MIT 协议纯净的科研文档与插图压缩及多格式归档打包引擎（`VellumCompressionEngine` + `CompressionSheetView`）；
  3. 固化 `Phase10`、`Phase11` 形式化不变量测试至 `35 / 35` 套件，并加固 `build_app.sh` 与 `package_dmg.sh` 的分层签名、扩展属性清理与 Quick Look 插件激活链路。

## 1. 原生 PSD 复合解码与 Finder Quick Look 双扩展（Phase 10）

- **`PSDCompositeDecoder`（`Sources/VellumCore/ScientificAssetInspector.swift`）**：
  - 严格依据 Adobe PSD 规范解析有符号 `int16 layerCount`：`layerCount >= 0` 时第 4 通道及后续附加通道按选区蒙版处理（合成不透明 sRGB 图像），`layerCount < 0` 时按真实透明通道合成；原生支持 8-bit / 16-bit、Raw / PackBits RLE、RGB / CMYK / Grayscale 复合图像段与 `8BIM 0x03ED` 印刷级 DPI 提取。
  - 新增 `ScientificAssetViewportGeometry` 纯逻辑视口几何内核与侧边栏 `assetSidebarThumbnailCard`。
- **Finder 原生 Quick Look 预览与缩略图双扩展（`Sources/VellumQuickLook*` & `scripts/build_app.sh`）**：
  - 内嵌 `VellumQuickLookPreview.appex`（`QLPreviewProvider`）与 `VellumQuickLookThumbnail.appex`（`QLThumbnailProvider`），将 `com.adobe.photoshop-image` 声明于 `public.composite-content` + `public.data` 下，避免系统自带 `ImageIO` 预览器抢占含选区通道的 `.psd`。
  - 采用先为 `.appex` 独立签入 App Sandbox entitlements、再签外层主包（不带 `--deep`）的分层签名策略，并在 `package_dmg.sh --skip-build` 同步安装时自动刷新 `lsregister`、`pluginkit` 与 `qlmanage` 缓存。

## 2. 零外部依赖科研压缩与多格式归档引擎（Phase 11）

- **纯逻辑单一真相源内核（`Sources/VellumCore/VellumCompressionEngine.swift`）**：
  - **PDF 四档瘦身（`PDFCompressionTier`）**：基于原生 `QuartzFilter` 提供无损结构重组、`300 DPI` 投稿级（`0.88`）、`150 DPI` 审稿级（`0.76`）与 `96 DPI` 轻量级（`0.60`），内置单调不膨胀守卫（未勾选元数据擦除时自动择小）及可选元数据净化。
  - **插图与 PSD 压缩（`AssetCompressionFormat`）**：内置纯 Swift 确定性 **256 色 RGBA Median-Cut 量化器（`IndexedPNG8Quantizer`）**，保留完整 8-bit `PLTE` + `tRNS` 半透明表、自适应 None/Up 扫描线滤波、`pHYs` 物理 DPI 块与 RFC 1950 `COMPRESSION_ZLIB` + Adler-32；同步支持无损 LZW-TIFF（保留精确 DPI）、32-bit 无损 PNG、硬件 HEIC/JPEG、单页物理 DPI PDF 与长边上限裁剪。
  - **SVG 无损矢量精简（`minifySVG`）**：剥离 XML 注释、`<metadata>` 与编辑器命名空间属性，仅在几何属性内截断超长浮点，严格保持 `<text>` 原文与体积单调不膨胀。
  - **进程内多格式归档打包（`PureArchiveCodec`）**：基于系统 `libcompression` 实现 PKZIP 2.0（`.zip`，UTF-8 `0x0800` + CRC-32 + Deflate/Store）及 POSIX `ustar`（UTF-8 标量边界安全截断 + RFC 1952 `.tar.gz` / LZMA `.tar.xz`），内置 `sanitizeArchiveEntryName` 阻断 Zip-Slip 路径穿越与重名冲突。
- **交互入口（`Sources/Vellum/Views/CompressionSheetView.swift`）**：打通菜单栏 `⌥⌘C`、`⌘K` 命令面板、标签页右键菜单与资产视图预检药丸四处入口，后台实时预估压缩后体积与缩减百分比，原子写入落盘。

## 3. 验证闭环

- **编译与形式化测试**：`swift build --disable-sandbox -c release` 零错误、零源码警告；`VellumTestRunner` **`35 passed, 0 failed`**（含 `Phase10` 与 `Phase11` 全部不变量断言）。
- **外部交叉校验**：
  - 多通道实测 PSD（`2716.6 KB`）压缩后：PNG8 `33.8 KB`（`-98.8%`）、LZW-TIFF `222.2 KB`（`-91.8%`）、HEIC / JPEG `133.7 KB`（`-95.1%`）、PDF `190.9 KB`。
  - 系统 `/usr/bin/unzip -t`、`/usr/bin/tar -tzvf` 与 `/usr/bin/tar -tJvf` 对生成归档的完整性与压缩头校验全部通过。
  - `codesign --verify --deep --strict tmp/build/Vellum.app` 与内嵌 `.appex` 沙盒 entitlements 校验全部通过。

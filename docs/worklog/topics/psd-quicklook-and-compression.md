---
label: 原生 PSD 解码、Quick Look 扩展与压缩归档引擎
topic: psd-quicklook-and-compression
status: active
---

# 原生 PSD 解码、Quick Look 扩展与压缩归档引擎

## 演进脉络

- **[2026-12-21](../261221.md)**：
  - 实现严格遵循 Adobe 有符号 `int16 layerCount` 规范的纯 Swift `PSDCompositeDecoder` 与 `8BIM 0x03ED` DPI 解析，根治 macOS `ImageIO` 将保存选区通道误作预乘 Alpha 导致人像主体被镂空的缺陷。
  - 在 `Vellum.app/Contents/PlugIns/` 内嵌沙盒化的 `VellumQuickLookPreview.appex` 与 `VellumQuickLookThumbnail.appex` 并分层签名，打通 Finder 原生空格预览、图标缩略图与应用侧边栏资产卡片。
  - 落地零外部依赖科研压缩与归档引擎 `VellumCompressionEngine` + `CompressionSheetView`（`⌥⌘C`）：支持 PDF 四档瘦身、256 色 RGBA Median-Cut PNG8 量化、无损 LZW-TIFF、HEIC/JPEG、单页物理 DPI PDF、SVG 无损精简与进程内 `.zip` / `.tar.gz` / `.tar.xz` 打包，`VellumTestRunner` 扩充至 `35 / 35` 组全绿。

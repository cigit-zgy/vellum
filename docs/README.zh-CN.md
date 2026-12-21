<div align="center">
  <img src="../assets/branding/icon.svg" width="88" height="88" alt="Vellum" />
  <h1>Vellum</h1>
  <p><strong>面向科研与 LaTeX / Typst 写作的 macOS 原生学术 PDF 与科研图表阅读器</strong></p>
  <p>
    <a href="../../../releases"><img src="../assets/branding/badge-release.svg" alt="v2.16.0" /></a>
    <img src="../assets/branding/badge-platform.svg" alt="macOS 14.0+" />
    <img src="../assets/branding/badge-swift.svg" alt="Swift 6.0" />
    <img src="../assets/branding/badge-coreml.svg" alt="CoreML INT8" />
    <a href="../LICENSE"><img src="../assets/branding/badge-license.svg" alt="MIT" /></a>
  </p>
  <p><a href="../README.md">English</a> · <strong>简体中文</strong> · <a href="README.ja.md">日本語</a></p>
</div>

**Vellum** 基于 `Swift 6`、`AppKit`、`PDFKit` 与 `CoreML` 构建（macOS 14+），单包内置 `19 MB` INT8 `DocLayout-YOLO`、MinerU 矢量吸附内核、Finder Quick Look PSD 双扩展与零外部依赖压缩归档引擎。

## 核心特性

- **300 DPI 悬停预览**：交叉引用亚毫秒瞬时弹出，`12.5 pt` 留白，多图表并列（每行 ≤3 张）。
- **热重载与 SyncTeX**：重编译零闪烁保位，支持 `⌘⇧+单击` 反向跳转与深链正向同步。
- **原生 PSD 与空格预览**：纯 Swift 复合解码器（有符号 `layerCount` 与 `8BIM` DPI），内置 Finder 空格预览与缩略图双扩展。
- **压缩与归档打包（`⌥⌘C`）**：PDF 四档瘦身、256 色 RGBA PNG8 量化、无损 LZW-TIFF、SVG 精简，以及进程内 `.zip` / `.tar.gz` / `.tar.xz` 打包。
- **标注、差分与索引**：韦恩融合高亮、`⇧⌘B` 300 DPI 切片、分屏视觉对比（`⌥⌘D`）、双盲去指纹导出（`⇧⌘I`）与百页 `2.6 ms` 科研索引（`⌥⌘7`）。

## 安装与构建

从 [Releases](../../../releases) 下载 `.dmg` 拖入 `/Applications`（首次运行 `xattr -cr /Applications/Vellum.app`），或源码构建：`./scripts/build_app.sh` · `./scripts/package_dmg.sh`。

## 结构与协议

`Sources/` · `assets/` · `tests/` · [架构契约](../references/architecture.md) · [文档索引](README.md) · [MIT](../LICENSE)

<div align="center">
  <img src="../assets/branding/icon.svg" width="88" height="88" alt="Vellum" />
  <h1>Vellum</h1>
  <p><strong>面向科研与 LaTeX / Typst 写作的 macOS 原生学术 PDF 阅读器</strong></p>
  <p>
    <a href="../../../releases"><img src="../assets/branding/badge-release.svg" alt="v2.16.0" /></a>
    <img src="../assets/branding/badge-platform.svg" alt="macOS 14.0+" />
    <img src="../assets/branding/badge-swift.svg" alt="Swift 6.0" />
    <img src="../assets/branding/badge-coreml.svg" alt="CoreML INT8" />
    <a href="../LICENSE"><img src="../assets/branding/badge-license.svg" alt="MIT" /></a>
  </p>
  <p><a href="../README.md">English</a> · <strong>简体中文</strong> · <a href="README.ja.md">日本語</a></p>
</div>

**Vellum** 基于 `Swift 6`、`AppKit`、`PDFKit` 与 `CoreML` 构建（macOS 14+）。单包 `26 MB` 内置 `19 MB` INT8 `DocLayout-YOLO` 与 MinerU 矢量吸附内核，零外部依赖。

## 核心特性

- **300 DPI 悬停预览**：引用 `0.04 ms` 瞬时响应，`12.5 pt` 留白，多图表并列（每行 ≤3 张）。
- **热重载与 SyncTeX**：重编译零闪烁保位，支持 `⌘⇧+单击` 反向跳转与正向同步定位。
- **韦恩标注与切片**：重叠高亮自动合并并原子保存，`⇧⌘B` 复制 300 DPI PNG 或矢量 PDF。
- **分屏差分与预检**：配对分屏（`⌘\`）、像素对比（`⌥⌘D`）、图版预检与双盲匿名导出（`⇧⌘I`）。
- **科研索引与缩图墙**：百页 `33 ms` 提取图表/缩略语/引文反查（`⌥⌘7`），Contact Sheet 编排（`⇧⌘T`）。

## 安装与构建

从 [Releases](../../../releases) 下载 `.dmg` 拖入 `/Applications`（首次运行 `xattr -cr /Applications/Vellum.app`），或源码构建：`./scripts/build_app.sh` · `./scripts/package_dmg.sh`。

## 结构与协议

`Sources/` · `assets/` · `tests/` · [架构契约](../references/architecture.md) · [文档索引](README.md) · [MIT](../LICENSE)

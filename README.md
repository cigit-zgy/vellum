<div align="center">
  <img src="assets/branding/icon.svg" width="88" height="88" alt="Vellum" />
  <h1>Vellum</h1>
  <p><strong>Native macOS Scientific PDF &amp; Figure Reader for Researchers and LaTeX / Typst Authors</strong></p>
  <p>
    <a href="../../releases"><img src="assets/branding/badge-release.svg" alt="v2.16.0" /></a>
    <img src="assets/branding/badge-platform.svg" alt="macOS 14.0+" />
    <img src="assets/branding/badge-swift.svg" alt="Swift 6.0" />
    <img src="assets/branding/badge-coreml.svg" alt="CoreML INT8" />
    <a href="LICENSE"><img src="assets/branding/badge-license.svg" alt="MIT" /></a>
  </p>
  <p><strong>English</strong> · <a href="docs/README.zh-CN.md">简体中文</a> · <a href="docs/README.ja.md">日本語</a></p>
</div>

**Vellum** is a self-contained native macOS (`Swift 6` · `AppKit` · `PDFKit` · `CoreML`, macOS 14+) scientific PDF & figure reader bundling a `19 MB` INT8 `DocLayout-YOLO` model, MinerU vector-snap kernel, Finder Quick Look PSD extensions, and zero-dependency compression engine.

## Highlights

- **300 DPI Hover Peek**: Sub-millisecond cross-reference preview, `12.5 pt` margins, and multi-figure/table grids (`≤ 3`/row).
- **Live Reload & SyncTeX**: Flicker-free viewport-locked reload, `⌘⇧+Click` reverse SyncTeX, and deep-link forward sync.
- **Native PSD & Quick Look**: Pure-Swift PSD composite decoder (signed `layerCount` & `8BIM` DPI) plus bundled Finder Spacebar & thumbnail `.appex` plugins.
- **Compression & Archive (`⌥⌘C`)**: Tiered PDF slimming, 256-color RGBA PNG8 quantization, lossless LZW-TIFF, SVG minifier, and in-process `.zip` / `.tar.gz` / `.tar.xz` packaging.
- **Annotations, Diff & Index**: Venn-union highlights, `⇧⌘B` 300 DPI slices, split diff (`⌥⌘D`), double-blind export (`⇧⌘I`), and `2.6 ms` 100-page index (`⌥⌘7`).

## Install & Build

Install `.dmg` from [Releases](../../releases) (`xattr -cr /Applications/Vellum.app` on first launch), or build: `./scripts/build_app.sh` · `./scripts/package_dmg.sh`.

## Structure & License

`Sources/` · `assets/` · `tests/` · [Architecture](references/architecture.md) · [Docs](docs/README.md) · [MIT License](LICENSE)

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

**Vellum** is a self-contained native macOS (`Swift 6` · `AppKit` · `PDFKit` · `CoreML`, macOS 14+) PDF and figure reader. A single `26 MB` app bundles a `19 MB` INT8 `DocLayout-YOLO` model and MinerU vector-snap kernel with zero external dependencies.

## Highlights

- **300 DPI Hover Peek**: `0.04 ms` cross-reference preview, `12.5 pt` margins, and multi-figure/table grids (`≤ 3`/row).
- **Live Reload & SyncTeX**: Flicker-free viewport-locked reload, `⌘⇧+Click` reverse SyncTeX, and deep-link forward sync.
- **Annotations & Slices**: Venn-union highlights with atomic save, plus `⇧⌘B` 300 DPI PNG and vector PDF copy.
- **Split Diff & Preflight**: Paired split (`⌘\`), pixel diff (`⌥⌘D`), print preflight, and double-blind export (`⇧⌘I`).
- **Research Index & Grid**: `33 ms` 100-page figure/acronym/citation index (`⌥⌘7`) and Contact Sheet (`⇧⌘T`).

## Install & Build

Install `.dmg` from [Releases](../../releases) (`xattr -cr /Applications/Vellum.app` on first launch), or build: `./scripts/build_app.sh` · `./scripts/package_dmg.sh`.

## Structure & License

`Sources/` · `assets/` · `tests/` · [Architecture](references/architecture.md) · [Docs](docs/README.md) · [MIT License](LICENSE)

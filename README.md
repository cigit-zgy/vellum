# Vellum

[![CI](https://github.com/cigit-zgy/vellum/actions/workflows/ci.yml/badge.svg)](https://github.com/cigit-zgy/vellum/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/cigit-zgy/vellum)](https://github.com/cigit-zgy/vellum/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-black.svg)](https://github.com/cigit-zgy/vellum/releases)

A fast, native macOS `PDFKit` reader built for academic reading, LaTeX / Typst writing, and 5K displays — combining **Apple Preview's native chrome & smoothness**, **macOS Liquid Glass**, **PDF Expert-grade annotations & page management**, and **zero-flicker live hot reload**.

面向 macOS 学术阅读与 LaTeX / Typst 写作场景打造的原生 `PDFKit` 阅读器：融合 **Apple Preview 原生观感与丝滑交互**、**macOS 液态玻璃材质**、**PDF Expert 风格标注与页面管理**，以及 **编译无感热重载保位**。

---

## Install / 安装

### Direct Download / 直接下载

Download `Vellum-v1.0.0-macos-universal.dmg` (Apple Silicon & Intel) from [GitHub Releases](https://github.com/cigit-zgy/vellum/releases/latest) and drag **Vellum.app** into **Applications**.

> **Note on macOS Gatekeeper**: Release builds are ad-hoc signed (without an Apple Developer ID notarization certificate). If macOS warns that the app cannot be verified on first launch, run:
> ```bash
> xattr -dr com.apple.quarantine /Applications/Vellum.app
> ```

### Build from Source

Requires macOS 14+ and Xcode / Swift 6 toolchain (`librsvg` optional for vector icon generation):

```bash
git clone https://github.com/cigit-zgy/vellum.git
cd vellum
chmod +x scripts/build_app.sh
./scripts/build_app.sh
```

To run the property-based test suite:

```bash
swift test --configuration release
```

---

## Key Features / 核心特性

- **Native macOS Preview Feel & Liquid Glass**
  - Unified full-width Liquid Glass top tab bar that smoothly auto-hides on downward scroll and reveals on upward scroll or top-edge hover.
  - Zero-jump persistent tabs, live-reflow tab dragging, and drag-down split-view comparison stitched with a horizontal paperclip bridge (drag either half across the seam to swap left/right, click the paperclip to unlink).
  - 120Hz AppKit bottom-right page HUD (`3 / 22`), full-bleed sidebar selection highlight (`12pt` continuous corners), and zero-gutter PDF layout.
  - Pure Full Screen (`⌃⌘F`) with hover-revealed floating controls and Eye-Care Paper modes (`Original` / `Warm Vellum` / `Smart Dark`) with live warmth & contrast sliders in Preferences (`⌘,`).

- **PDF Expert-Grade Annotations (ISO 32000 Standard)**
  - Instant floating annotation bubble on text selection (`1–8` palette highlight, `H` highlight, `U` underline, `S` strikethrough, `N` highlight + note) plus **Continuous Annotate Mode** (`⇧⌘H` / `⇧⌘U` / `⇧⌘K`) and **Area Box** (`⇧⌘B`) for equations & figures.
  - Per-line blue dashed selection frames with invisible start/end edge drag-to-resize and transitive Venn-union merging of overlapping markups.
  - Customizable palette in **Preferences → Annotations** (color wheel, eyedropper, Hex input, add/remove/reorder up to 8 colors) and native right-click menu with inline color dots, red-slash delete, and `Custom Color…`.
  - Inline sticky-note badges with zero-allocation pooled `CAShapeLayer` scrolling, page-grouped Annotations sidebar with color filtering, Markdown export, single-step algebraic undo (`⌘Z`), and atomic auto-save back to the original PDF.

- **Page Management & Contact Sheet**
  - Preview-style hero-zoom Contact Sheet (`⌥⌘6`) and Sidebar Thumbnails with real-time live-reflow pointer drag reordering (single or multi-page).
  - Rotate, insert blank page, append external PDFs via drag-and-drop, copy/paste pages across tabs, extract to a new PDF, delete, and undo.

- **LaTeX / Typst Live Hot Reload & SyncTeX**
  - Automatic fail-closed file watcher (`0.15s` debounce, verifying `%PDF-`, `%%EOF`, and valid `CGPDFDocument` structure before swapping) that preserves exact page, viewport coordinate, and zoom scale.
  - `⌘⇧ + Click` SyncTeX inverse search supporting VS Code, Cursor, Neovim, MacVim, Sublime Text, Zed, and Emacs.
  - Case-sensitive whole-word **Exact Match** search, Bookmarks sidebar with inline rename, and bilingual Chinese / English UI.

---

## Keyboard Shortcuts / 常用快捷键

| Shortcut | Action |
| --- | --- |
| `⌘T` / `⌘N` / `⌘O` | New Tab / New Window / Open PDF |
| `⌘W` / `⌃Tab` / `⇧⌘[` `⇧⌘]` | Close Tab / Switch Tabs |
| `⌥⌘1`–`⌥⌘5` | Hide Sidebar / Thumbnails / TOC / Annotations / Bookmarks |
| `⌥⌘6` | Toggle Contact Sheet |
| `⌘\` | Toggle Split View Comparison |
| `⌃⌘F` / `Esc` | Enter / Exit Pure Full Screen |
| `⌘1` / `⌘2` / `⌘3` | Continuous Scroll / Single Page / Two-Page Spread |
| `⇧⌘D` | Cycle Eye-Care Paper Mode |
| `⇧⌘H` / `⇧⌘U` / `⇧⌘K` / `⇧⌘B` | Continuous Highlight / Underline / StrikeOut / Area Box |
| `1`–`8` / `H` / `U` / `S` / `N` | Quick Annotate selected text (palette / style / note) |
| `⌘S` / `⌘Z` / `⌘R` | Save Annotations / Undo / Hot Reload (Keep Position) |
| `⌘F` / `⌘G` / `⇧⌘G` | Find (with Exact Match) / Next / Previous |
| `⌘⇧ + Click` | SyncTeX inverse search to source editor |
| `⌘,` | Preferences |

---

## Architecture / 项目架构

Vellum separates pure domain logic from AppKit/SwiftUI views:

- **`Sources/VellumCore/`** — Pure, testable core library:
  - `AnnotationEngine.swift`: $O(N \log N)$ sweep-line quad merging, transitive overlap merging, algebraic `PageAnnotationMutation` undo.
  - `PageOrderMath.swift`: Bijective page-permutation math, hit-testing, and live-reflow geometry.
  - `AtomicJSONStore.swift`: Fail-closed atomic persistence for reading positions and bookmarks.
  - `ExternalPDFURL.swift`: File-reference/symlink normalization and pure `WindowRoutePlanner`.
  - `ExactSearchMatcher.swift`, `PDFFileWatcher.swift`, `SyncTeXService.swift`, `AppSettings.swift`.
- **`Sources/Vellum/`** — macOS SwiftUI + AppKit application shell (`InteractivePDFView`, `PDFAnnotationMenu`, `ReaderTopBar`, `SidebarView`, `PageThumbnailsView`, `PureFullScreenBridge`).
- **`Tests/VellumTests/`** — Seeded property-based & regression test suite covering core invariants.

---

## License

MIT License — see [LICENSE](LICENSE).

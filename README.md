<div align="center">
  <img src="docs/assets/icon.svg" width="108" height="108" alt="Vellum App Icon" />

  <h1>Vellum</h1>

  <p><strong>Native macOS Scientific PDF &amp; Graphic Asset Reader for Researchers and LaTeX / Typst Authors</strong></p>

  <p>
    <a href="../../releases"><img src="docs/assets/badge-release.svg" alt="Release v2.16.0" /></a>
    <img src="docs/assets/badge-platform.svg" alt="Platform macOS 14.0+" />
    <img src="docs/assets/badge-swift.svg" alt="Swift 6.0" />
    <img src="docs/assets/badge-coreml.svg" alt="CoreML DocLayout-YOLO INT8" />
    <a href="LICENSE"><img src="docs/assets/badge-license.svg" alt="MIT License" /></a>
  </p>

  <p>
    <strong>English</strong> · <a href="docs/README.zh-CN.md">简体中文</a> · <a href="docs/README.ja.md">日本語</a>
  </p>
</div>

## Overview

**Vellum** is a fast, 100% self-contained native macOS (`Swift 6` · `AppKit` · `PDFKit` · `CoreML`) scientific PDF and figure asset reader engineered for high-density academic reading, manuscript review, and live LaTeX / Typst authoring on Retina and 5K displays.

It unifies **Apple Preview's native rendering speed and system palette**, **macOS Liquid Glass spatial chrome**, **PDF Expert-grade Venn-union annotations and Contact Sheet page management**, **flicker-free viewport-preserving live reload**, and an **embedded, offline Apple Neural Engine `DocLayout-YOLO` semantic layout engine** for sub-millisecond cross-reference Hover Peek. Every capability—including the compiled `19 MB` CoreML layout model—ships inside a single `26 MB` `Vellum.app` bundle with zero external Python, server, or network dependencies.

## Key Capabilities

### 1. Print-Grade 300 DPI On-Device AI & MinerU Vector-Snap Hover Peek
- **Self-Contained CoreML + MinerU Vector-Snap Dual Kernel**: Bundles an INT8 weight-quantized `DocLayout-YOLO (DocStructBench, 1024×1024, 10-class)` CoreML model (`19 MB`) fused with MinerU's (`magic-pdf` / `docvortex`) post-detection **PDF Vector-Primitive & Column-Pure Text-Span Snap Kernel** (`CGPDFScanner` XObject/path bounds + two-column gutter splitting + vector caption synthesis, `< 0.6 ms/page`) directly inside the `~26 MB` `Vellum.app` bundle.
- **Print-Grade 300 DPI Retina Rendering (`4.17×`)**: Supersamples hovered figures, tables, and equations at **300 DPI** (up to `3400 px` single card / `2400 px` per multi-grid card) with subpixel font smoothing for razor-sharp vector curves and subscripts.
- **Multi-Figure, Multi-Table & Mixed Multi-Item Grid (`≤ 3` per Row, Multi-Row Stacking)**: Hovering range, list, or mixed cross-references (`Figs. 2–4`, `Fig. 2 and 4`, `Tables 1–3`, `Tables I–III`, `Equations (2) and (3)`, `Fig. 2 and Table 1`) automatically resolves targets across the current and adjacent/document pages and displays them side-by-side in an adaptive multi-row grid (**at most 3 items per row**, wrapping vertically across rows when `≥ 4` items, while deduplicating same-figure subpanels such as `Fig. 2a–c` to `1` complete `Fig. 2`).
- **Whole-Float & Pure-Math Semantic Isolation with Breathing Margin**:
  - **Figures**: Previews the **entire multi-panel graphic (`A/B/C/D`), axis ticks/titles, and 100% of full-column captions** while rejecting mid-paragraph wrapped prose citations.
  - **Tables**: Captures the **complete table title, full rule body, and bottom table footnotes** while automatically rendering **90° rotated landscape wide tables upright**.
  - **Displayed Equations**: Preserves multi-deck fractions (`\frac{A}{B}`), summations, and wrapped equation tags `(19)` across full active column width while splitting stacked equations along pure-white valleys and excluding `where` definitions.
- **Hard Header/Footer Subtraction & `12.5 pt` Breathing Margin**: Enforces zero-exemption hard clipping against running journal headers, page numbers, side download watermarks, and review line numbers with a comfortable **`12.5 pt`** breathing margin (`8.0 pt` valley-clamped on equations), clutter-free card headers, and deterministic click-to-jump navigation (`0.04–0.08 ms` warm lookup).

### 2. Flicker-Free Live Reload & Bi-Directional SyncTeX
- **Viewport-Locked Recompilation**: Per-tab file-system watchers (`0.15 s` debounce) reload recompiled LaTeX, Typst, or Pandoc PDFs in place while preserving exact page index, zoom factor, and scroll coordinates—suppressing self-write flashes during annotation auto-save.
- **Reverse SyncTeX (`⌘⇧ + Click`)**: Resolves PDF coordinates via `synctex` directly to source `.tex` file and line in **VS Code, Cursor, Zed, Neovim, Emacs, Sublime Text, or TeXShop** (with automatic active-editor detection).
- **Forward Sync (`vellum://sync`)**: Deep-link URL router jumps straight to target page and coordinates with an animated `ForwardSyncPulseBanner` indicator.

### 3. PDF Expert-Style Annotations & Publication Slice Export
- **Clutter-Free Selection Bubble**: Selecting text or dragging a region (`⇧⌘B`) surfaces a contextual Liquid Glass action bar supporting **Highlight, Underline, StrikeOut, Dashed Region Box, One-Click Copy, and Collapsible Sticky Notes** across a customizable 4-color high-contrast palette (`#73FDFF`, `#FFFC79`, `#04E472`, `#FF8AD8`).
- **Mathematical Venn-Union Merging**: Overlapping or adjacent (`<= 2 pt`) text annotations of the same style deterministically fuse into a single clean quad-point annotation (idempotent and commutative) with atomic ISO 32000 PDF write-back—fully interoperable with macOS Preview and PDF Expert.
- **300 DPI PNG & Lossless Vector PDF Slice**: Any region selection exports a **300 DPI raster PNG** (for Keynote / PowerPoint) or a **lossless vector PDF slice** (for Adobe Illustrator / LaTeX) to the clipboard without capturing the selection border.

### 4. Split Comparison, Pixel Visual Diff (`⌥⌘D`) & Graphic Asset Inspector
- **Zero-Jump Mounted Tabs & Drag-to-Split**: All open tabs stay mounted in memory to eliminate scroll jumps on tab switches. Dragging any tab downward splits it into a **paired side-by-side comparison view (`⌘\`)** with **left-pane page locking** (pin a figure or stoichiometric matrix on the left while scrolling prose on the right).
- **Real-Time Visual Diff (`⌥⌘D`)**: Synchronized dual-pane revision comparison (`~0.55 ms/page`) overlaying additions in green, deletions in red, and tonal shifts in amber alongside a live `Diff X.XX%` metric badge.
- **Multi-Format Scientific Asset Viewer**: Opens standalone `.psd`, `.svg` (hardened offline `WKWebView` with `default-src 'none'` CSP and strict XSS sanitization), `.tiff`, `.png`, `.jpg`, and `.webp` files with a collapsible **Journal Print Preflight Capsule** auditing 300 DPI compliance, color space (RGB / CMYK / Grayscale), bit depth, and alpha channels.

### 5. Research Index (`⌥⌘7`), Double-Blind Submission Preflight (`⇧⌘I`) & Contact Sheet (`⇧⌘T`)
- **Single-Pass Research Index (`⌥⌘7`)**: Indexes a 100-page manuscript in `~32 ms` on demand, providing:
  1. **Figures, Tables & Equations Directory** with type filtering and instant jump;
  2. **Acronym & Symbol First-Definition Dictionary** automatically extracted from text;
  3. **Bi-Directional Reference Back-Lookup** mapping every bibliography entry back to all in-text citation contexts (`[1, 3–5]` range expansion and author-year citations).
- **Double-Blind Submission Preflight (`⇧⌘I`)**: Audits mixed page geometries (A4 vs. US Letter), unflattened annotations/AcroForms, and identifying PDF metadata (`Author`, `Creator`, `Producer`, `Title`, `Subject`, `Keywords`), offering one-click **flattened & anonymized PDF export** via fail-closed atomic I/O.
- **Contact Sheet (`⇧⌘T`) & 5K Eye-Care Canvas**: Full-window multi-select thumbnail grid supporting drag-and-drop page reordering, external PDF drop-in insertion, rotation, extraction, and `O(1)` structural copy/paste/undo (`>1000×` faster than full-PDF serialization), paired with **Pure Full Screen (`⇧⌘F`)** and **Original / Warm Vellum / Dark Eye-Care** paper modes (`⇧⌘D`).

## Installation

### Option 1: Prebuilt Self-Contained Release (Recommended)

1. Download **`Vellum-2.16.0-macOS-arm64.dmg`** (or `Vellum-2.16.0-macOS-arm64.zip`) from the [**Releases**](../../releases) page.
2. Open the disk image and drag **`Vellum.app`** into **`/Applications`**.
3. Because community releases use local/ad-hoc code signing rather than an Apple notarized certificate, clear macOS Gatekeeper's quarantine attribute once before first launch:

```bash
xattr -cr /Applications/Vellum.app
open -a Vellum
```

### Option 2: Build & Package from Source

**Requirements**: macOS 14.0+ (Sonoma, Sequoia, or Tahoe) and Xcode / Command Line Tools with **Swift 6.0+**.

```bash
git clone <repository-url> Vellum
cd Vellum

# Compile Release binary, bundle CoreML model, and install to /Applications/Vellum.app
./scripts/build_app.sh

# Or build + package a distributable compressed UDZO .dmg image
./scripts/package_dmg.sh

# Run the 17-suite deterministic regression & benchmark runner
swift build -c release --product VellumTestRunner
./.build/release/VellumTestRunner
```

## LaTeX / Typst URL Scheme Integration (`vellum://`)

Configure your TeX editor or build hook to invoke Vellum's fail-closed `vellum://` URL router:

```bash
# Forward sync to 1-based page and PDF point coordinates (x, y)
open "vellum://sync?file=/absolute/path/to/manuscript.pdf&page=6&x=120&y=540&src=/absolute/path/to/main.tex&line=218"

# Open a PDF or scientific figure asset directly at a target page
open "vellum://open?file=/absolute/path/to/manuscript.pdf&page=10"
```

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘O` / `⌘T` | Open PDF or scientific figure asset / New tab |
| `⌘K` | Open Command Palette (fuzzy search actions, TOC headings, or `p42` page jump) |
| `⌘[` / `⌘]` | Navigate Back / Forward in viewport jump history |
| `⌘\` | Split active document into side-by-side comparison panes |
| `⌥⌘D` | Toggle real-time Pixel Visual Diff overlay in Split View |
| `⌥⌘7` | Toggle Research Index sidebar (Figures/Tables/Equations, Acronyms, Citation Back-Refs) |
| `⇧⌘T` | Toggle Contact Sheet full-window page management grid |
| `⇧⌘F` / `Esc` | Enter / Exit borderless Pure Full Screen reading canvas |
| `⇧⌘B` | Toggle dashed rectangular region selection tool (300 DPI PNG / Vector PDF copy) |
| `⇧⌘I` | Open Submission Preflight & Double-Blind Anonymizer sheet |
| `⇧⌘D` | Cycle 5K paper appearance (`Original` → `Warm Vellum` → `Dark Eye-Care`) |
| `⌃⌘S` | Show / Hide left navigation sidebar |
| `⌘1` / `⌘2` / `⌘3` | Continuous Scroll / Single Page / Two-Page Facing layout |
| `⌘+` / `⌘-` / `⌘0` / `⌘9` | Zoom In / Zoom Out / Actual Size (100%) / Fit to Width |
| `⌘F` / `⌘G` / `⇧⌘G` | Search in document (supports Exact Match) / Next / Previous match |
| `⌘R` | Manual flicker-free reload preserving exact viewport |
| `⌘S` / `⌘Z` | Save annotations atomically / Undo annotation or structural page edit |
| `⌘,` | Open Preferences |
| `⌘⇧ + Click` | Reverse SyncTeX jump from PDF point to `.tex` editor line |

## Architecture & Benchmarks

```text
Vellum/
├── Package.swift                  # Swift 6 manifest (Vellum, VellumCore, VellumTestRunner)
├── assets/
│   └── DocLayoutYOLO.mlmodelc/    # Compiled 19 MB INT8 CoreML layout detector (bundled into .app)
├── Sources/
│   ├── VellumCore/                # Pure, UI-independent Single Source of Truth (SSOT) engines
│   │   ├── DocLayoutCoreMLEngine.swift
│   │   ├── HoverPeekGeometry.swift
│   │   ├── AnnotationGeometry.swift
│   │   ├── VisualDiffEngine.swift
│   │   ├── ResearchDocumentIndexer.swift
│   │   ├── ScientificAssetInspector.swift
│   │   ├── PDFPreflightEngine.swift
│   │   ├── ForwardSyncRouter.swift
│   │   ├── OutlineSyncResolver.swift
│   │   ├── NavigationHistoryStack.swift
│   │   ├── PageStructuralOps.swift
│   │   └── VellumFileSafety.swift
│   └── Vellum/                    # Native AppKit + SwiftUI Liquid Glass desktop shell
├── Tests/
│   └── VellumCoreTests/           # 17 deterministic property, security & benchmark test suites
└── scripts/
    ├── build_app.sh               # Release compiler, vector .icns builder & atomic /Applications installer
    └── package_dmg.sh             # Self-contained UDZO .dmg packager with SHA-256 verification
```

| Subsystem Benchmark (Apple Silicon, Release `-O`) | Measured Latency / Speedup |
| :--- | :--- |
| Pre-indexed CoreML Cross-Reference Hover Peek lookup | **`0.043 ms`** (instantaneous popup) |
| Cold on-demand `DocLayout-YOLO (1024×1024)` page layout index | **`~355 ms/page`** (cached up to 192 pages) |
| Single-pass `ResearchDocumentIndexer` (100-page manuscript, 270 floats) | **`32.7 ms`** (`0 ms` cost on PDF open) |
| Real-time Split-View `VisualDiffEngine` (`640 px` vs. `2600 px` naive) | **`0.55 ms/page`** (**`11.2×`** speedup) |
| Structural Page Copy/Paste (`10 pages × 20` iterations) | **`0.124 ms`** (**`128.8×`** faster than serialization) |
| Structural Page Undo Snapshot (`60-page PDF × 20` iterations) | **`0.064 ms`** (**`1,034×`** faster than full-PDF snapshot) |

## Release Checksums (`v2.16.0`)

| Artifact | Size | SHA-256 |
| :--- | :--- | :--- |
| `Vellum-2.16.0-macOS-arm64.dmg` | `17 MB` | `df6fe03bd11f0846843eb8ce48b3c95ecbaaae495e5f14f5377cc5d9b8f10278` |
| `Vellum-2.16.0-macOS-arm64.zip` | `17 MB` | `e4f088a43c80315e88d48d64f32cb489a525c53ead3727c26591110e16d90f07` |

## License

Released under the [MIT License](LICENSE).

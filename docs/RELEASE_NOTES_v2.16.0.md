# Vellum v2.16.0 — MinerU Vector-Snap Kernel, 300 DPI & Multi-Item Grid Hover Peek

## Highlights

- **MinerU Vector-Stream & Text-Span Snap Kernel (`DocLayoutCoreMLEngine` + `CGPDFScanner`)**
  - Fuses the bundled self-contained `DocLayout-YOLO (DocStructBench, INT8 CoreML, 19 MB)` detector with MinerU's (`magic-pdf` / `docvortex`) post-detection geometric vector kernel (`< 0.6 ms/page`), keeping the entire self-contained `Vellum.app` at **~26 MB** (`~17 MB` compressed `.dmg` / `.zip`).
  - Splits two-column `PDFSelection` lines cleanly across vertical white gutters, recovers full-column vector caption blocks even when misclassified as plain text, rejects mid-paragraph line-wrapped inline citations (e.g., `...reported in\nFig. 2. The...`), snaps embedded PDF `Image`/`Form` XObjects and vector plot axes/ticks, and wraps Figures and Tables in a comfortable **12.5 pt** breathing margin (8.0 pt valley-clamped on Equations) with zero running-header or footer bleed.
- **Print-Grade 300 DPI Retina Hover Peek (`4.17×` Supersampling)**
  - Lifts the previous `1120 px` (`~134 DPI`) preview cap to **300 DPI (`4.17×`, up to `3400 px` single-card / `2400 px` per multi-grid sub-card)** with high-quality CGContext interpolation and subpixel font smoothing.
- **Multi-Figure, Multi-Table & Mixed Multi-Item Grid Hover Peek (`≤ 3` per Row, Multi-Row Wrap)**
  - Parses ranges, lists, and cross-kind conjunctions (`Figs. 2–4`, `Fig. 2 and 4`, `Tables 1–3`, `Tables I–III`, `Equations (2) and (3)`, `Fig. 2 and Table 1`, `图 2–4 和表 1`), deduplicates same-figure subpanels (`Fig. 2a–c` -> `1` whole `Fig. 2`), resolves items across the target page and adjacent/document pages, and displays them side-by-side in an adaptive multi-row grid (**at most 3 items per row**, wrapping vertically onto multiple rows when `≥ 4` items).
- **Streamlined Header & 100% Reliable Click-to-Jump Navigation**
  - Removes the top-right `"Click to jump"` label from Hover Peek cards and hardens `InteractivePDFView` click navigation so edge-tolerance clicks, `/XYZ null` (`Inf`/`NaN`) PDF destinations, and highlighted links jump reliably every time.

## Verification

- **Compiler**: Swift 6.0 Release build (`arm64-apple-macosx14.0`, macOS 26.2 SDK) — `0 errors, 0 warnings`.
- **Automated Test Suite**: `18 / 18` unit & benchmark tests passing (`VellumTestRunner`), warm layout cache lookup `0.05 ms`.

# Vellum v2.16.0 — Native PSD Quick Look, Zero-Dependency Compression & Archive Studio, and 300 DPI Hover Peek

## Highlights

- **Zero-Dependency Scientific Compression & Archive Studio (`⌥⌘C`)**
  - **PDF 4-Tier Slimming (`PDFCompressionTier`)**: Lossless structure optimization, `300 DPI` journal (`0.88`), `150 DPI` review (`0.76`), and `96 DPI` compact (`0.60`) tiers via custom native `QuartzFilter` dictionaries, with fail-closed monotonic non-expansion protection and optional Author/Creator/Title/Subject/Keywords metadata scrubbing.
  - **PSD & Raster Figure Compression (`AssetCompressionFormat`)**: Pure-Swift deterministic **256-color RGBA Median-Cut PNG8 quantizer (`IndexedPNG8Quantizer`)** preserving full 8-bit `PLTE` + `tRNS` alpha, `pHYs` physical DPI chunks, and adaptive None/Up scanline filtering (up to `98.8%` size reduction on multi-channel PSDs), alongside **lossless LZW-TIFF**, lossless 32-bit PNG, hardware **HEIC/JPEG**, single-page physical-DPI figure PDF, and configurable dimension caps (`Original` / `4096` / `2400` / `1600 px`).
  - **Lossless SVG Vector Minifier (`minifySVG`)**: Strips XML comments, `<metadata>`, and editor namespaces while rounding float coordinates strictly inside geometry attributes (`d`, `points`, `viewBox`, `transform`) and preserving `<text>` verbatim.
  - **In-Process Multi-Format Archive Packager (`PureArchiveCodec`)**: Zero-subprocess PKZIP 2.0 (`.zip`, UTF-8 `0x0800`, IEEE 802.3 CRC-32, Deflate/Store) and POSIX `ustar` (`.tar.gz`, `.tar.xz`) powered by system `libcompression`, with Zip-Slip path sanitization, live background size-reduction preview, optional `.md` annotations export, and atomic file writes.
- **Native PSD Composite Decoder & Embedded Finder Quick Look Extensions**
  - **Pure-Swift `PSDCompositeDecoder`**: Strictly implements Adobe's signed `int16 layerCount` specification (`layerCount >= 0` treats channel 4+ as saved selection masks rather than premultiplied alpha, fixing macOS `ImageIO` erasing subjects in multi-channel PSDs; `layerCount < 0` composites true transparency) with `8BIM 0x03ED` DPI parsing, sRGB normalization, Fit-to-Window viewport geometry, and sidebar asset thumbnail cards.
  - **Finder Quick Look Double PlugIns**: Bundles sandboxed `VellumQuickLookPreview.appex` (`QLPreviewProvider`) and `VellumQuickLookThumbnail.appex` (`QLThumbnailProvider`) inside `Contents/PlugIns/` with layered codesigning, restoring native macOS Spacebar preview and Finder icon thumbnails for `.psd` files.
- **MinerU Vector-Snap Kernel, 300 DPI Multi-Grid Hover Peek & 3-Wave Core Slimming**
  - Fuses the bundled `19 MB` INT8 `DocLayout-YOLO` CoreML model with MinerU's `CGPDFScanner` vector-snap kernel (`12.5 pt` breathing margins, `300 DPI` supersampling, adaptive `≤ 3`/row multi-figure/table grids).
  - Completes 3 architectural waves across `VellumCore` and `Sources/Vellum`: bijective `UprightPageSpace`, `14.5×` UTF-16 `ResearchDocumentIndexer` (`2.64 ms` / 100 pages), `993×` single-page jump, `196.7×` binary-search 2D drag index, `32.5×` TOC scroll sync, `21.5×` UTF-8 command palette, and equal-length `/Producer` fingerprint scrubbing for double-blind exports.

## Verification

- **Compiler**: Swift 6.0 Release build (`arm64-apple-macosx14.0`) — `0 errors, 0 warnings`.
- **Formal Invariant Suite**: **`35 / 35` passed** (`VellumTestRunner`, including `Phase10` PSD signed `layerCount`/viewport geometry and `Phase11` PNG8/LZW-TIFF/SVG/ZIP/TAR.GZ/TAR.XZ invariants).
- **External CLI & Signature Checks**: Cross-verified generated `.zip`, `.tar.gz`, and `.tar.xz` archives with `/usr/bin/unzip -t`, `/usr/bin/tar -tzvf`, and `/usr/bin/tar -tJvf`; verified layered app + `.appex` signatures via `codesign --verify --deep --strict`.

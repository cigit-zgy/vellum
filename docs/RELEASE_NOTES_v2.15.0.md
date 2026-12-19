## Vellum v2.15.0 (Build 26) — Self-Contained CoreML Layout Engine & Precision Hover Peek

**English** | **简体中文** | **日本語**

### Highlights (English)
- **100% Self-Contained Single-Bundle Distribution (`26 MB` `.app` / `17 MB` `.dmg`)**: Bundles the INT8 weight-quantized `DocLayout-YOLO (DocStructBench, 1024×1024)` native Apple CoreML layout detector directly inside `Vellum.app/Contents/Resources/DocLayoutYOLO.mlmodelc`—zero Python, server, or internet dependencies.
- **Precision Whole-Float & Multi-Line Equation Cropping Engine**:
  - **Hard Header / Footer / Watermark Subtraction**: Zero-exemption hard clipping eliminates running journal headers, page numbers, side download watermarks, and review line-number columns while keeping compact `4.5 pt` margins (`up to 90% × 74%` detail-first Hover Peek card).
  - **Indivisible Ink-Band & Pure-White-Valley Equation Splitting**: Preserves multi-deck fractions (`\frac{A}{B}`), summations, and wrapped bottom-right equation tags `(19)` across full active column width while cleanly separating consecutive stacked equations (`Equations (19)–(21)`) and excluding prose lead-ins and `where` parameter blocks.
  - **Complete Multi-Panel Figures & 90° Landscape Wide Tables**: Unifies all `A/B/C/D` subpanels with 100% of long *Nature*/*Cell* captions; captures complete tables with bottom footnotes and automatically renders 90° landscape tables upright.
- **Streamlined Workspace**: Removed the legacy PDF Binder sheet (`⇧⌘M`) to keep Vellum focused on fast reading, visual diffing, research indexing, and double-blind submission preflight.
- **Verified Quality**: Validated across 15 real academic PDFs and 17 deterministic regression/benchmark suites (`0.043 ms` warm Hover Peek lookup, `0` compiler errors/warnings).

### 核心更新（简体中文）
- **100% 单包自包含离线发行（`.dmg` 仅 `17 MB`）**：将 INT8 量化 `DocLayout-YOLO (1024×1024)` 原生 CoreML 版面检测模型直接内置于 `Vellum.app`，拖入 `/Applications` 即拥有完整功能，无需任何外部环境。
- **10 项学术裁剪规则全量落地**：零豁免硬剔除期刊页眉、页码、侧边水印与审稿行号；基于 `1024×1024` 灰度不可分割墨迹带与纯白谷切分引擎，完整保留复杂分式与折行右端公式编号、精准拆分连排公式组并剔除 `where` 解释行；支持 90° 横排宽表正向水平直读、多子图 + 超长双栏图注 100% 完整预览。
- **工作流精简**：移除 `Manuscript + SI Lossless Binder` 模块，聚焦核心精读、分屏像素 Diff、单遍科研索引与双盲投稿匿名预检。

### 主な更新内容（日本語）
- **完全自己完結型シングルバンドル配布（`.dmg` `17 MB`）**：INT8 量子化済み `DocLayout-YOLO (1024×1024)` CoreML モデルを `Vellum.app` 内に標準同梱。外部依存なしで全機能がオフライン動作します。
- **高精度ホバープレビュー切り出しエンジン**：ランニングヘッダ・頁番号・透かしを完全ハード除去。不可分インクバンド＆純白バレー分割により多段分数や連立数式を正確に単一式ごとに分離し、90° 横組み大型表の正立表示およびマルチパネル図＋長文キャプションの完全保持を実現しました。
- **機能整理**：PDF Binder 機能を廃止し、学術論文の精読・分割視覚 Diff・全文リサーチインデックス・二重盲検プリフライトに特化しました。

### First-Launch Note (macOS Gatekeeper)
After dragging `Vellum.app` into `/Applications`, run once in Terminal to clear macOS quarantine on community-signed builds:

```bash
xattr -cr /Applications/Vellum.app
```

### SHA-256 Checksums

| Asset | Size | SHA-256 |
| :--- | :--- | :--- |
| `Vellum-2.15.0-macOS-arm64.dmg` | `17 MB` | `df6fe03bd11f0846843eb8ce48b3c95ecbaaae495e5f14f5377cc5d9b8f10278` |
| `Vellum-2.15.0-macOS-arm64.zip` | `17 MB` | `e4f088a43c80315e88d48d64f32cb489a525c53ead3727c26591110e16d90f07` |

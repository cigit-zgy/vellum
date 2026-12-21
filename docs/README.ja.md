<div align="center">
  <img src="../assets/branding/icon.svg" width="88" height="88" alt="Vellum" />
  <h1>Vellum</h1>
  <p><strong>研究者と LaTeX / Typst 執筆者のための macOS ネイティブ学術 PDF・図版リーダー</strong></p>
  <p>
    <a href="../../../releases"><img src="../assets/branding/badge-release.svg" alt="v2.16.0" /></a>
    <img src="../assets/branding/badge-platform.svg" alt="macOS 14.0+" />
    <img src="../assets/branding/badge-swift.svg" alt="Swift 6.0" />
    <img src="../assets/branding/badge-coreml.svg" alt="CoreML INT8" />
    <a href="../LICENSE"><img src="../assets/branding/badge-license.svg" alt="MIT" /></a>
  </p>
  <p><a href="../README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <strong>日本語</strong></p>
</div>

**Vellum** は `Swift 6`・`AppKit`・`PDFKit`・`CoreML` 製リーダーです（macOS 14+）。単一アプリに `19 MB` INT8 `DocLayout-YOLO`、MinerU ベクター吸着カーネル、Finder Quick Look PSD 拡張、外部依存ゼロの圧縮アーカイブエンジンを内蔵します。

## 主な機能

- **300 DPI ホバー表示**：参照をサブミリ秒で即時表示。`12.5 pt` 余白と並列グリッド（1 行 ≤3 枚）対応。
- **無点滅更新 & SyncTeX**：表示位置維持の自動再読込、`⌘⇧+クリック` 逆ジャンプ、順方向同期。
- **ネイティブ PSD & Quick Look**：純 Swift 合成デコーダ（符号付き `layerCount`・`8BIM` DPI）と Finder プレビュー／サムネイル拡張を同梱。
- **圧縮 & アーカイブ（`⌥⌘C`）**：PDF 4 段階軽量化、256 色 RGBA PNG8 量子化、可逆 LZW-TIFF、SVG 最適化、`.zip` / `.tar.gz` / `.tar.xz` 梱包。
- **注釈・比較・索引**：ハイライト統合、`⇧⌘B` 300 DPI 切出し、視覚差分（`⌥⌘D`）、二重盲検出力（`⇧⌘I`）、100 頁 `2.6 ms` 索引（`⌥⌘7`）。

## 導入とビルド

[Releases](../../../releases) の `.dmg` 導入後、初回のみ `xattr -cr /Applications/Vellum.app` を実行。ビルド：`./scripts/build_app.sh` · `./scripts/package_dmg.sh`。

## 構成とライセンス

`Sources/` · `assets/` · `tests/` · [設計仕様](../references/architecture.md) · [文書索引](README.md) · [MIT](../LICENSE)

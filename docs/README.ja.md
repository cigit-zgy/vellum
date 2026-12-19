<div align="center">
  <img src="../assets/branding/icon.svg" width="88" height="88" alt="Vellum" />
  <h1>Vellum</h1>
  <p><strong>研究者と LaTeX / Typst 執筆者のための macOS ネイティブ学術 PDF リーダー</strong></p>
  <p>
    <a href="../../../releases"><img src="../assets/branding/badge-release.svg" alt="v2.16.0" /></a>
    <img src="../assets/branding/badge-platform.svg" alt="macOS 14.0+" />
    <img src="../assets/branding/badge-swift.svg" alt="Swift 6.0" />
    <img src="../assets/branding/badge-coreml.svg" alt="CoreML INT8" />
    <a href="../LICENSE"><img src="../assets/branding/badge-license.svg" alt="MIT" /></a>
  </p>
  <p><a href="../README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <strong>日本語</strong></p>
</div>

**Vellum** は `Swift 6`・`AppKit`・`PDFKit`・`CoreML` 製リーダーです（macOS 14+）。単一 `26 MB` アプリに `19 MB` INT8 `DocLayout-YOLO` と MinerU ベクター吸着カーネルを内蔵し、外部依存ゼロで動作します。

## 主な機能

- **300 DPI ホバー表示**：参照を `0.04 ms` 即時表示。`12.5 pt` 余白と並列グリッド（1 行 ≤3 枚）対応。
- **無点滅更新 & SyncTeX**：表示位置維持の自動再読込、`⌘⇧+クリック` 逆ジャンプ、順方向同期。
- **注釈とベクター出力**：ハイライト統合・アトミック保存、`⇧⌘B` で 300 DPI PNG / ベクター PDF コピー。
- **分割比較と投稿検版**：並列分割（`⌘\`）、視覚差分（`⌥⌘D`）、図版検査、二重盲検出力（`⇧⌘I`）。
- **研究索引と一覧管理**：100 頁を `33 ms` 索引化（`⌥⌘7`）、Contact Sheet（`⇧⌘T`）高速編集。

## 導入とビルド

[Releases](../../../releases) の `.dmg` 導入後、初回のみ `xattr -cr /Applications/Vellum.app` を実行。ビルド：`./scripts/build_app.sh` · `./scripts/package_dmg.sh`。

## 構成とライセンス

`Sources/` · `assets/` · `tests/` · [設計仕様](../references/architecture.md) · [文書索引](README.md) · [MIT](../LICENSE)

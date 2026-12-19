# Vellum 静态资源清单

- `DocLayoutYOLO.mlmodelc.tar.gz`：INT8 权重量化端侧 `DocLayout-YOLO (DocStructBench, 1024×1024, 10-class)` 编译态 CoreML 模型归档包（压缩态 `15 MB`，解压态 `19 MB`），由 `scripts/build_app.sh` 自动解包内嵌至 `Vellum.app/Contents/Resources/DocLayoutYOLO.mlmodelc`，CLI 测试时自动解包缓存至 `tmp/DocLayoutYOLO.mlmodelc`。
- `branding/`：仓库 `README.md` 与多语种文档共享的矢量应用图标（`icon.svg`）及状态徽章（`badge-*.svg`）。

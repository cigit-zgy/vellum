<!-- skill-zgy-layout: v1 -->
# Vellum 项目协作与目录治理契约

Vellum 是面向科研人员与 LaTeX / Typst 作者的 macOS 原生（`Swift 6` · `AppKit` · `PDFKit` · `CoreML`，macOS 14.0+）学术 PDF 与科研图表阅读器，内置 `DocLayout-YOLO` INT8 端侧版面推理与 MinerU `CGPDFScanner` 矢量吸附双内核悬停预览引擎。

## 构建、测试与打包入口

所有命令均在仓库根目录以相对路径执行，严禁引入宿主机个人绝对路径：

1. 编译 Release 应用包（输出至 `tmp/build/Vellum.app`，可选跳过 `/Applications` 安装）：
   `./scripts/build_app.sh --skip-install`
2. 运行 `VellumCore` 确定性属性、安全边界与性能基准测试套件（35 组）：
   `BIN_DIR=$(swift build --disable-sandbox -c release --show-bin-path) && swift build --disable-sandbox -c release --product VellumTestRunner && "$BIN_DIR/VellumTestRunner"`
3. 构建并打包自包含压缩磁盘镜像：`./scripts/package_dmg.sh --no-install`。复用已构建的应用包时可加 `--skip-build`。默认输出带版本号的 `tmp/build/Vellum-<version>-macOS-arm64.dmg`，校验通过后更新主检出目录旁的 `Vellum-latest.dmg`。指定 `--output` 时仅使用指定路径。

## 标准目录职责契约

| 目录 / 文件 | 职责边界 | 版本控制策略 |
| :--- | :--- | :--- |
| `assets/` | 静态资源与端侧模型：`DocLayoutYOLO.mlmodelc/`（19 MB INT8 模型）与 `branding/`（矢量图标及徽章） | 入库追踪 |
| `00_archive/` | 本地历史废弃物、旧实验草稿与离线归档材料 | `.gitignore` 忽略 |
| `scripts/` | 构建组装（`build_app.sh`）、DMG 打包（`package_dmg.sh`）与 GitHub 发布脚本（`publish_github_release.sh`） | 入库追踪 |
| `references/` | 长期有效的架构契约、坐标系变换不变量与原子写回规范 | 入库追踪 |
| `docs/` | 过程记录与多语种文档：`worklog/`（日卡与主题索引）、`logs/`（永久运行日志）、`DEV_DIARY.md`、多语 README 与发行说明 | 入库追踪（`docs/logs/` 严禁忽略或删改） |
| `tests/` | `VellumCore` 自动化回归与几何/安全/性能基准测试套件（`tests/VellumCoreTests/`） | 入库追踪 |
| `tmp/` | 临时产物、编译输出（`tmp/build/`）与 Git 隔离工作树（`tmp/wt-*`） | `.gitignore` 忽略 |

## 协作红线

1. **隔离开发**：多文件改动或重构统一在 `tmp/wt-<YYMMDD>-<slug>` 独立分支工作树中推进，通过测试与 `preflight.py` 校验后再合入 `main`。
2. **日志永久留存**：`docs/logs/<YYMM>/` 仅允许追加写入并随 Git 永久追踪，严禁删除、覆盖或加入 `.gitignore`。
3. **零宿主路径泄漏**：所有入库源码、脚本、工作日志与运行日志严禁出现个人宿主路径（如用户主目录绝对路径或 `file://` 本地绝对链接）。

## 根目录授权例外

以下条目经用户明确授权保留于仓库根目录，以兼容 Swift Package Manager 原生编译与 GitHub 开源协议自动识别：

- `Package.swift`：2026-12-20 用户授权保留于根目录，Swift 6 原生包清单入口（定义 `VellumCore`、`Vellum` 与 `VellumTestRunner`）
- `Sources`：2026-12-20 用户授权保留于根目录，SwiftPM 标准源码目录（含 `Sources/VellumCore` 单一真相源内核与 `Sources/Vellum` 原生桌面交互层）
- `LICENSE`：2026-12-20 用户授权保留于根目录，MIT 开源许可证标准识别入口
- `.build`：2026-12-20 用户授权保留于根目录（已入 `.gitignore`），SwiftPM 本地增量编译缓存目录
- `.swiftpm`：2026-12-20 用户授权保留于根目录（已入 `.gitignore`），SwiftPM 与 Xcode 工作区本地状态目录

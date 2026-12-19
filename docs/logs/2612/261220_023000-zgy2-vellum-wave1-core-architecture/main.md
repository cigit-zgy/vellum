---
run_id: 261220_023000-zgy2
span_id: main
parent_span: none
model: Gemini
started_at: '2026-12-20T01:18:00+08:00'
status: done
worklog: ['261220']
continues: 261220_002500-zgy1
affected_projects: ['Vellum']
tags: [architecture, performance, invariants, testing]
ended_at: '2026-12-20T02:30:00+08:00'
---

# vellum-wave1-core-architecture

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 01:30:00 | 基线剖析与四项隐式缺陷定位

在 `main`（`4177c11`）上对 `HoverPeekGeometry.swift`（`3,380` 行，`156,270` B）与 `DocLayoutCoreMLEngine.swift`（`3,261` 行，`148,074` B，合计 `6,641` 行）执行实证探针测量，定位四项架构级根因问题：

1. `PDFPage.draw(with: .cropBox)` 在非零 `cropBox.origin` 下被重复叠加 `translateBy(-minX, -minY)` 导致画布二次偏移，且 `0°` 旋转下 `resolveSmartCrop` 漏减 `cropBox.origin`；
2. `pageComputeLocks` 无引用计数删除导致三线程并发请求同页时发生删锁竞态；
3. `locateBundledModelURL()` 原地非原子解包 `DocLayoutYOLO.mlmodelc.tar.gz`，且 CLI 沙箱下请求 `.all` 触发 ANE 沙箱扩展失败（加载耗时 `348.4 ms` vs `.cpuAndGPU` `162.8 ms`）；
4. `resolveTargetAcrossDocument` 使用非锚定正则扫描全文，在含正文内联提及（如 `As shown in Fig. 4`）的页面逐页触发 CoreML 推理，同时行级循环内重复动态编译 `NSRegularExpression`。

## 02:05:00 | 单一真相源重构、配置外置与 50.10% 结构性瘦身

在隔离工作树 `tmp/wt-261220-core-arch`（分支 `refactor/261220-core-arch`）完成核心合并与公共下沉：

- 建立 `HoverPeekConfig` 外置配置契约（支持 XDG 配置目录 JSON 与 `VELLUM_*` 环境变量，并由 `validated()` 实施失败闭合边界钳制）；
- 建立 `UprightPageSpace` 严格双射坐标空间与 `AcademicLayoutGrammar` 表驱动预编译学术版面语法表（循环内零动态正则编译）；
- 废止 `HoverPeekGeometry` 中重复的第二套启发式文本/表格/公式版面引擎，统一路由至 `DocLayoutCoreMLEngine` + `420 px` 像素连通域回退隔离器，并抽离共享的灰度中缝与墨迹紧致包围盒算子；
- 在 `DocLayoutCoreMLEngine` 中实现 `.DocLayoutYOLO.staging.<uuid>` 暂存校验原子部署、引用计数 `InflightLock` 单飞锁、完备几何签名 LRU 缓存、`Accelerate` `vImageMatrixMultiply_ARGB8888ToPlanar8` SIMD 灰度转换、参数化 `pairFloatsWithCaptions` 图表配对与 `DocumentAnchorIndex` $O(1)$ 文档锚点路由；
- 双文件总行数由 `6,641` 行降至 `3,314` 行（`-50.10%`，净减 `3,327` 行；体积由 `304,344` B 降至 `176,702` B，`-41.94%`），且零单行挤压、零变量名缩写、零断言放宽。

## 02:26:00 | 形式化不变量固化与 23 组套件实证验收

新增 `references/hover-peek-invariants.md` 与 `tests/VellumCoreTests/ArchitectureInvariantTests.swift`（覆盖 `UprightPageSpace` 400 次随机双射与非零 `cropBox` 回归、恶意环境变量/损坏配置失败闭合、网格行划分双射与 300 次分类器幂等去重、16 线程单飞并发等价性与旋转缓存失配、12 页手稿跨页路由 `9.0x` 实测加速）。执行 `swift build --disable-sandbox -c release && ./.build/release/VellumTestRunner`，零编译器告警，`23 passed, 0 failed`。

---
run_id: 261219_231500-5331
span_id: main
parent_span: none
model: Gemini
started_at: '2026-12-19T19:20:00+08:00'
status: done
worklog: ['261219']
continues: none
affected_projects: ['Vellum']
tags: [execution, release]
ended_at: '2026-12-19T23:40:00+08:00'
---

# vellum-coreml-hover-peek

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 20:15:00 | VellumCore 抽离与 DocLayout-YOLO INT8 CoreML 内嵌

将版面检测、悬停几何裁剪、韦恩图式标注合并、像素视觉差分、科研索引与原子文件写回抽离至 `Sources/VellumCore`，并将 `19 MB` INT8 权重量化 `DocLayoutYOLO.mlmodelc` 随 `scripts/build_app.sh` 内嵌至 `Vellum.app/Contents/Resources/`。移除冗余 `Manuscript + SI Lossless Binder` 功能。

## 23:35:00 | Release 编译、17 组基准回归与三语发行资产校验

执行 Swift 6 Release 构建（`0 errors, 0 warnings`），`VellumTestRunner` 全部 `17 passed, 0 failed`（热缓存悬停查询 `0.043 ms`），完成英/中/日三语 README 与 `v2.15.0` 自包含 DMG/ZIP 打包校验。

---
run_id: 261220_002500-zgy1
span_id: main
parent_span: none
model: Gemini
started_at: '2026-12-20T00:05:00+08:00'
status: done
worklog: ['261220']
continues: 261219_231500-5331
affected_projects: ['Vellum']
tags: [execution, governance, release]
ended_at: '2026-12-20T00:35:00+08:00'
---

# vellum-mineru-and-zgy-layout

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 00:12:00 | MinerU CGPDFScanner 矢量吸附内核与 300 DPI 多图表并列网格

在 `Sources/VellumCore/DocLayoutCoreMLEngine.swift` 与 `HoverPeekGeometry.swift` 中落地 `CGPDFScanner` 矢量路径/XObject 包围盒提取、双栏中缝文本跨度切分、正文包裹引用剔除及 `12.5 pt` 呼吸留白；升级 300 DPI 超采样渲染与单行最多 `3` 张卡片的多图多表跨页并列网格，移除右上角 `Click to jump` 并修复点击卡片直跳。`VellumTestRunner` `18 passed, 0 failed`。

## 00:28:00 | skill-zgy 目录树规范化迁移与门禁校验

在隔离工作树 `tmp/wt-261219-zgy-layout`（分支 `chore/261219-zgy-layout`）完成根目录收敛：新增 `AGENTS.md` 并登记 5 项 SwiftPM/开源授权例外，`Tests/` 改为 `tests/`，`DEV_DIARY.md` 移入 `docs/DEV_DIARY.md`，`docs/assets/*.svg` 移入 `assets/branding/`，构建产物统一收拢至 `tmp/build/`，补齐 `00_archive/` 与 `references/`，并将 15 份历史运行日志与 5 张历史工作日志日卡无损归入 `docs/logs/2612/` 与 `docs/worklog/` 纳入 Git 永久追踪。

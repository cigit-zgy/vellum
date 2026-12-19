---
run_id: 261210_151537-4d3b
span_id: main
parent_span: none
model: Gemini 4 Neon (High)
started_at: '2026-12-10T15:15:37+08:00'
status: done
cadence: normal
worklog: ['261210']
continues: none
affected_projects: []
rules_sha: 60c703374279
ended_at: '2026-12-10T15:16:35+08:00'
---

# vellum-zero-horizontal-pdf-margins

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

`2026-12-10 15:16:35` | **构建与安装完成**
- 刚完成：移除 PDF 左右 12pt 页边距并强制 overlay 滚动条消除外接鼠标右侧 15pt 留白，2.13.3 (24) Release 构建与严格签名原子安装通过
- 正在做：更新双层日志、提交本地 commit 并执行全部 Collab Core 门禁校验
- 下一步：全部门禁 PASS 后交付汇报

## 15:16:35 | 去除主 PDF 左右边距与外接鼠标右侧滚动条占位，最大化页面显示宽度

- VellumPDFView.swift：将 pageBreakMargins 由 NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12) 改为 NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)，左右边距在 PDFView 实测探针中由 15.09pt/侧降为 0.0pt/侧，同时保留 8pt 上下页间分隔。
- VellumPDFView.swift：在 applyScrollInsets 与 Coordinator.attach 中将 PDFView 内置 NSScrollView 锁定为 .overlay 滚动条并监听 preferredScrollerStyleDidChangeNotification，彻底消除外接鼠标模式下右侧 15pt 传统滚动条占位缝隙，单栏与左右分屏均最大化展示 PDF。
- scripts/build_app.sh：升级至 2.13.3 (24)，Release 编译（10.13s）、严格签名与原子安装通过。

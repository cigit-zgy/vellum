---
run_id: 261210_103109-cead
span_id: main
parent_span: none
model: Gemini 4 Neon (High)
started_at: '2026-12-10T10:31:09+08:00'
status: done
cadence: normal
worklog: ['261210']
continues: none
affected_projects: []
rules_sha: 60c703374279
ended_at: '2026-12-10T10:32:22+08:00'
---

# vellum-restore-capsule-hud-12pt

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 10:32:22 | 恢复胶囊标签与中性玻璃页码并调整侧栏圆角为 12pt

- ContentView.swift：ReaderTabButton 配对底色与 ReaderTabPillSurface 全部从 Rectangle() 恢复为 Capsule()（与 2.12.1 19fccba 一致，继续直接作用于内容视图以保持文件名清晰）。
- VellumPDFView.swift：NativeScrollPageHUD 恢复为 2.12.1 中性液态玻璃背景与 NSColor.labelColor 无边框样式。
- SidebarView.swift：SidebarThumbnailCell.selectionShape 连续圆角由 8pt 调整为 12pt，多选相邻页保持中间无缝衔接。
- scripts/build_app.sh：版本升至 2.12.3 (20)，Release 构建（9.61s）、严格签名校验（valid on disk / satisfies its Designated Requirement）与原子安装均通过。

---
run_id: 261210_102803-a2af
span_id: main
parent_span: none
model: Gemini 4 Neon (High)
started_at: '2026-12-10T10:28:03+08:00'
status: done
cadence: normal
worklog: ['261210']
continues: none
affected_projects: []
rules_sha: 60c703374279
ended_at: '2026-12-10T10:28:33+08:00'
---

# vellum-corners-hud-color

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 10:28:33 | 2.12.2 视觉精修与验证

1. 侧栏缩略图选区圆角：SidebarView 采用 macOS 侧栏标准 8pt 连续圆角（UnevenRoundedRectangle），相邻多选自动将中间衔接角归零拼成整块，单选保持四角 8pt 连续曲率，与内层 4pt 缩略图符合 Apple HIG 层次比例。
2. 标签无圆角：ContentView ReaderTabPillSurface 与配对底色改为 Rectangle()（0pt 圆角），保留液态玻璃效果与文字清晰度。
3. 右下角页码同步标签强调色：VellumPDFView NativeScrollPageHUD 改为使用 VellumPalette.nsAccent 玻璃着色与 VellumPalette.nsOnAccent 文字，与选中标签完全同色且保持无边框。
验证：scripts/build_app.sh 零错误零警告构建并安装 2.12.2 (19)，codesign --verify --deep --strict 通过。

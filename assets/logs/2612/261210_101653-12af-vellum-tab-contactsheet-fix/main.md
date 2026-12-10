---
run_id: 261210_101653-12af
span_id: main
parent_span: none
model: Gemini 4 Neon (High)
started_at: '2026-12-10T10:16:53+08:00'
status: done
cadence: normal
worklog: ['261210']
continues: none
affected_projects: []
rules_sha: 60c703374279
ended_at: '2026-12-10T10:17:10+08:00'
---

# vellum-tab-contactsheet-fix

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 10:17:10 | 2.12.1 修复与验证

1. 标签文件名不可见：ContentView 新增 ReaderTabPillSurface 直接对 tabSegment 内容应用 .glassEffect（移除 .background 里的空 Capsule 与外层 ScrollView 内 VellumGlassGroup），确保 macOS 26 将文件名文本渲染在 NSGlassEffectView.contentView 内不再被遮挡。
2. 右键打开 Contact Sheet 卡顿：WorkspaceController.setContactSheetVisible 不再在打开时卸载 SidebarView 触发 PDFView 重排；ThumbnailImageCache 新增 anyCachedThumbnail 0ms 复用侧栏已有缓存图；PageThumbnailsView 新增 deferThumbnailRendering 在 0.34s 缩放动画期间暂停主线程 PDF 栅格化，网格加 .compositingGroup()；移除菜单外层多余 withAnimation。
验证：scripts/build_app.sh 零错误零警告构建 2.12.1 (18)，codesign --verify --deep --strict 通过，原子安装至 /Applications/Vellum.app。

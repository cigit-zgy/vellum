---
run_id: 261210_111808-489b
span_id: main
parent_span: none
model: Gemini 4 Neon (High)
started_at: '2026-12-10T11:18:08+08:00'
status: done
cadence: normal
worklog: ['261210']
continues: none
affected_projects: []
rules_sha: 60c703374279
ended_at: '2026-12-10T11:24:52+08:00'
---

# vellum-tab-reflow-nodivider-steady-switc

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 11:24:23 | 标签实动避让拖拽、去除侧栏中间柱子与零跳动切标签

- PageDragReorder.swift + ContentView.swift：新增 TabDragReflow 横向实动避让算法（58 组等宽与不等宽分屏配对标签探针全过），用直接 DragGesture 替代系统 onDrag/onDrop；拖动标签时轻抬浮起并随光标 120Hz 跟手移动，底下显示虚线胶囊落点框，其余标签以与缩略图一致的 spring(0.25, 0.85) 实时滑开让位，松手后丝滑弹入落点。
- ContentView.swift + SidebarView.swift：删除缩略图与主 PDF 之间的 SidebarResizeDivider（5pt 拖拽分割条），并在缩略图 ScrollView 隐藏滚动条指示器（.scrollIndicators(.hidden)）且去除 16pt 滚动条预留边，彻底消除两栏之间的可见竖柱。
- VellumApp.swift + ContentView.swift + SidebarView.swift + VellumPDFView.swift + WindowRouter.swift + WorkspaceController.swift + PureFullScreenBridge.swift + ReaderState.swift：ReaderWindowBody 改用稳定 mountOrder 的 ZStack 常驻挂载当前窗口全部标签页（非激活标签设置 AppKit isHidden、opacity(0)、allowsHitTesting(false) 并屏蔽非激活滚动通知；切换标签自动迁移 firstResponder 并保持顶栏稳定），切标签不再销毁重建 PDFView 也不触发三次异步 restoreViewport，PDF 完全静止零跳动；同时修复 captureViewportSnapshot 扣除 topInset 以提高热重载和拆窗精度。
- scripts/build_app.sh：升级至 2.13.0 (21)，Release 编译（11.05s）、严格签名与原子安装通过。

`2026-12-10 11:24:52` | **构建验证与收尾**
- 刚完成：完成 TabDragReflow 58 组几何探针、删除侧栏中间竖柱与滚动条、切换标签常驻挂载零跳动改造，2.13.0 (21) Release 编译与严格签名安装通过
- 正在做：补全进度记录并执行双层日志合并门禁校验
- 下一步：提交本地 commit 并汇报交付

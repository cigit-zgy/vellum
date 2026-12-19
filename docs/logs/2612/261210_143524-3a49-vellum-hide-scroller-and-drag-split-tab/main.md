---
run_id: 261210_143524-3a49
span_id: main
parent_span: none
model: Gemini 4 Neon (High)
started_at: '2026-12-10T14:35:24+08:00'
status: done
cadence: normal
worklog: ['261210']
continues: none
affected_projects: []
rules_sha: 60c703374279
ended_at: '2026-12-10T14:38:18+08:00'
---

# vellum-hide-scroller-and-drag-split-tab

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

`2026-12-10 14:38:18` | **构建与安装完成**
- 刚完成：底层 AppKit 透明零宽滚动条 + 拖标签下拉进入左右分屏对比 + 点别针一键拆分，2.13.1 (22) 编译签名原子安装通过
- 正在做：整理双层日志并执行合并门禁校验
- 下一步：提交本地 commit 并汇报交付

## 14:38:18 | 彻底移除缩略图底层滚动条竖柱，并实现标签下拉分屏对比与一键拆分

- PageDragReorder.swift + SidebarView.swift：新增 InvisibleOverlayScroller（零宽、不绘制、不拦截点击、兼容 overlay 滚轮滚动）并在 EnclosingScrollViewFinder(hideScrollers: true) 中持续绑定 KVO 与 preferredScrollerStyleDidChangeNotification，彻底消除外接鼠标模式下缩略图与主 PDF 之间的深灰垂直滚动条竖柱，同时保留 152pt 对称宽度与滚轮/触控板正常滚动。
- WorkspaceController.swift + WindowRouter.swift：新增 mergeSplitPane / detachSplitStatePreservingViewports 与 ReaderWindowTabs.mergeTabsForSplitView / separateSplitViewIntoTabs，直接复用活体 ReaderState 合并或拆分，不重新加载 PDF 且保留标注、撤销栈与精确阅读位置。
- ContentView.swift + VellumApp.swift：新增 TabSplitDragController 与 TabSplitDropOverlay。顶栏内水平拖依然为实动避让换序；把另一个已打开标签向下拖进阅读区（>=36pt，回顶 26pt 迟滞无闪烁）即出现左/右半屏毛玻璃落区与悬浮别针胶囊，松手立即合并为带 📎 的左右分屏对比；点击两个标签中间的 📎 图标或右键「拆分为两个标签页」可一键还原为两个独立标签。
- scripts/build_app.sh：升级至 2.13.1 (22)，Release 编译（10.76s）、严格签名与原子安装通过。

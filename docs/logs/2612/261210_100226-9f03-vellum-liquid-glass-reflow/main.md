---
run_id: 261210_100226-9f03
span_id: main
parent_span: none
model: Gemini 4 Neon (High)
started_at: '2026-12-10T10:02:26+08:00'
status: done
worklog: ['261210']
continues: none
affected_projects: []
rules_sha: cd1195ea0f81
ended_at: '2026-12-10T10:10:44+08:00'
---

# vellum-liquid-glass-reflow

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 10:10:44 | 七项体验改造实施与验证

1. 顶栏左右一致与防透出：在 VellumApp ReaderWindowBody 顶部统一放置全宽 VellumTopBarSurface（NSVisualEffectView .behindWindow .titlebar + Liquid Glass 顶缘光泽，窗内滚动内容不透出），侧栏与 PDF 均保持全高并预留 38pt 顶边距。
2. 向下滚动丝滑自动隐藏顶栏：WorkspaceController 新增 isTopChromeHidden，VellumPDFView 监听滚动方向（兼容 flipped/non-flipped，含 40pt 下滚/20pt 上滚滞回防抖），向下阅读时顶栏与红黄绿窗口按钮同步以 timingCurve(0.22, 1.0, 0.36, 1.0) 0.28s 丝滑隐去（零 PDFView frame 重排卡顿）；向上滚、回到页顶、鼠标移至顶缘 24pt 或打开搜索/缩图清单自动滑回。
3. 全应用液态玻璃元素：重写 VellumGlassModifier 去掉遮盖折射的厚底色，新增 VellumGlassControlModifier（侧栏按钮与标签栏胶囊液态玻璃），NativeScrollPageHUD 在 macOS 26+ 使用原生 NSGlassEffectView 且保持无边框。
4. PDF 滚动实时联动侧栏缩略图：VellumPDFView 滚动即刻更新 currentPageIndex，SidebarView 平滑滚动居中追踪当前页。
5. 1:1 Apple Preview 实动避让拖拽：PageDragReorder.swift 新增 PageDragReflow，基于拖起瞬间快照的静止基线帧实时计算 1D/2D 避让位移，拖起单页或多页时其余页以弹簧动画平滑滑开让位，落点在无动画事务中无缝提交。
6. Preferences 实时反馈：ReaderState 通过 Combine 订阅 AppSettings 的 defaultAppearance、warmthIntensity、darkContrast、defaultLayout、defaultZoomPreset，调滑动条或切换项时所有已打开 PDF 即时生效；调节液态玻璃时同步预览右下角页码 HUD。
验证：reflow_probe（1D + 2D + 741 组全排列）与 combined_probe（741 组重排 + Exact Match）全过；scripts/build_app.sh 零警告构建 2.12.0 (17)（sdk 27.2），codesign --verify --deep --strict 通过并原子安装至 /Applications/Vellum.app。

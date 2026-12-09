---
run_id: 261209_183828-247f
span_id: main
parent_span: none
model: Gemini 4 Neon (High)
started_at: '2026-12-09T18:38:28+08:00'
status: done
worklog: ['261209']
continues: none
affected_projects: []
rules_sha: cd1195ea0f81
ended_at: '2026-12-09T18:45:19+08:00'
---

# vellum-ux-fixes

<!-- AGENT_LOG_SUB_INDEX:BEGIN -->
（无子调用）
<!-- AGENT_LOG_SUB_INDEX:END -->

## 18:45:04 | 五项改造实施与验证

1. 搜索 Exact Match：ReaderState 新增 searchExactMatch 与精确匹配边界校验（区分大小写 + ASCII 词边界 + CJK 字面短语），ContentView findBar 新增切换按钮与 0/0 空结果反馈。
2. PDF Expert 风格拖拽重排：新增 PageDragReorder.swift（PageDragHitTest 1D/2D 落点算法、DragEdgeAutoScroller 边缘 60Hz 自动滚动、FloatingPageDragDeck 浮起多页堆叠预览与角标、水平/垂直带端帽插入线），替换 SidebarView 与 PageThumbnailsView 中与 Button/Tap 冲突的 SwiftUI onDrag/onDrop，并保留外部 PDF 拖入与右键菜单；PDFPageOperations 新增 moveChangesOrder 过滤无变化落点。
3. Preview 风格 Contact Sheet 动画：ContentView ReaderPaneView 实现当前阅读页到网格卡片的 Hero 缩放展开/收起过渡（timingCurve(0.22, 1.0, 0.36, 1.0) + 锚点网格缩放 1.24->1.0），统一右键菜单、⌥⌘6、Done、双击卡片与 Esc 入口。
4. 侧栏满宽半间距高亮：SidebarView 缩略图改为 LazyVStack(spacing: 0)、去掉列表外侧水平 padding、单元格垂直 padding 对称设为 11pt、背景满宽填充，相邻页点击各占间距一半。
5. 右下角页码去边框：VellumPDFView NativeScrollPageHUD 将 layer.borderWidth 设为 0、borderColor 设为 nil。
验证：combined_probe 通过（reorderPages + moveChangesOrder 741/741、verticalSlot 5/5、gridSlot 5/5、Exact Match 实测 normal=6/exact=3/cjk=1）；scripts/build_app.sh 构建 2.11.0 (16)（sdk 27.2）严格签名通过并原子安装至 /Applications/Vellum.app。

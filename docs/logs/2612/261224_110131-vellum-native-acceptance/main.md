# 2026-12-24 Vellum 原生实机验收

在 macOS 上使用独立 Release 应用副本与合成文件验收。通过原生可访问性树、屏幕画面和实际产物判断结果。系统已安装的 Vellum 使用独立进程。

## 发现与修复

初始验收版本从 A.pdf 第 2 页开启同文档分屏。实机画面显示左侧回到第 1 页，右侧从第 2 页起。SwiftUI 在进入 `HSplitView` 时重建左侧阅读视图。创建右侧窗格前保存左侧的现有视口，复用阅读器既有恢复路径。同文档和另一个文件两种分屏入口均应用这一处理。[分屏状态](../../../../Sources/Vellum/Models/WorkspaceController.swift)

## 实机结果

| 路径 | 观察 |
| --- | --- |
| 标签入口 | 原生右键显示 Finder、Export、Contact Sheet、Open Same PDF Side by Side、Open File on Right、Close Tab。加号打开文件选择器，取消后没有新标签。用加号从空白窗口打开 A.pdf 成功。 |
| 菜单与滚动 | Pages 的 Contact Sheet 能打开网格，View 没有重复项。重建版本上 `⌥⌘6` 打开网格。PDF 下滚使标签栏隐藏，上滚后标签与加号恢复。 |
| 同文档分屏 | 重建版本在 A.pdf 第 2 页进入分屏，两个窗格显示相同的页内容和阅读位置。Exit Split View 恢复单视图。 |
| 双文档分屏 | 在右侧打开 B.pdf；Visual Diff 显示差异，关闭后保持分屏。退出后出现 A.pdf 和 B.pdf 两个标签，B 保持选中。Move to New Window 将 B 放到一个独立窗口。 |
| PDF 和图像导出 | 面板显示 B.pdf、默认 PDF、整份 3 页。切换 PNG 后显示第 2 页，原生保存面板写出 B.png，系统工具确认其为 PNG 图像。 |
| 压缩与归档 | 无附件时显示 Single File 和单文件保存按钮。添加合成附件后自动选中 ZIP，隐藏 Single File。切换 TAR.GZ 并通过原生保存面板写出 A-bundle.tar.gz，系统 tar 列出 A-compressed.pdf 和 Supplement.txt。 |

重新构建 Release 副本，严格签名通过。35 组核心测试全部通过。原生工具在补做多文件同时选择和横向溢出时超时，未取得观察结果。未保存修改弹窗的按钮分支未重复实机点击。此前的定向回归覆盖失败替换、两份文档分离和保留未保存状态。[分屏定向验证](../261224_104434-vellum-split-export/main.md)

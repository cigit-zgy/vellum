# 2026-12-24 Vellum 标签栏调整与界面盘点

## 变更与验证

- 标签右键维持 6 个命令，关闭标签前设分隔线。加号在标签滚动区外调用现有打开路由。交换左右、拆分标签与关闭分屏集中在活动分屏的选项菜单。移动活动标签到新窗口进入 Window 菜单。
- `./scripts/build_app.sh --skip-install` 完成 Release 编译、应用包组装和 Quick Look 扩展签名。项目目录内副本被文件提供器附加 Finder 扩展属性。用 `ditto --noextattr --norsrc` 复制到本地临时目录后，`codesign --verify --deep --strict` 通过。
- `.build/release/VellumTestRunner` 执行 35 组核心测试，35 组通过，0 组失败。
- 已准备 8 个合成 PDF 用于实机验收。Gemini App 后台派发返回退出码 13，原因是项目没有已挂载的空闲会话。检查确认预建会话会打开连接文件夹菜单，本次保留验收单，5 项实机检查尚未执行。

## 界面盘点

1. 打开 A、B 的配对分屏。在标签右键点击 `Compare PDF in Split View` 会尝试把 B 换成 A，在 View 菜单则变成 `Close Split View`。另有 `Visual Diff` 从单篇文档直接打开同文档分屏。建议明确命令是否会替换右侧，以及区分并排阅读和像素对比。[分屏路由](../../../../Sources/Vellum/Models/WorkspaceController.swift#L181)
2. File 菜单的 `Export…` 默认格式已经是 PDF。单列 `Export as PDF…` 只是隐藏格式选择器，使用同一导出路径。保留通用入口即可覆盖当前两条路径。[PDF 导出路径](../../../../Sources/Vellum/Models/DocumentExport.swift#L111)
3. `Contact Sheet` 在 View 和 Pages 菜单重复。侧栏 `Thumbnails` 和 Contact Sheet 虽然都显示页面缩略图，但分别服务于阅读定位和大面积排页。建议让顶层菜单只保留一个 Contact Sheet，并保留右键快捷入口。[菜单命令](../../../../Sources/Vellum/VellumApp.swift#L205)
4. 在压缩面板中添加附件，再手动选择不打包。主文件和附加文件合计超过 1 项时，底层仍会选用 ZIP，按钮文字却依据手选格式显示保存压缩文件。建议让按钮与实际输出类型一致。[输出按钮](../../../../Sources/Vellum/Views/CompressionSheetView.swift#L90) [归档计算](../../../../Sources/Vellum/Views/CompressionSheetView.swift#L454)
5. 下滚阅读可隐藏整个标签栏，加号与侧栏入口一起消失。普通阅读和沉浸状态之间的切换影响基础导航。建议后续用实机走查确认普通阅读时需要持续可见的控件。[顶栏显示逻辑](../../../../Sources/Vellum/VellumApp.swift#L93)

# 2026-12-24 Vellum Contact Sheet 与归档验证

## 验证结果

- 静态检查确认 Pages 是菜单栏中唯一的 `Contact Sheet` 入口，`⌥⌘6` 随命令移入 Pages，标签右键和命令面板入口仍在。顶栏自动隐藏代码与基准提交逐行一致。
- `./scripts/build_app.sh --skip-install` 完成 Release App 和 Quick Look 扩展构建。去除文件提供器扩展属性的本地副本通过 `codesign --verify --deep --strict`。
- `.build/release/VellumTestRunner` 35 组通过，0 组失败。

| 定向回归 | 验证结果 |
| --- | --- |
| 单文件和带附件的默认输出 | 单文件输出 SVG。添加附件时有效格式为 ZIP，文件名、允许后缀和 UTType 均匹配。 |
| 显式归档格式和仅附件 | 显式 TAR.GZ 或 TAR.XZ 使用所选格式。仅随附文件时默认 ZIP。 |
| 无输入和不可读附件 | 无输入无产物，缺失附件也无产物。 |

系统 `unzip` 和 `tar` 可读取生成的 ZIP、TAR.GZ 和 TAR.XZ。含主文件的三个归档均包含压缩后的主文件和附件，仅附件的 ZIP 含 1 项。

## 实机检查状态

Gemini 会话池无已挂载 Vellum 的会话。菜单点击、格式选项即时更新及保存面板的实机交互尚未执行。

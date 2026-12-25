# 2026-12-24 Vellum 最新 Release 本机安装

- 从已合并的 `main` 提交 `332077873e951ee08ad592b37c63fcbaa8d69cff` 创建隔离工作树。构建完成的应用版本为 `2.16.0`，构建号为 `28`。
- 旧版运行中。先签名验证暂存应用，再作同卷原子交换，保留旧应用包备份。安装前后 Vellum 的运行进程相同，用户退出并重新打开后才会载入新二进制。
- 应用程序目录中的包通过 `codesign --verify --deep --strict`。已安装可执行文件与 Release 构建产物逐字节一致。LaunchServices 和两个 Quick Look 扩展注册均返回成功。新构建的 35 组 `VellumTestRunner` 核心测试全部通过。

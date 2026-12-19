# Codex Pad 0.1.0

面向已开启 KernelSU 的 ARM64 一加平板的本地开发预览版。软件包名为 dev.codexpad.app。这是独立开发的客户端，与 OpenAI 的官方 Android 应用分开。应用、命令、项目、浏览器和 Codex CLI 都在平板上运行。在线模型推理需要可用网络和自己的账户。

## 快速验证

1. 在 KernelSU 中给 Codex Pad 授予超级用户权限。若应用在授权前已经运行，彻底退出后重开。点击「连接环境」，左下角出现绿色「Ubuntu · 本地」表示服务已连接。首次安装从 APK 解包，预留至少 2 GB 空闲空间。
2. 点设置里的「离线自检」，核对 Python 命令并点「仅批准这一次」。真实 Codex CLI 由本机模拟的 Responses 服务驱动，Flutter 处理命令申请，Python 实际计算 6 × 7，收到 42 后验证回执。自检用单独的临时目录、临时账户目录和仅回环网络。拒绝会终止自检。
3. 点项目旁的文件夹加号，新项目自动初始化 Git main 分支。用文件面板新建 hello.py，写入下方代码，点保存。终端输入 python3 hello.py，Git 面板可看工作区状态。验证平板已有示例项目 PadLab。
4. 在手动终端运行 python3 -m http.server 5173 --bind 127.0.0.1，随即切到浏览器点 :5173 预览当前项目。只在可信项目使用。此命令和其他终端命令一样最多运行 45 秒。
5. 登录时点设置里的「设备码登录」，在系统浏览器完成授权再返回。也可点「使用 OpenAI API 密钥」在设备上输入自己的密钥。密钥交由 Codex CLI 保管，API 使用可能产生费用。请勿把密钥或设备码发到对话中。退出账户后本地会话和工作区仍然保留。

```python
print("Hello from Codex Pad!", 6 * 7)
```

## 代码导览

| 部分 | 设计与实现 |
| --- | --- |
| lib/main.dart、lib/reply.dart | Flutter 横向侧栏、项目与历史搜索、模型及推理选择、深浅色、右侧分栏、流式文本、代码块与复制。 |
| lib/codex.dart | 与 Codex 0.179.0 的 app-server 通过 stdio 交换 JSON 行。初始化、模型及账户列表、会话创建和恢复、任务追加及停止、工具回执与审批。连接中断后不自动重放命令。 |
| android/app/src/main/kotlin/dev/codexpad/app/MainActivity.kt | 宿主进程、前台服务、消息通道、安装校验和命令输出。启动代码仅在需要挂载和切换身份时使用 Root。 |
| scripts/install-linux.sh、scripts/run-linux.sh | 校验独立 Ubuntu 26.04 的镜像，先解压到临时目录，切换到应用 UID 后运行 Codex、Git、Node、npm、Python 和 rg。 |
| lib/workbench.dart | 手动 Bash 命令、历史、文件列表、UTF-8 文本编辑、冲突检测和原子替换、Git 状态及两类差异。 |
| lib/browser.dart、Browser.kt | Android WebView 多标签、地址栏、前进后退、页面摘录、可撤销的网页操作权限。点击网页或离开面板会撤销授权。 |
| DeviceTools.kt | 使用应用选择和无障碍服务实现单个应用的观察与操作，有停止入口，授权上限 10 分钟。默认关闭。 |
| lib/diagnostics.dart、scripts/loopback_test.py | 无外部网络的协议测试，应用模式实际调用固定 Python 算式，命令行模式使用模拟工具回执。 |

## 参考项目的取舍

- [dsh-Go](https://github.com/ccch1mneyyy/dsh-Go/tree/8529e7e50be3531d96fa4514d3ec6f2867156651) 的随包运行时和移动端宿主管理用于设计安装、健康检查及生命周期。其固定依赖 [dsh-TUI 的 Codex 适配器](https://github.com/ccch1mneyyy/dsh-TUI/tree/fefdbe9c4cb0f621e82a9ca26359c7c3082472c5/src/backends/codex) 用于对照初始化、断线、会话恢复和逐次审批。这里用 Dart 实现单后端协议客户端。
- [Eta](https://github.com/Mangi-11/Eta/tree/87a9f5c12b261abec1a9dddff6fe85f845bf3640) 的 Linux 环境分离和工具授权边界用于设计宿主工具、网页与单应用控制。两项目重叠的对话与工具调度统一交给 Codex CLI。
- 开发、测试、构建均在平板的 Operit Ubuntu chroot 内执行，仓库位于 /workspace/codex-pad。安装后独立运行目录为 /data/local/dev.codexpad.app/v1。APK 包含经过校验的 Linux 运行时，日常使用无需 Windows、ADB 或启动 Operit。详见 [构建说明](docs/BUILD.md)。

## 运行边界

- 在这台平板上非特权用户命名空间不可用，Codex 会报告 bubblewrap 警告。使用只读的内置工具策略，拒绝内置工具提权，项目命令通过 codexpad_shell 逐条审批。每次执行均新建挂载、PID 和网络命名空间，覆盖个人目录与临时目录，不连接外网。可修改整个 /workspace，请仔细检查命令。手动终端可联网，可读写个人目录。chroot 与 Android 共享内核，不保证隔离恶意代码。避免运行不可信程序。
- 仅支持 Android 主用户 0 和当前 KernelSU BusyBox 路径。卸载 APK 不会自动移除独立目录。升级应使用同一签名覆盖安装，先备份项目与本地资料。重装如遇 UID 变化将拒绝启动。尚无自动迁移及一键清理功能。
- 每个 Bash 命令启动新进程，单条限时 45 秒，输出最多约 512 KiB。编辑器支持 28 KiB 以内的 UTF-8 文本，至 180 KiB 只读。没有完整交互式 PTY、持久后台开发服务器或完整桌面插件体系。应用退出后应重新检查正在执行的任务。
- 模型、账户与网站内容受网络和服务可用性影响。验证期间登录站点的根路径 HEAD 请求返回 403，ChatGPT 和 API 连接超时。未登录真实账号，未验证在线推理、真实模型驱动的跨应用操作及付费调用。没有启用系统无障碍或访问其他应用的数据。
- 本机开发预览版。第三方许可及对外分发前的检查事项见构建说明。

## 本次验证

在平板上通过 dart analyze lib test，22 项 Flutter 测试通过。三种窗口尺寸覆盖设置、侧栏、消息输入和布局。协议测试包括审批与拒绝、防重放、会话恢复、设备码与模拟 API 登录及退出。独立环境验证通过镜像校验与空目录安装、非 Root 运行、项目创建、编辑保存、Python 执行、Git 状态、WebView 回环网页及 JavaScript 交互。应用内离线自检分别验证批准和拒绝。命令行协议自检使用真实 CLI 及本地模拟响应，也检查了恢复会话后的中文文本。

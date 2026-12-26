# Codex Pad 0.2.2 · 开发交接版

面向已开启 KernelSU 的 ARM64 一加平板的本地开发预览版。软件包名为 dev.codexpad.app。这是独立开发的客户端，与 OpenAI 的官方 Android 应用分开。应用、命令、项目、浏览器和 Codex CLI 都在平板上运行。在线模型推理需要可用网络和自己的账户。

## 快速验证

1. 在 KernelSU 中给 Codex Pad 授予超级用户权限。若应用在授权前已经运行，彻底退出后重开。点击「连接环境」，左下角出现绿色「Ubuntu · 本地」表示服务已连接。首次安装从 APK 解包，预留至少 2 GB 空闲空间。
2. 点设置里的「离线自检」，核对 Python 命令并点「仅批准这一次」。真实 Codex CLI 由本机模拟的 Responses 服务驱动，Flutter 处理命令申请，Python 实际计算 6 × 7，收到 42 后验证回执。自检用单独的临时目录、临时账户目录和仅回环网络。拒绝会终止自检。
3. 点项目旁的文件夹加号，新项目自动初始化 Git main 分支。用文件面板新建 hello.py，写入下方代码，点保存。终端输入 python3 hello.py，Git 面板可看工作区状态。验证平板已有示例项目 PadLab。
4. 打开一个具体项目并新建对话，试试「做一个离线互动网页，写到 public/index.html，运行后在内置浏览器打开」。核对每条命令再选「允许一次」。模型调用 codexpad_preview 后，应用启动本地预览并打开分栏，文件面板和浏览器也有手动预览入口。旧对话可能没有新工具，请在相同项目中新建对话。需要自行管理服务器时仍可从手动终端操作。
5. 自定义服务在设置的「模型服务」中选择 Chat Completions 或 Responses，核对 HTTPS 基础地址，在平板输入密钥和模型 ID。读取列表成功仅表示可以访问模型列表。模型服务将收到发送的提示词、引用内容及工具回执。
6. 官方登录时点设置里的「设备码登录」，在系统浏览器完成授权再返回。也可点「使用 OpenAI API 密钥」在设备上输入自己的密钥。密钥交由 Codex CLI 保管，API 使用可能产生费用。请勿把密钥或设备码发到对话中。退出账户后本地会话和工作区仍然保留。

```python
print("Hello from Codex Pad!", 6 * 7)
```

## 0.2.2 的工具调用与预览

- Codex CLI 0.179 对部分模型名会选择带命名空间的工具协议。自定义 Chat 模式在本地启动、恢复会话和发起任务时使用 codexpad-chat 别名，让适配器收到普通函数定义。请求上游时仍使用用户配置的模型 ID。官方和自定义 Responses 路径不使用这个别名。
- 预览工具仅有 open、status、check、stop 四种操作。scripts/preview.py 只监听本机回环地址，通过随机端口与随机路径提供当前项目 public/ 里的首页和受支持的资源。单文件最大 8 MiB，拒绝隐藏文件及链接。切勿将秘密放进 public/。预览不支持远端资源或后端 API。
- 预览验收：页面可选定义 `window.__codexPadPreviewTest`，返回 `{passed, cases: [{name, ok, detail}]}`，也可以返回 Promise。Agent 对当前预览调用 `codexpad_preview` 的 `check` 动作时，应用只在当前项目预览标签页执行该脚本，分别报告页面加载、脚本错误和交互用例结果。页面未定义该函数时只确认加载完成；执行 `check` 不授予浏览网页、点击或 Android 操作权限。验收夹具位于 `test/fixtures/previewAcceptance` 和 `test/fixtures/previewError`，将对应 `public` 目录放入临时项目后即可复现四类结果。
- PreviewHost.kt 管理进程，Browser.kt 限制请求并采集预览页的脚本错误，lib/browser.dart 等待内置浏览器页面加载。打开预览不授予模型读取、点击网页或操作 Android 的权限。加载回执不检验网页业务逻辑。用浏览器中的停止按钮结束预览。服务随宿主退出而结束。
- codexpad_shell 每次审批等待 3 分钟，逾时不执行。仅批准已核对的命令。工具是否调用还取决于上游服务对函数调用的支持及模型选择。

## 代码导览

| 部分 | 设计与实现 |
| --- | --- |
| lib/main.dart、lib/reply.dart | Flutter 横向侧栏、项目与历史搜索、模型及推理选择、深浅色、右侧分栏、流式文本、代码块与复制。 |
| lib/codex.dart | 与 Codex 0.179.0 的 app-server 通过 stdio 交换 JSON 行。初始化、模型及账户列表、会话创建和恢复、任务追加及停止、工具回执与审批。连接中断后不自动重放命令。 |
| android/app/src/main/kotlin/dev/codexpad/app/MainActivity.kt | 宿主进程、前台服务、消息通道、安装校验和命令输出。启动代码仅在需要挂载和切换身份时使用 Root。 |
| scripts/install-linux.sh、scripts/run-linux.sh | 校验独立 Ubuntu 26.04 的镜像，先解压到临时目录，切换到应用 UID 后运行 Codex、Git、Node、npm、Python 和 rg。 |
| lib/workbench.dart、lib/editor.dart | 多标签代码编辑、查找替换、行号、保存校验、运行脚本。 |
| lib/workspace_service.dart、lib/git.dart、scripts/workspace.py | 项目搜索、冲突检测、原子替换、Git 差异、暂存和本地提交。Git 操作在无网络、临时主目录下执行，本地提交禁用钩子和签名。 |
| lib/profile.dart、ProviderVault.kt、scripts/provider.py | 自定义 Chat 与 Responses 适配器。自定义服务密钥由 Android Keystore 管理的密钥加密保存。 |
| lib/terminal.dart、TerminalHost.kt、scripts/terminal.py | 最多 8 个活动的交互式 PTY，独立标签、调整尺寸和前台任务中断。 |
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
- Agent 命令逐次启动，单条限时 45 秒。手动 PTY 在应用断开或进程结束后可能终止。编辑器支持 2 MiB 以内的 UTF-8 文本。未保存的标签仅在当前应用会话内保留，切换面板后仍可回到草稿。更新应用前先保存。
- 已用第三方 Chat 模型在原机验证网页创建、命令审批和自动预览。官方账号登录、真实 Responses 推理与模型驱动的跨应用操作未做本轮在线验收。
- 本机开发预览版。第三方许可及对外分发前的检查事项见构建说明。

## 回归检查

在原平板开发环境的项目根目录执行，前提是已有完整的 SDK、Pub 缓存和 buildcache/base。模型协议测试使用本机模拟上游和真实 CLI，需在独立的仅回环网络命名空间中运行。

```bash
set -e
source scripts/build-env.sh
"$D" analyze lib test
flutter --no-version-check test --no-pub -r expanded
python3 -B scripts/test_workspace.py -v
unshare -n -- bash -c 'ip link set lo up && python3 -B scripts/test_provider.py -v && python3 -B scripts/test_preview.py -v'
```

若开发系统无 ip 命令，请用交接包 tools 下的 Enter-Pad.ps1 加 -LoopbackOnly 进入隔离环境，直接运行最后一条中的 Python 命令。详情见交接包的验证记录。真实 Chat 的验收方法及边界见交接包的 docs/STATUS.md。

third_party/re_editor 基于 0.10.0，保留其许可证。对延时光标闪烁加入可取消的计时器，避免组件销毁后触发回调。

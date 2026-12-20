# 在一加平板上构建 Codex Pad

文档对应 `dev.codexpad.app` 的 ARM64 本地构建流程。工程在 Operit 的 Ubuntu 中编译。最终 APK 自带另一套 Ubuntu 用户空间，部署位置为 Android 的 `/data/local/dev.codexpad.app/v1`。请始终分开构建目录、部署目录和签名密钥。不要用已经登录过的运行环境生成基础镜像。

## 1. 确认构建机

下文的命令在平板开发用 Ubuntu 的 Bash 里执行。需要真实 Root chroot、可用的 `/proc`、`/dev` 和私有挂载命名空间。构建依赖 `mount`、`chroot`、`unshare` 系统调用，只有 PRoot 模拟权限时会失败。源码路径固定为 `/workspace/codex-pad`，其中 `scripts/flutter-build.sh` 的 QEMU 启动器使用了绝对路径。所有脚本从项目根目录用 Bash 调用。

本机核对过的主要工具如下。源码压缩包不包含 SDK、Gradle 缓存、运行时镜像和签名密钥。

| 项目 | 本次构建环境与要求 |
| --- | --- |
| 构建系统 | Ubuntu 26.04.1 LTS，aarch64。需要 Bash、coreutils、util-linux、tar、gzip、Python 3、Git、curl、OpenSSL、CA 证书、gpgv、ubuntu-keyring 和 file。 |
| Flutter | `/opt/flutter/flutter`，3.47.1 stable，框架 `6655482ec0`，引擎 `5d53178869`，Dart 3.13.1。使用 SDK 内的 flutter、flutter_test 及 `pubspec.lock`。 |
| JVM 和 Gradle | OpenJDK 21.0.12.1，Java 源码与目标级别 17。使用 `/opt/gradle/gradle-9.8.1/bin/gradle`、AGP 9.4.1 和内置 Kotlin 支持。 |
| Android | SDK 根目录 `/opt/android-sdk`，Platform 36，Build Tools 36.0.0。平板也装有 Build Tools 37.0.0，AGP 可单独选择默认构建工具。应用 minSdk 29、targetSdk 36，仅打包 `arm64-v8a`。 |
| 原生工具 | `/usr/local/bin/aapt2` 指向本机可运行的 ARM64 版本。签名脚本直接调用 `/opt/android-sdk/build-tools/36.0.0/zipalign` 和该目录下的 `lib/apksigner.jar`。另需 `llvm-strip`，本机为 LLVM 21。 |
| 跨架构工具 | `qemu-user` 10.2.1、`libc6-amd64-cross`、`libstdc++6-amd64-cross` 等提供 `/usr/bin/qemu-x86_64` 与 `/usr/x86_64-linux-gnu`。用于运行 Flutter 附带的 x86_64 Linux 版 gen_snapshot。 |
| 复制进运行时的文件 | `/usr/local/bin/node` v26.12.0、`/usr/local/lib/node_modules/npm` 11.20.0、`/usr/lib/aarch64-linux-gnu/libatomic.so.1`。换机重建前核实各自来源、版本和架构。 |

本机 SDK 已预配 ARM64 工具，直接解压桌面 Linux 版 SDK 后要检查二进制架构。Gradle 用 `android/gradle.properties` 里的 `android.aapt2FromMavenOverride` 定位 aapt2。AndroidX 依赖与 Kotlin stdlib 2.2.10 约束见 `android/app/build.gradle`，构建插件的 Kotlin reflect 2.4.10 约束见 `android/settings.gradle`。请区分这两个版本，避免 Kotlin 元数据不兼容。

```bash
cd /workspace/codex-pad
export HOME=/root LANG=C.UTF-8 CI=true FLUTTER_SUPPRESS_ANALYTICS=true
export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-arm64
export ANDROID_HOME=/opt/android-sdk
source scripts/build-env.sh
printf 'sdk.dir=%s\nflutter.sdk=%s\n' "$ANDROID_HOME" "$F" > android/local.properties
"$D" --version
"$G" --version
aapt2 version
file -L /usr/local/bin/aapt2 "$ANDROID_HOME/build-tools/36.0.0/zipalign"
test -f "$ANDROID_HOME/platforms/android-36/android.jar"
test -f "$ANDROID_HOME/build-tools/36.0.0/lib/apksigner.jar"
test -x "$E/android-arm64-release/linux-x64/gen_snapshot"
test -f "$E/android-arm64-release/flutter.jar"
unshare -m --propagation private -- true
```

如果缺 Android 引擎缓存，先用匹配版本的 Flutter 执行 `flutter --no-version-check precache --android` 并复查路径。Flutter 的 Linux ARM64 主机 SDK、对应的 Android 引擎制品和 x86_64 gen_snapshot 都需要事先备齐。工程没有自动下载或修补宿主 SDK 的步骤。

## 2. 准备独立运行时

首次构建建议使用干净的 `buildcache`。切换镜像版本时请换到新的构建目录或先妥善保留旧缓存。已存在 `buildcache/base/usr` 时，`bootstrap.sh` 会跳过基础归档的验证与解压。先从 [Ubuntu Base 26.04 发布目录](https://cdimage.ubuntu.com/ubuntu-base/releases/26.04/release/) 取得指定归档及同一批次的签名与校验表。旧点版本如已迁移，请从可信归档找齐三份文件，不要关闭验证。

```bash
(
  set -eu
  mkdir -p /workspace/references
  cd /workspace/references
  file=ubuntu-base-26.04.1-base-arm64.tar.gz
  url=https://cdimage.ubuntu.com/ubuntu-base/releases/26.04/release
  for item in "$file" SHA256SUMS SHA256SUMS.gpg; do
    if [ ! -s "$item" ]; then curl -fSL "$url/$item" -o "$item"; fi
  done
  gpgv --keyring /usr/share/keyrings/ubuntu-archive-keyring.gpg SHA256SUMS.gpg SHA256SUMS
  grep -F "$file" SHA256SUMS | sha256sum -c -
  echo "5a1906794ced63a71a8119c3f211ef5f0bbe0a243001b4bbd41fdf80c5b219fd  $file" | sha256sum -c -
)
```

确认上一段成功后再继续。构建脚本在根文件系统内挂载 proc 并绑定开发环境的 dev。用单独的私有挂载命名空间执行，等该进程退出后才可打包，防止把活动的设备文件或进程目录收入镜像。

```bash
(
  set -eu
  bash scripts/fetch.sh
  unshare -m --propagation private -- bash scripts/bootstrap.sh
  for d in buildcache/base/proc buildcache/base/dev; do
    if mountpoint -q "$d"; then echo "仍有挂载，停止打包 $d"; exit 1; fi
  done
  bash scripts/pack-runtime.sh
  (cd buildcache/assets && echo "$(cat base.sha)  base.tgz" | sha256sum -c -)
)
```

* `fetch.sh` 从 npm 获取 [@openai/codex 0.179.0-linux-arm64](https://registry.npmjs.org/@openai%2fcodex/0.179.0-linux-arm64)，按注册表返回的 SHA-512 integrity 校验。核对本次记录值为 `sha512-lC8ru79BqsM45MgS5GD7oRYKucRp7KrKrSPkk9WMecOZPJ2M9HQc/RAHn7kujvevS5UDQG1d+eBAExAvL9jTzg==`。脚本没有单独固定该摘要或验证 npm 证明。
* `bootstrap.sh` 使用清华 Ubuntu Ports 镜像和 Ubuntu 归档密钥，安装 ca-certificates、Git、curl、Python 3、venv、OpenSSH 客户端、less 和 procps。本次 dpkg 记录中 Python 为 3.14.3、Git 为 2.53.0。软件源会滚动更新，版本未全部锁定。
* `pack-runtime.sh` 合入 Codex、rg 16.0.0、bwrap、Node.js 和 npm，生成 `buildcache/assets/base.tgz` 和 `base.sha`。镜像将 DNS 写为 223.5.5.5 和 1.1.1.1。按部署网络检查配置，并检查归档中没有用户凭据、设备配置、私有 CA 或项目数据。开发机的 Node、npm、libatomic 由本地文件复制，脚本没有替代供应链验证。

## 3. 编译、重组和签名

`engine.sh` 和 `assemble.sh` 分别使用离线 Pub 和离线 Gradle。首次构建需要提前联网填充缓存。以下命令沿用第 1 节同一 Bash 会话。已有完整缓存时可跳过两条联网预热命令。

```bash
(
  set -eu
  flutter --no-version-check pub get
  bash scripts/engine.sh
  "$D" analyze lib
  (cd android && "$G" --no-daemon :app:assembleRelease -x lintVitalRelease)
  unshare -m --propagation private -- bash scripts/assemble.sh
  sha256sum -c out/apk.sha256
)
```

本机已有 Pub、Gradle 缓存，且全局 Gradle 初始化文件配置了镜像备用源。新环境需要能访问 Pub、Google Maven、Maven Central 和 Gradle Plugin Portal 等依赖源。上面联网预热 Gradle 只为解析依赖。若其产物缺少 Flutter 文件，不要尝试安装，继续用完整构建脚本。只改 Dart 或 Kotlin 后，已有缓存和镜像可直接执行最后两行。

1. `engine.sh` 提取引擎的 JVM 类与 ARM64 共享库。项目手动集成 Flutter embedding。
2. `flutter-build.sh` 用临时 bind mount 注入 QEMU 包装器，执行 Flutter release AOT 编译，生成 `buildcache/assembled/app.so` 和 Flutter assets。私有命名空间退出后，原始引擎路径可再次使用。
3. `assemble.sh` 合入启动脚本、Flutter 资源、共享库与离线 Ubuntu，运行 Gradle。构建跳过了 `lintVitalRelease`，发布前需另做 lint、真机回归和权限检查。
4. `sign.sh` 将 AGP 链接的二进制资源包和中间 APK 去重重组，再进行 16 KiB 对齐、签名、签名检查、包名检查和 SHA-256 输出。这里曾出现 Gradle 成功但中间 APK 缺失清单与资源的问题。**仅使用 `out/Codex-Pad-0.2.0-arm64.apk`**，不能分发 `android/app/build/outputs` 下采用 debug 配置的中间包。更换 AGP 时需核实 `linked_resources_binary_format` 路径和资源完整性。

```bash
apk=out/Codex-Pad-0.2.0-arm64.apk
bt="$ANDROID_HOME/build-tools/36.0.0"
java -jar "$bt/lib/apksigner.jar" verify --verbose --print-certs "$apk"
"$bt/zipalign" -c -P 16 4 "$apk"
aapt2 dump badging "$apk" | head -4
python3 - "$apk" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as apk:
    for item in ['AndroidManifest.xml', 'resources.arsc', 'classes.dex',
                 'assets/base.tgz', 'assets/base.sha', 'assets/install-linux.sh',
                 'assets/run-linux.sh', 'assets/terminal.py', 'assets/provider.py', 'assets/workspace.py', 'assets/flutter_assets/AssetManifest.bin',
                 'lib/arm64-v8a/libapp.so', 'lib/arm64-v8a/libflutter.so']:
        assert apk.getinfo(item).file_size > 0, item
PY
```

本机首次签名会在构建环境 `/root/.codexpad-sign/` 下创建 `pad.jks` 和 `pass`。前者为 PKCS12 容器，后者保存密码。仅可信构建者可以访问，分开做加密离线备份，禁止提交或随 APK、日志、源码分发。更新已装应用必须继续用同一签名身份。重新生成的密钥无法覆盖原签名安装。密钥、APT 更新、时间戳与本机缓存都会影响成品哈希。本说明用于复现流程，未验证跨设备逐字节一致性。

## 4. 部署检查和许可范围

安装后需要用户本人为该应用授予 KernelSU Root。当前脚本使用 `/data/adb/ksu/bin/busybox`，按 Android 主用户 0 的包目录取得应用 UID。首次安装会先核对镜像哈希，再解压到暂存目录并移动到 `v1`。已有同名环境时拒绝覆盖，更新 APK 不会自动升级存量 rootfs。卸载、重装或迁移之前请备份 `v1/workspace` 与 `v1/home/pad`，后者可能含登录信息，不应放入公开源码包。Root 用于部署与挂载，`run-linux.sh` 使用 setpriv 切换到应用 UID 后运行 Codex。chroot 共享 Android 内核，单独检查用户授权、命令沙箱和网络连通性。

### 参考与交付前检查

- 架构参考 [dsh-Go 8529e7e](https://github.com/ccch1mneyyy/dsh-Go/tree/8529e7e50be3531d96fa4514d3ec6f2867156651) 的运行时随包交付与宿主会话管理，以及 [Eta 87a9f5c](https://github.com/Mangi-11/Eta/tree/87a9f5c12b261abec1a9dddff6fe85f845bf3640) 的 Linux 环境分离和工具权限设计。两仓顶层许可证分别为 AGPL v3 和 GPL v3。另核对了 dsh-TUI `fefdbe9c` 的 MIT 许可。构建步骤不需要拉取这三套工程。
- [OpenAI Codex](https://github.com/openai/codex) 的 npm 元数据标注 Apache-2.0。发行归档还包含 rg、bwrap 等组件，分别保留其上游声明。Ubuntu 软件包许可见根文件系统的 `/usr/share/doc/*/copyright`，npm 自身为 Artistic-2.0，内置依赖各有条款。Flutter 生成的 `NOTICES.Z` 仅覆盖其收集的部分。
- 这是本机开发构建。脚本尚未自动汇总完整第三方许可与源代码提供材料，也未自动完成 SDK 配置、密钥托管、已部署 Linux 升级和跨机冷启动构建。对外分发前要逐项核对 Ubuntu 包、Node.js、npm、Codex、原生工具及 Android 依赖的来源、对应源码与声明，单独处理任何实际复用的上游代码。


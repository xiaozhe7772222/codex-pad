#!/system/bin/sh
# Called only in a private mount namespace. Arguments are fixed verbs and base64 data.
set -eu
B=/data/adb/ksu/bin/busybox
R=/data/local/dev.codexpad.app/v1
[ -f "$R/.pad-ready" ] || { echo "需要先安装独立环境" >&2; exit 72; }
$B mount -t proc -o nosuid,nodev,noexec,hidepid=2 proc "$R/proc"
for name in null zero urandom random tty; do $B mount -o bind /dev/$name "$R/dev/$name"; done
$B mount -t devpts -o newinstance,ptmxmode=0666,mode=620,gid=5 devpts "$R/dev/pts"
$B mount -o bind "$R/dev/pts/ptmx" "$R/dev/ptmx"
U=$($B stat -c %u /data/user/0/dev.codexpad.app)
[ "$U" -ge 10000 ] && [ "$U" = "$($B stat -c %u "$R/workspace")" ] || { echo "工作区身份不一致，请检查安装" >&2; exit 67; }
if [ "$1" = preview ] || [ "$1" = workspace ] || [ "$1" = agent ] || [ "$1" = check ] || [ "$1" = calc ]; then
  [ "$$" = 1 ] || exit 68
  if [ "$1" = check ] || [ "$1" = calc ]; then
    $B mount -t tmpfs -o mode=0700,uid="$U",gid="$U",size=32m,nosuid,nodev tmpfs "$R/workspace"
  fi
  if [ "$1" = check ]; then $B ifconfig lo up; fi
  $B mount -t tmpfs -o mode=0700,uid="$U",gid="$U",size=64m,nosuid,nodev tmpfs "$R/home/pad"
  $B mount -t tmpfs -o mode=1777,size=128m,nosuid,nodev tmpfs "$R/tmp"
  $B mount -t tmpfs -o mode=1777,size=32m,nosuid,nodev tmpfs "$R/var/tmp"
fi
cd "$R"
exec $B chroot "$R" /usr/bin/setpriv --reuid="$U" --regid="$U" --groups=3003 --no-new-privs --inh-caps=-all --ambient-caps=-all --bounding-set=-all /usr/bin/env -i HOME=/home/pad USER=pad LOGNAME=pad SHELL=/bin/bash LANG=C.UTF-8 TERM=xterm-256color PATH=/usr/local/bin:/usr/bin:/bin CODEX_HOME=/home/pad/.codex SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt /bin/bash -c '
set -eu
umask 077
mkdir -p "$CODEX_HOME"
cd /workspace
case "$1" in
 preview) cwd=$(printf %s "$3" | base64 -d); cd -- "$cwd"; case "$(pwd -P)" in /workspace|/workspace/*) ;; *) exit 66;; esac; [ "$(pwd -P)" = "$cwd" ] || exit 66; exec python3 -I -u -c "$(printf %s "$2" | base64 -d)" ;;
 pty) exec python3 -I -u -c "$(printf %s "$2" | base64 -d)" "$3" "$4" "$5" ;;
 workspace) cwd=$(printf %s "$3" | base64 -d); cd -- "$cwd"; case "$(pwd -P)" in /workspace|/workspace/*) ;; *) exit 66;; esac; exec timeout -k 1 40 python3 -I -c "$(printf %s "$2" | base64 -d)" ;;
 check) exec timeout -k 2 210 python3 -I -c "$(printf %s "$2" | base64 -d)" --ui /opt/openai/bin/codex ;;
 calc) exec python3 -I -c "print(6 * 7)" ;;
 provider|probe) exec python3 -I -u -c "$(printf %s "$2" | base64 -d)" "$1" ;;
 server) exec /opt/openai/bin/codex app-server --listen stdio:// ;;
 run|agent) cwd=$(printf %s "$2" | base64 -d); cd -- "$cwd"; case "$(pwd -P)" in /workspace|/workspace/*) ;; *) exit 66;; esac; exec timeout -k 2 45 /bin/bash --noprofile --norc -c "$(printf %s "$3" | base64 -d)" ;;
 test) whoami; node -v; python3 -V; git --version; codex --version; rg --version | head -1 ;;
 *) exit 64 ;;
esac' pad "$@"


#!/system/bin/sh
set -eu
umask 077
B=/data/adb/ksu/bin/busybox
D=/data/local/dev.codexpad.app
[ "$(id -u)" = 0 ]
if [ ! -d "$D" ]; then mkdir -m700 "$D"; fi
[ ! -L "$D" ] && [ "$($B stat -c %u "$D")" = 0 ] || exit 61
[ ! -e "$D/v1" ] && [ ! -L "$D/v1" ] || exit 62
S="$($B mktemp -d "$D/stage.XXXXXX")"
trap 'case "$S" in /data/local/dev.codexpad.app/stage.??????) "$B" rm -rf "$S";; esac' EXIT
cat > "$S/base.tgz"
[ "$($B sha256sum "$S/base.tgz" | $B cut -d" " -f1)" = "$1" ] || exit 63
mkdir "$S/root"
umask 022
"$B" tar -xzpf "$S/base.tgz" -C "$S/root"
test -x "$S/root/usr/bin/bash"
test -x "$S/root/opt/openai/bin/codex"
U=$($B stat -c %u /data/user/0/dev.codexpad.app)
[ "$U" -ge 10000 ]
$B sed -i "s/^pad:x:55001:55001:/pad:x:$U:$U:/" "$S/root/etc/passwd"
$B sed -i "s/^pad:x:55001:/pad:x:$U:/" "$S/root/etc/group"
ln -s /opt/openai/codex-resources/bwrap "$S/root/usr/local/bin/bwrap"
chown "$U:$U" "$S/root/workspace" "$S/root/home/pad"
chmod 700 "$S/root/workspace" "$S/root/home/pad"
chmod 1777 "$S/root/tmp"
$B chown -R 0:0 "$S/root/usr/local/lib/node_modules/npm"
echo "$1" > "$S/root/.pad-ready"
"$B" mv -T "$S/root" "$D/v1"
echo READY


set -euo pipefail
b=$PWD/buildcache/base
vendor=$PWD/buildcache/package/vendor/aarch64-unknown-linux-musl
[ -e "$b/usr/bin/git" ] && [ -e "$b/usr/bin/python3" ] || exit 2
mkdir -p "$b"/{home/pad,workspace,opt/openai,usr/local/lib/node_modules,dev/pts,proc,tmp}
cp -a "$vendor"/{bin,codex-path,codex-package.json} "$b/opt/openai/"
mkdir -p "$b/opt/openai/codex-resources"
cp "$vendor"/codex-resources/bwrap "$b/opt/openai/codex-resources/"
ln -sfn /opt/openai/bin/codex "$b/usr/local/bin/codex"
ln -sfn /opt/openai/codex-path/rg "$b/usr/local/bin/rg"
cp /usr/local/bin/node "$b/usr/local/bin/node"
cp -L /usr/lib/aarch64-linux-gnu/libatomic.so.1 "$b/usr/lib/aarch64-linux-gnu/libatomic.so.1"
cp -a /usr/local/lib/node_modules/npm "$b/usr/local/lib/node_modules/"
chown -R 0:0 "$b/usr/local/lib/node_modules/npm"
ln -sfn ../lib/node_modules/npm/bin/npm-cli.js "$b/usr/local/bin/npm"
ln -sfn ../lib/node_modules/npm/bin/npx-cli.js "$b/usr/local/bin/npx"
grep -q '^pad:' "$b/etc/passwd" || echo 'pad:x:55001:55001:Codex Pad:/home/pad:/bin/bash' >> "$b/etc/passwd"
grep -q '^pad:' "$b/etc/group" || echo 'pad:x:55001:' >> "$b/etc/group"
printf '127.0.0.1 localhost\n::1 localhost\n' > "$b/etc/hosts"
printf 'nameserver 223.5.5.5\nnameserver 1.1.1.1\noptions timeout:2 attempts:2\n' > "$b/etc/resolv.conf"
chown 55001:55001 "$b/home/pad" "$b/workspace"
chmod 700 "$b/home/pad" "$b/workspace"
chmod 1777 "$b/tmp"
touch "$b"/dev/{null,zero,random,urandom,tty,ptmx}
ln -sfn /proc/self/fd "$b/dev/fd"
ln -sfn /proc/self/fd/0 "$b/dev/stdin"
ln -sfn /proc/self/fd/1 "$b/dev/stdout"
ln -sfn /proc/self/fd/2 "$b/dev/stderr"
out=$PWD/buildcache/assets
mkdir -p "$out"
tar --numeric-owner --format=gnu --exclude='./var/lib/apt/lists/*' --exclude='./var/cache/*' --exclude='./var/log/*' --exclude='./root/*' --exclude='./tmp/*' --exclude='./usr/share/man/*' -C "$b" -cf - . | gzip -3 > "$out/base.tgz.tmp"
mv "$out/base.tgz.tmp" "$out/base.tgz"
sha256sum "$out/base.tgz" | cut -d' ' -f1 > "$out/base.sha"
du -sh "$out"

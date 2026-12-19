#!/bin/bash
set -eu
b=$PWD/buildcache/base
if ! [ -d "$b/usr" ]; then
 mkdir -p "$b"
 echo "5a1906794ced63a71a8119c3f211ef5f0bbe0a243001b4bbd41fdf80c5b219fd  /workspace/references/ubuntu-base-26.04.1-base-arm64.tar.gz" | sha256sum -c -
 tar --numeric-owner -xzf /workspace/references/ubuntu-base-26.04.1-base-arm64.tar.gz -C "$b"
fi
mkdir -p "$b"/{proc,dev,sys,etc/ssl/certs}
cp /etc/ssl/certs/ca-certificates.crt "$b/etc/ssl/certs/"
cp /etc/resolv.conf "$b/etc/resolv.conf"
chmod 644 "$b/etc/resolv.conf"
mount -t proc proc "$b/proc"
mount -o bind /dev "$b/dev"
cat > "$b/etc/apt/sources.list.d/ubuntu.sources" <<'SRC'
Types: deb
URIs: https://mirrors.tuna.tsinghua.edu.cn/ubuntu-ports/
Suites: resolute resolute-updates resolute-security
Components: main universe
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
SRC
printf '#!/bin/sh\nexit 101\n' > "$b/usr/sbin/policy-rc.d"
chmod +x "$b/usr/sbin/policy-rc.d"
run() { chroot "$b" /usr/bin/env -i PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin DEBIAN_FRONTEND=noninteractive HOME=/root LC_ALL=C.UTF-8 "$@"; }
opts=(-o Acquire::https::CaInfo=/etc/ssl/certs/ca-certificates.crt -o Acquire::Languages=none -o Acquire::Retries=1 -o Acquire::https::Timeout=15 -o Acquire::ForceIPv4=true -o 'APT::Sandbox::User=root' -o 'Dpkg::Use-Pty=0')
run apt-get "${opts[@]}" update
run apt-get "${opts[@]}" install -y --no-install-recommends ca-certificates git curl python3 python3-venv openssh-client less procps
run apt-get clean
run git --version
run python3 -V

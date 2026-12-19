set -eu
source scripts/build-env.sh
bin="$E/android-arm64-release/linux-x64/gen_snapshot"
cp "$bin" buildcache/original-x64
cat > buildcache/gen_snapshot <<'QEMU'
#!/bin/sh
exec /usr/bin/qemu-x86_64 -L /usr/x86_64-linux-gnu /workspace/codex-pad/buildcache/original-x64 "$@"
QEMU
chmod +x buildcache/gen_snapshot
mkdir -p buildcache/engine/linux-arm64
cp buildcache/gen_snapshot buildcache/engine/linux-arm64/
cp "$E/android-arm64-release/flutter.jar" buildcache/engine/
mount --bind "$PWD/buildcache/engine" "$E/android-arm64-release"
flutter --no-version-check assemble --output=buildcache/assembled -dTargetPlatform=android-arm64 -dTargetFile=lib/main.dart -dBuildMode=release -dAndroidArchs=android-arm64 -dTreeShakeIcons=false release_android_application
ls -lR buildcache/assembled | head -45


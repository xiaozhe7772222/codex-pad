set -eu
source scripts/build-env.sh
cp scripts/*linux.sh scripts/loopback_test.py scripts/provider.py scripts/terminal.py scripts/preview.py scripts/workspace.py buildcache/assets/
bash scripts/flutter-build.sh
cp -r buildcache/assembled/flutter_assets buildcache/assets/
cp buildcache/assembled/app.so buildcache/jni/arm64-v8a/libapp.so
llvm-strip --strip-debug buildcache/jni/arm64-v8a/libapp.so
llvm-strip --strip-debug buildcache/jni/arm64-v8a/libflutter.so
cd android
$G --offline --no-daemon :app:assembleRelease -x lintVitalRelease
cd ..
bash scripts/sign.sh

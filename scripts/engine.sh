set -eu
source scripts/build-env.sh
python3 - <<'PY'
import zipfile,os
with zipfile.ZipFile(os.environ['E']+'/android-arm64-release/flutter.jar') as f, zipfile.ZipFile('buildcache/embed.jar','w',compression=zipfile.ZIP_DEFLATED) as w:
 for n in f.namelist():
  if n.endswith('libflutter.so'):open('buildcache/jni/arm64-v8a/libflutter.so','wb').write(f.read(n))
  elif n.endswith('.class'): w.writestr(n,f.read(n))
PY
flutter --no-version-check pub get --offline


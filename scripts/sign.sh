set -eu
source scripts/build-env.sh
umask 077
keydir=/root/.codexpad-sign
mkdir -p "$keydir"
if [ ! -e "$keydir/pad.jks" ]; then
  openssl rand -hex 32 > "$keydir/pass"
  keytool -genkeypair -storetype PKCS12 -keystore "$keydir/pad.jks" -storepass:file "$keydir/pass" -alias pad -keyalg RSA -keysize 3072 -validity 9125 -dname "CN=Codex Pad Local"
fi
python3 - <<'PY'
from pathlib import Path
import zipfile,shutil
base=Path('android/app/build')
res=next((base/'intermediates/linked_resources_binary_format/release').rglob('*.ap_'))
with zipfile.ZipFile('buildcache/app-pack.zip','w') as z:
 for a in [res,base/'outputs/apk/release/app-release.apk']:
  with zipfile.ZipFile(a) as f:
   for i in f.infolist():
    if i.filename in z.NameToInfo or i.filename.endswith(('.RSA','.SF','.DSA','.EC','MANIFEST.MF')):continue
    if i.filename.endswith(('.arsc','.so','.tgz')):i.compress_type=0
    with f.open(i.filename) as src, z.open(i.filename,'w') as dst: shutil.copyfileobj(src,dst,1024*1024)
 assert {'AndroidManifest.xml','classes.dex','resources.arsc','lib/arm64-v8a/libapp.so','assets/base.tgz'} <= set(z.namelist())
PY
tool=/opt/android-sdk/build-tools/36.0.0
"$tool/zipalign" -f -P 16 4 buildcache/app-pack.zip buildcache/pad-aligned.apk
dest=out/Codex-Pad-0.2.1-arm64.apk
java -jar "$tool/lib/apksigner.jar" sign --ks "$keydir/pad.jks" --ks-pass file:"$keydir/pass" --ks-key-alias pad --v4-signing-enabled false --out "$dest" buildcache/pad-aligned.apk
java -jar "$tool/lib/apksigner.jar" verify --verbose "$dest"
"$tool/zipalign" -c -P 16 4 "$dest"
aapt2 dump badging "$dest" | head -4
sha256sum "$dest" > out/apk.sha256

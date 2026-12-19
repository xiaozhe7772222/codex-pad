set -eu
cd buildcache
curl --retry 3 --connect-timeout 12 -fsSL 'https://registry.npmjs.org/@openai%2fcodex/0.179.0-linux-arm64' -o meta.json
url=$(python3 -c 'import json; print(json.load(open("meta.json"))["dist"]["tarball"])')
echo "$url"
curl --retry 3 --connect-timeout 12 -fsSL "$url" -o codex-arm64.tgz
python3 - <<'PY'
import json,base64,hashlib
v=json.load(open('meta.json'))['dist']['integrity']
assert v=='sha512-'+base64.b64encode(hashlib.sha512(open('codex-arm64.tgz','rb').read()).digest()).decode()
PY
tar tzf codex-arm64.tgz | head -35
tar xzf codex-arm64.tgz --no-same-owner
find package -name codex -type f -exec file {} \; -exec {} --version \;

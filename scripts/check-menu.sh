#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
work=$(mktemp -d "$PWD/.local/menu-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
export MOBILE_HOME="$work" MOBILE_HOST_NAME=Studio MOBILE_RELAY=''
go build -o "$work/host" ./host
scripts/sign.sh host "$work/host"
"$work/host" pair https://192.168.1.12:8765
mkdir -p "$work/current/linux-"{amd64,arm64}
for arch in amd64 arm64; do echo "$arch" >"$work/current/linux-$arch/relay"; done
touch "$work/current/"{SHA256SUMS,SHA256SUMS.sig,release.pub}
scripts/menu.sh "$work/Test.app" check
"$work/Test.app/Contents/MacOS/CodexMobileMenu" "$work"
tar -xzf "$work/server.tar.gz" -C "$work"
python3 - "$work" <<'PY'
import pathlib, sys, json, hmac, hashlib
d=pathlib.Path(sys.argv[1])
root=d/'codex-relay'
assert {p.name for p in root.iterdir()} == {'Caddyfile','Dockerfile','README.md','routes.json','compose.yaml','relay-arm64','relay-amd64','SHA256SUMS','SHA256SUMS.sig','release.pub','verify.sh'}
pair=json.loads((d/'pair.json').read_text())
for name in ('pair.json','pair.png'):
    assert (d/name).stat().st_mode & 0o077 == 0
for f in root.iterdir():
    assert not any(pair[k].encode() in f.read_bytes() for k in ('pin','token','url'))
def verifier(role):
    data=('codex-mobile-relay/v1 '+role+'wss://relay.example.com/v1/tunnel').encode()
    proof=hmac.new(pair['token'].encode(),data,'sha256').hexdigest()
    return hashlib.sha256(proof.encode()).hexdigest()
assert json.loads((root/'routes.json').read_text())=={verifier(''):'reverse:'+verifier('host ')}
PY
cp "$work"/menu-{server,pair}.png .local/
if command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then
  docker compose -f "$work/codex-relay/compose.yaml" config -q
fi
if command -v caddy >/dev/null; then
  caddy adapt --config "$work/codex-relay/Caddyfile" >/dev/null
fi

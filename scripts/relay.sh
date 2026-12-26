#!/usr/bin/env bash
# Only called by ./deploy.sh relay after verifying the complete release.
set -euo pipefail
cd "$(dirname "$0")/.."
remote="${DEPLOY_HOST:?请明确指定中继服务器的 SSH 目标}"
root="${DEPLOY_ROOT:-/opt/codex-mobile}"
listen="${RELAY_IP:-${remote#*@}}"
port="${DEPLOY_PORT:-8766}"
target="${RELAY_TARGET:?set RELAY_TARGET to the host VPN address and port}"
[[ "$remote" =~ ^[a-zA-Z0-9_]+@[a-zA-Z0-9.-]+$ && "$root" =~ ^/opt/[A-Za-z0-9_-]+$ ]] || exit 2
python3 - "$listen:$port" "$target" <<'PY'
import sys,ipaddress
for field in sys.argv[1:]:
    host,port=field.split(':')
    ip=ipaddress.IPv4Address(host)
    if not (ip.is_private and not ip.is_unspecified and port.isdigit() and 1024<=int(port)<65536):raise SystemExit("invalid relay address")
PY
id="$(git rev-parse HEAD)-$(date +%s)"
pin=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["pin"])' "$HOME/Library/Application Support/codex-mobile/pair.json")
[[ "$pin" =~ ^[0-9a-f]{64}$ ]] || exit 1
arch="$(ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "$remote" bash -s -- "$root" "$port" "$id" <<'REMOTE'
set -euo pipefail
[[ $(uname) = Linux ]]
for bin in systemctl openssl ss sha256sum;do command -v "$bin" >/dev/null;done
case $(uname -m) in x86_64) echo amd64;; aarch64) echo arm64;; *) exit 2;;esac
if [[ -e $1 ]];then
 [[ ! -L $1 && $(cat "$1/.owner") = codex-mobile-relay ]]
else
 if systemctl cat codex-mobile-relay.service >/dev/null 2>&1;then exit 2;fi
 mkdir "$1"; echo codex-mobile-relay >"$1/.owner"
fi
if systemctl cat codex-mobile-relay.service >/dev/null 2>&1;then
 systemctl cat codex-mobile-relay.service | grep -F "ExecStart=$1/current/relay " >/dev/null
fi
if [[ -n $(ss -H -ltn "sport = :$2") ]]; then
 pid=$(systemctl show codex-mobile-relay -p MainPID --value)
 [[ $pid != 0 ]] && ss -H -ltnp "sport = :$2" | grep -F "pid=$pid," >/dev/null || exit 2
fi
mkdir -p "$1/releases/$3"
REMOTE
)"
[[ $arch = amd64 || $arch = arm64 ]]
scp -q -o BatchMode=yes -o StrictHostKeyChecking=yes "dist/linux-$arch/relay" dist/{SHA256SUMS,SHA256SUMS.sig,release.pub,COMMIT} "$remote:$root/releases/$id/"
fingerprint=$(shasum -a256 scripts/release.pub|awk '{print $1}')
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "$remote" bash -s -- "$root" "$id" "$fingerprint" "$arch" "$listen:$port" "$target" "$pin" <<'REMOTE'
set -euo pipefail
cd "$1/releases/$2"
echo "$3  release.pub" | sha256sum -c -
openssl dgst -sha256 -verify release.pub -signature SHA256SUMS.sig SHA256SUMS
awk -v p="./linux-$4/relay" '$2==p {print $1," relay"}' SHA256SUMS | sha256sum -c -
chmod 755 relay
[[ $(./relay -version) = "${2%-*}" ]]
unit=/etc/systemd/system/codex-mobile-relay.service
cat > relay.service <<UNIT
[Unit]
Description=Codex Mobile private relay
After=network-online.target
[Service]
ExecStart=$1/current/relay -listen $5 -target $6
Restart=on-failure
DynamicUser=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
[Install]
WantedBy=multi-user.target
UNIT
old=$(readlink "$1/current" || true)
restore(){
 trap - ERR
 if [[ -n $old ]];then
  ln -sfn "$old" "$1/current"; cp "$1/current/relay.service" "$unit"
  systemctl daemon-reload;systemctl restart codex-mobile-relay
 else
  systemctl disable --now codex-mobile-relay || true
  rm -f "$unit" "$1/current";systemctl daemon-reload;echo "首次发布失败" >&2
 fi
 exit 1
}
trap restore ERR
ln -sfn "releases/$2" "$1/current"
cp relay.service "$unit"
systemctl daemon-reload
systemctl enable codex-mobile-relay
systemctl restart codex-mobile-relay
sleep 1
systemctl is-active codex-mobile-relay
check=$(timeout 10 openssl s_client -connect "$5" </dev/null 2>/dev/null | openssl x509 -outform der | sha256sum | awk '{print $1}')
test "$check" = "$7"
version=$(printf 'GET /health HTTP/1.0\r\nHost: codex-mobile.local\r\n\r\n' | timeout 10 openssl s_client -connect "$5" -quiet 2>/dev/null | tail -1)
test "$version" = "${2%-*}"
./relay -version
REMOTE
dist/macos-arm64/host probe "$listen:$port" "${id%-*}"

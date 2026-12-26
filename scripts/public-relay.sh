#!/usr/bin/env bash
# Called by deploy.sh relay after validating the signed release.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
remote="${DEPLOY_HOST:?请明确指定中继服务器的 SSH 目标}"
root="${DEPLOY_ROOT:-/opt/codex-mobile}"
caddy="${CADDY_DIR:-/www/server}"
url="${RELAY_URL:?set RELAY_URL}"
[[ "$url" =~ ^wss://([a-z0-9.-]+)/v1/tunnel$ ]] || exit 2
domain="${BASH_REMATCH[1]}"
[[ "$remote" =~ ^[a-zA-Z0-9_]+@[a-zA-Z0-9.-]+$ && "$root" =~ ^/opt/[A-Za-z0-9_-]+$ && "$caddy" =~ ^/[a-zA-Z0-9/_-]+$ ]] || exit 2
read -ra hosts <<<"${RELAY_ROUTES:?set RELAY_ROUTES to space-separated mac=privateIP:port entries}"
[[ ${#hosts[@]} -gt 0 ]]
opts=(-o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=10)
run_mac() {
  local mac="$1" op="$2" expected="${3:-}"
  if [[ "$mac" = local ]]; then
    "$HOME/Library/Application Support/codex-mobile/current/host" "$op" "$url" ${expected:+"$expected"}
  else
    ssh "${opts[@]}" "$mac" '"$HOME/Library/Application Support/codex-mobile/current/host"' "$op" "$url" $expected
  fi
}
work=$(mktemp -d)
trap 'rm -f "$work/targets" "$work/routes.json" "$work/arch"; rmdir "$work"' EXIT
commit=$(cat dist/COMMIT)
id="$commit-$(date +%s)"
for entry in "${hosts[@]}"; do
  [[ "$entry" =~ ^([A-Za-z0-9][A-Za-z0-9._-]*)=([0-9.]+:[0-9]+)$ ]] || exit 2
  mac="${BASH_REMATCH[1]}"; target="${BASH_REMATCH[2]}"
  proof=$(run_mac "$mac" relay-verifier)
  [[ "$proof" =~ ^[0-9a-f]{64}$ ]] || exit 2
  echo "$proof $target" >>"$work/targets"
done
python3 - "$work" <<'PY'
import json,sys,ipaddress,pathlib
d=pathlib.Path(sys.argv[1])
routes={}
for line in (d/'targets').read_text().splitlines():
    verifier,target=line.split()
    addr,port=target.split(':')
    ip=ipaddress.IPv4Address(addr)
    if not any(ip in ipaddress.IPv4Network(n) for n in ('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')) or not 1024<=int(port)<=65535:
        sys.exit("invalid private target")
    if verifier in routes or target in routes.values():
        sys.exit("duplicate route")
    routes[verifier]=target
(d/'routes.json').write_text(json.dumps(routes))
PY
server() { ssh "${opts[@]}" "$remote" bash -s -- "$root" "$id" "$caddy" "$domain" "$@"; }
server >"$work/arch" <<'REMOTE'
set -euo pipefail
umask 022
[[ $(uname) = Linux && -x "$3/caddy" && -d "$3/conf" ]]
for tool in python3 systemctl ss openssl sha256sum; do command -v "$tool" >/dev/null; done
case $(uname -m) in x86_64) echo amd64;; aarch64) echo arm64;; *) exit 2;; esac
svc=codex-mobile-relay
if [[ -e "$1" ]];then
  [[ ! -L "$1" && $(cat "$1/.owner") = "$svc" ]]
else
  if systemctl cat "$svc.service" >/dev/null 2>&1; then exit 2; fi
  mkdir "$1"; echo "$svc" >"$1/.owner"
fi
if systemctl cat "$svc.service" >/dev/null 2>&1;then
  systemctl cat "$svc.service" |grep -F "ExecStart=$1/current/relay -listen 127.0.0.1:8766 -routes " >/dev/null
fi
if [[ -n $(ss -H -ltn 'sport = :8766') ]]; then
  pid=$(systemctl show "$svc" -p MainPID --value)
  [[ $pid != 0 ]] && ss -H -ltnp 'sport = :8766' | grep -F "pid=$pid," >/dev/null || exit 2
fi
mkdir -p "$1/releases"
mkdir "$1/releases/$2"
REMOTE
arch=$(cat "$work/arch")
[[ "$arch" = amd64 || "$arch" = arm64 ]]
scp -q "${opts[@]}" "dist/linux-$arch/relay" dist/{SHA256SUMS,SHA256SUMS.sig,release.pub,COMMIT} \
  "$work/routes.json" scripts/relay-site.py "$remote:$root/releases/$id/"
fingerprint=$(shasum -a256 scripts/release.pub|awk '{print $1}')
routes=$(shasum -a256 "$work/routes.json"|awk '{print $1}')
site=$(shasum -a256 scripts/relay-site.py|awk '{print $1}')
rollback() {
  trap - ERR
  server <<'REMOTE'
set -euo pipefail
rel="$1/releases/$2"
[[ -e "$rel/switched" && "$(readlink "$1/current")" == "releases/$2" ]] || exit 0
svc=codex-mobile-relay
unit="/etc/systemd/system/$svc.service"
old=$(cat "$rel/previous")
if [[ -n $old ]];then
  ln -sfn "$old" "$1/current"
  cp "$1/current/relay.service" "$unit"
  systemctl daemon-reload
  systemctl restart "$svc"
  systemctl is-active "$svc"
else
  systemctl disable --now "$svc" || true
  rm -f "$unit" "$1/current"
  systemctl daemon-reload
fi
if [[ -f "$rel/site-added" ]];then
  cd "$3"; python3 "$rel/relay-site.py" "$4" disable
fi
echo "已撤回中继发布" >&2
REMOTE
  exit 1
}
trap rollback ERR
if ! server "$fingerprint" "$arch" "$routes" "$site" <<'REMOTE'
set -euo pipefail
umask 022
rel="$1/releases/$2"
cd "$rel"
printf '%s  release.pub\n%s  routes.json\n%s  relay-site.py\n' "$5" "$7" "$8" | sha256sum -c -
openssl dgst -sha256 -verify release.pub -signature SHA256SUMS.sig SHA256SUMS
awk -v p="./linux-$6/relay" '$2==p {print $1," relay"}' SHA256SUMS | sha256sum -c -
chmod 755 relay
chmod 600 routes.json
[[ $(./relay -version) = "${2%-*}" ]]
svc=codex-mobile-relay
unit="/etc/systemd/system/$svc.service"
cat >relay.service <<UNIT
[Unit]
Description=Codex Mobile authenticated WSS relay
After=network-online.target
[Service]
LoadCredential=routes:$1/current/routes.json
ExecStart=$1/current/relay -listen 127.0.0.1:8766 -routes \${CREDENTIALS_DIRECTORY}/routes
Restart=on-failure
DynamicUser=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
[Install]
WantedBy=multi-user.target
UNIT
site=$(cd "$3" && python3 "$rel/relay-site.py" "$4" check)
readlink "$1/current" > previous || true
touch switched
ln -sfn "releases/$2" "$1/current"
cp relay.service "$unit"
systemctl daemon-reload
systemctl enable "$svc"
systemctl restart "$svc"
sleep 1
systemctl is-active "$svc"
ss -Hltpn 'sport = :8766' |grep '127.0.0.1:8766'
if [[ "$site" = new ]];then
  (cd "$3" && python3 "$rel/relay-site.py" "$4" enable)
  touch site-added
fi
REMOTE
then
  rollback
fi
# Probe through the public DNS name with OS trust, then use each Mac's own
# pinned host probe, including a real, read-only authenticated SSE request.
ready=0
for _ in {1..32}; do
  if [[ "$(curl -s --noproxy '*' --max-time 5 -o /dev/null -w '%{http_code}' "https://$domain/v1/tunnel" || true)" = 401 ]];then
    ready=1; break
  fi
  sleep 3
done
test "$ready" = 1
for entry in "${hosts[@]}"; do
  run_mac "${entry%%=*}" probe "$commit" || rollback
done
trap - ERR
echo "WSS relay verified: $url (${#hosts[@]} hosts) $commit"

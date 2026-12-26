#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
root="$HOME/Library/Application Support/codex-mobile"
label=cc.raoqu.codex-mobile.host
domain="gui/$(id -u)"
plist="$HOME/Library/LaunchAgents/$label.plist"
mode="${1:-local}"
menuLabel=cc.raoqu.codex-mobile.menu
menuPlist="$HOME/Library/LaunchAgents/$menuLabel.plist"
menuApp=CodexMobileMenu.app
menuExe="$root/current/$menuApp/Contents/MacOS/CodexMobileMenu"
verify_menu(){
  codesign --verify --strict -R='identifier "cc.raoqu.codex-mobile.menu" and certificate leaf = H"F819C0842C0FAC385565783C2CE60FB902D8F241"' "$1"
}
verify_release(){
  local source="$1" signature installed
  codesign --verify --strict -R scripts/host.req "$source/host" || return 1
  signature=$(codesign -dvv -r- "$source/host" 2>&1 | grep -E '^(Identifier=|TeamIdentifier=|designated => )') || return 1
  grep -Fx 'TeamIdentifier=4KWT6HL672' <<<"$signature" >/dev/null || return 1
  grep -Fx 'Identifier=cc.raoqu.codex-mobile.host' <<<"$signature" >/dev/null || return 1
  grep '^designated => ' <<<"$signature" >/dev/null || return 1
  if [[ -e "$root/host" ]]; then
    codesign --verify --strict -R scripts/host.req "$root/host" || return 1
    installed=$(codesign -dvv -r- "$root/host" 2>&1 | grep -E '^(Identifier=|TeamIdentifier=|designated => )') || return 1
    [[ "$signature" = "$installed" ]] || { echo "Mac 主机签名身份或 DR 不一致" >&2; return 1; }
  fi
  if [[ -f "$source/service.plist" ]]; then
    [[ "$(plutil -extract ProgramArguments.0 raw -o - "$source/service.plist")" = "$root/host" ]] || return 1
    if [[ -f "$source/menu.plist" ]]; then
      [[ "$(plutil -extract ProgramArguments.0 raw -o - "$source/menu.plist")" = "$menuExe" ]] || return 1
      verify_menu "$source/$menuApp" || return 1
    fi
  fi
}
stop_menu(){
  if ! launchctl print "$domain/$menuLabel" >/dev/null 2>&1; then return 0; fi
  launchctl bootout "$domain/$menuLabel" || return 1
  for _ in {1..40}; do
    sleep 0.25
    if ! launchctl print "$domain/$menuLabel" >/dev/null 2>&1; then return 0; fi
  done
  return 1
}
install_ios(){
  local pairing="${1:-}"
  if [[ -n "$pairing" || -n "${SIMULATOR_ID:-}" ]]; then
    scripts/sim.sh dist/iphonesimulator/CodexMobile.app "$pairing"
    if [[ -n "$pairing" ]]; then rm -f "$pairing"; fi
  fi
  if [[ -n "${IOS_DEVICE_ID:-}" ]]; then
    xcrun devicectl device install app --timeout 60 --device "$IOS_DEVICE_ID" dist/iphoneos/CodexMobile.app
    xcrun devicectl device info apps --timeout 20 --device "$IOS_DEVICE_ID" --filter "bundleIdentifier == 'cc.raoqu.codex-mobile'" | grep 'cc.raoqu.codex-mobile'
  fi
}
# bootout can return while launchd is still tearing down the old service.
stop_agent(){
  stop_menu || return 1
  if ! launchctl print "$domain/$label" >/dev/null 2>&1; then return 0; fi
  launchctl bootout "$domain/$label" || return 1
  for _ in {1..40};do
    sleep 0.25
    if ! launchctl print "$domain/$label" >/dev/null 2>&1; then return 0; fi
  done
  echo "旧服务尚未退出" >&2
  return 1
}
start_agent(){
  local result
  for _ in {1..6};do
    if result=$(launchctl bootstrap "$domain" "$plist" 2>&1); then
      if [[ -f "$menuPlist" ]]; then launchctl bootstrap "$domain" "$menuPlist" || return 1; fi
      return 0
    fi
    sleep 0.5
  done
  echo "$result" >&2
  return 1
}
check_host_target(){
  if [[ -L "$root/host" || ( -e "$root/host" && ! -f "$root/host" ) ]]; then
    echo "主机安装路径已被占用" >&2
    return 1
  fi
  if [[ -e "$root/host" ]]; then
    codesign --verify --strict -R scripts/host.req "$root/host" || return 1
  fi
  [[ -f "$root/state.json" ]] || return 0
  python3 - "$root/state.json" <<'PY'
import json,sys
if any(j['status'] in ('running','queued','steering') for j in json.load(open(sys.argv[1])).get('jobs') or []):raise SystemExit('主机仍有任务，请等待队列结束后再升级')
PY
}
# macOS attributes folder consent to the resolved executable path. Keep
# release archives immutable and replace a verified copy at one real path.
activate_release(){
  local source="$root/$1" staging
  verify_release "$source" || return 1
  staging=$(mktemp "$root/.host.XXXXXX") || return 1
  if ! install -m 755 "$source/host" "$staging" ||
     ! codesign --verify --strict -R scripts/host.req "$staging" ||
     ! cmp -s "$source/host" "$staging" ||
     ! mv -f "$staging" "$root/host"; then
    rm -f "$staging"
    return 1
  fi
  ln -sfn "$1" "$root/current" || return 1
  cp "$source/service.plist" "$plist" || return 1
  if [[ -f "$source/menu.plist" ]]; then
    cp "$source/menu.plist" "$menuPlist" || return 1
  else
    rm -f "$menuPlist" || return 1
  fi
}
probe_agent(){
  local address bind
  address=$(plutil -extract EnvironmentVariables.MOBILE_LISTEN raw -o - "$plist") || return 1
  bind="${address%:*}"
  if [[ "$bind" = 0.0.0.0 ]]; then bind=127.0.0.1; fi
  MOBILE_HOME="$root" "$root/host" probe "$bind:${address##*:}" "$1" || return 1
  launchctl print "$domain/$label" | grep 'state = running' || return 1
  launchctl print "$domain/$label" | grep -F "program = $root/host" || return 1
  cmp "$root/host" "$root/current/host" || return 1
  verify_release "$root/current" || return 1
  if [[ -f "$menuPlist" ]]; then
    launchctl print "$domain/$menuLabel" | grep 'state = running' || return 1
    launchctl print "$domain/$menuLabel" | grep -F "program = $menuExe" || return 1
  fi
}
if [[ "$mode" = local || "$mode" = host || "$mode" = rollback ]]; then
  if [[ -e "$menuPlist" || -L "$menuPlist" ]] || launchctl print "$domain/$menuLabel" >/dev/null 2>&1; then
    [[ -f "$menuPlist" && ! -L "$menuPlist" && "$(plutil -extract Label raw -o - "$menuPlist")" = "$menuLabel" &&
       "$(plutil -extract ProgramArguments.0 raw -o - "$menuPlist")" = "$menuExe" ]] || { echo "菜单栏服务名已被占用"; exit 1; }
  fi
fi
if [[ "$mode" = rollback ]]; then
  old="${2:?请指定 release ID}"
  [[ "$old" =~ ^[a-f0-9]{40}-[0-9]+$ && -f "$root/releases/$old/host" ]] || exit 2
  verify_release "$root/releases/$old"
  check_host_target
  stop_agent
  activate_release "releases/$old"
  start_agent
  probe_agent "${old%-*}"
  exit
fi
if [[ "$mode" = host ]]; then
  # A second Mac receives only the signed host release, without a Git checkout or iOS SDK.
  openssl dgst -sha256 -verify scripts/release.pub -signature dist/SHA256SUMS.sig dist/SHA256SUMS
  (
    cd dist
    for item in COMMIT RELEASE macos-arm64/host qr.swift release.pub linux-{amd64,arm64}/relay "macos-arm64/$menuApp/Contents/MacOS/CodexMobileMenu"; do
      grep -Fx "$(shasum -a 256 "./$item")" SHA256SUMS >/dev/null || exit 1
    done
  )
  commit=$(cat dist/COMMIT)
  [[ "$commit" =~ ^[a-f0-9]{40}$ ]] || exit 1
  [[ "${MOBILE_DESKTOP:-1}" = 1 || -f "$root/state.json" ]] || { echo "首次单独安装主机需要桌面项目"; exit 1; }
else
  commit=$(git rev-parse HEAD)
  if [[ -n "$(git status --porcelain)" || ! -f dist/COMMIT || "$(cat dist/COMMIT)" != "$commit" ]]; then
    echo "请用干净工作区对当前提交运行 ./build.sh" >&2;exit 1
  fi
  openssl dgst -sha256 -verify scripts/release.pub -signature dist/SHA256SUMS.sig dist/SHA256SUMS
  (cd dist && shasum -a 256 -c SHA256SUMS >/dev/null)
  if [[ "$mode" = relay ]]; then
    # Optional per-user destination. Treat its contents as data, never shell code.
    targetFile="$HOME/.config/codex-mobile/relay-target"
    if [[ -z "${DEPLOY_HOST:-}" && -f "$targetFile" ]]; then
      DEPLOY_HOST="$(cat "$targetFile")"
      export DEPLOY_HOST
    fi
    : "${DEPLOY_HOST:?请先设置 DEPLOY_HOST 或配置本机 relay-target}"
    if [[ -n "${RELAY_URL:-}" ]]; then exec scripts/public-relay.sh; fi
    exec scripts/relay.sh
  fi
  [[ "$mode" = local || "$mode" = ios ]] || exit 2
  scripts/sign.sh device dist/iphoneos/CodexMobile.app
  scripts/sign.sh device dist/iphonesimulator/CodexMobile.app
  if [[ "$mode" = ios ]]; then
    # A client-only update must not restart the host or replace a simulator's pairing.
    [[ -n "${SIMULATOR_ID:-}${IOS_DEVICE_ID:-}" ]] || { echo "请指定 SIMULATOR_ID 或 IOS_DEVICE_ID" >&2; exit 2; }
    install_ios
    exit 0
  fi
fi
verify_release dist/macos-arm64
verify_menu "dist/macos-arm64/$menuApp"
[[ "$(dist/macos-arm64/host version)" = "$commit" ]] || exit 1
if [[ ! -e "$root/.owner" ]]; then
  if [[ -e "$root" || -e "$plist" ]] || launchctl print "$domain/$label" >/dev/null 2>&1; then echo "安装目录或服务名已被占用";exit 1; fi
  mkdir -p "$root";echo "$label" >"$root/.owner"
fi
[[ "$(cat "$root/.owner")" = "$label" && ! -L "$root" ]] || exit 1
if [[ -f "$plist" && "$(plutil -extract Label raw -o - "$plist")" != "$label" ]];then exit 1;fi
export MOBILE_LISTEN="${MOBILE_LISTEN:-0.0.0.0:8765}"
port="${MOBILE_LISTEN##*:}"
bind="${MOBILE_LISTEN%:*}"
if [[ "$bind" = 0.0.0.0 ]];then bind=127.0.0.1;fi
interface=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}' || true)
pairAddress="${PAIR_ADDRESS:-$(ipconfig getifaddr "${interface:-en0}" || ipconfig getifaddr en0 || echo "$bind")}"
export MOBILE_HOST_NAME="${MOBILE_HOST_NAME:-$(scutil --get LocalHostName)}"
if [[ "$MOBILE_LISTEN" != 0.0.0.0:* ]];then pairAddress="$bind";fi
if ! launchctl print "$domain/$label" >/dev/null 2>&1 && lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null; then echo "端口 $port 已占用"; exit 1; fi
bundled="/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
if [[ -z "${MOBILE_DESKTOP_BIN:-}" && ! -x "$bundled" ]]; then
  for candidate in "/Applications/Codex.app/Contents/Resources/codex" "$HOME/Applications/Codex.app/Contents/Resources/codex"; do
    if [[ -x "$candidate" ]]; then export MOBILE_DESKTOP_BIN="$candidate"; break; fi
  done
fi
cli="${CODEX_BIN:-$(command -v codex || true)}"
cli="${cli:-${MOBILE_DESKTOP_BIN:-$bundled}}"
[[ -x "$cli" ]] || { echo "找不到可执行的 Codex CLI"; exit 1; }
HOST_CODEX=$(realpath "$cli")
node=$(command -v node || true)
if [[ -z "$node" && -x "$HOME/.local/bin/node" ]]; then node="$HOME/.local/bin/node"; fi
HOST_NODE=/usr/bin
if [[ -n "$node" ]]; then HOST_NODE=$(dirname "$(realpath "$node")"); fi
export HOST_CODEX HOST_NODE
if [[ "$mode" = local ]]; then export MOBILE_BOOTSTRAP_ROOT="$(pwd -P)"; fi
check_host_target
releaseID="$commit-$(date +%s)"
release="$root/releases/$releaseID"
mkdir -p "$release" "$HOME/Library/LaunchAgents"
install -m 755 dist/macos-arm64/host "$release/host"
cp dist/{COMMIT,RELEASE,qr.swift,SHA256SUMS,SHA256SUMS.sig,release.pub} "$release/"
ditto "dist/macos-arm64/$menuApp" "$release/$menuApp"
for arch in amd64 arm64; do
  mkdir "$release/linux-$arch"
  install -m 755 "dist/linux-$arch/relay" "$release/linux-$arch/relay"
done
codesign --verify --strict -R scripts/host.req "$release/host"
python3 - "$root" "$label" "$release/service.plist" "$plist" "$menuLabel" "$menuExe" <<'PY'
import os,plistlib,sys
root,label,dest,installed,menu,exe=sys.argv[1:]
with open(os.path.join(os.path.dirname(dest),"menu.plist"),"wb") as f:
    plistlib.dump(dict(Label=menu,ProgramArguments=[exe],RunAtLoad=True,KeepAlive=True,
                      LimitLoadToSessionType="Aqua",ThrottleInterval=10,
                      StandardErrorPath=root+"/menu.log"),f)
env={"PATH":os.environ['HOST_NODE']+":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
     "CODEX_BIN":os.environ['HOST_CODEX'],"MOBILE_HOME":root,"MOBILE_LISTEN":os.environ['MOBILE_LISTEN']}
env["MOBILE_DESKTOP"]=os.getenv("MOBILE_DESKTOP","1")
# Preserve this Mac's explicit choice across upgrades, never infer it from a thread.
sandbox=os.getenv("MOBILE_SANDBOX")
if sandbox is None and os.path.isfile(installed):
    with open(installed,"rb") as f:
        sandbox=plistlib.load(f).get("EnvironmentVariables",{}).get("MOBILE_SANDBOX")
if sandbox is None: sandbox="danger-full-access"
if sandbox not in ("workspace-write","danger-full-access"):
    raise SystemExit("MOBILE_SANDBOX 必须为 workspace-write 或 danger-full-access")
env["MOBILE_SANDBOX"]=sandbox
print("移动任务权限",sandbox)
for key in ("MOBILE_INBOX","MOBILE_DESKTOP_BIN","CODEX_HOME","MOBILE_BOOTSTRAP_ROOT"):
    if os.getenv(key): env[key]=os.environ[key]
with open(dest,'wb') as f:plistlib.dump(dict(Label=label,ProgramArguments=[root+"/host"],RunAtLoad=True,KeepAlive=True,EnvironmentVariables=env,StandardErrorPath=root+"/host.log",ThrottleInterval=10),f)
PY
plutil -lint "$release/service.plist" "$release/menu.plist"
verify_release "$release"
export MOBILE_HOME="$root"
previous=$(readlink "$root/current" || true)
if [[ ! -f "$root/state.json" && "$mode" = local && "${MOBILE_DESKTOP:-1}" != 1 ]]; then
  "$release/host" add 移动应用 codex-mobile "$PWD"
fi
"$release/host" pair "https://$pairAddress:$port"
xcrun swift dist/qr.swift "$root/pair.json"
restore(){
  trap - ERR
  stop_agent
  if [[ -n "$previous" ]];then
    activate_release "$previous"
    start_agent
    probe_agent "$(cat "$root/current/COMMIT")"
    echo "已切回 ${previous}，旧版健康检查通过" >&2
  else
    rm -f "$plist" "$menuPlist" "$root/current"
    echo "首次发布失败，无旧版可恢复" >&2
  fi
  exit 1
}
check_host_target
trap restore ERR
stop_agent
activate_release "releases/$releaseID"
start_agent
probe_agent "$commit"
trap - ERR
echo "主机 $releaseID 已启动。私密配对码 $root/pair.png"
if [[ "$mode" = host ]]; then exit 0; fi
# Simulator needs a separate endpoint so the phone can keep using the LAN QR.
mkdir -p .local/sim
cp "$root/pair.json" .local/sim/pair.json
python3 - "$bind" "$port" <<'PY'
import json,sys,pathlib
p=pathlib.Path('.local/sim/pair.json')
pair=json.loads(p.read_text());pair['url']='https://'+sys.argv[1]+':'+sys.argv[2]
p.write_text(json.dumps(pair))
PY
install_ios .local/sim/pair.json

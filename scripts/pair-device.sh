#!/usr/bin/env bash
# Import one or more trusted pair files into the development app on a paired iPhone.
set -euo pipefail
umask 077
: "${IOS_DEVICE_ID:?请指定已配对的 iPhone}"
[[ $# -gt 0 ]] || { echo "用法: scripts/pair-device.sh pair.json [其他配对文件，- 表示标准输入]" >&2; exit 2; }
app=cc.raoqu.codex-mobile
if [[ "$1" == --install-personal ]]; then
  [[ $# -eq 3 && -d "$2" && -f "$3" ]] || { echo "需要个人签名的 .app 和本机配对文件" >&2; exit 2; }
  : "${IOS_TEAM_ID:?请指定机主选择的 Personal Team ID}"
  [[ "$IOS_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || { echo "个人团队 ID 无效" >&2; exit 2; }
  app=$(plutil -extract CFBundleIdentifier raw -o - "$2/Info.plist")
  [[ "$app" =~ ^local\.cm[0-9a-f]{12}\.mobile$ ]] || { echo "需要 INIT.md 生成的个人应用标识" >&2; exit 2; }
  # Only hand credentials to the exact personal build that was just installed.
  req="anchor apple generic and certificate leaf[subject.OU] = \"$IOS_TEAM_ID\""
  codesign --verify --strict -R="identifier \"$app.Share\" and $req" "$2/PlugIns/Share.appex"
  codesign --verify --strict -R="identifier \"$app.Controls\" and $req" "$2/PlugIns/Controls.appex"
  codesign --verify --strict -R="identifier \"$app\" and $req" "$2"
  xcrun devicectl device install app --timeout 90 --device "$IOS_DEVICE_ID" "$2"
  shift 2
fi
work=$(mktemp -d)
file="$work/codex-hosts.json"
trap 'if [[ -f "$file" ]]; then unlink "$file"; fi; rmdir "$work"' EXIT
# Credentials never appear in launch arguments, the app bundle or the build log.
python3 -c '
import json, re, sys
pairs=[]
for path in sys.argv[1:]:
    if path == "-":
        p=json.load(sys.stdin)
    else:
        with open(path) as f: p=json.load(f)
    if not p.get("url","").startswith("https://") or not all(re.fullmatch("[a-f0-9]{64}", p.get(k,"")) for k in ("pin","token")):
        raise SystemExit("配对信息无效")
    if any(p["pin"] == q["pin"] for q in pairs):
        raise SystemExit("重复的主机身份")
    pairs.append(p)
json.dump(pairs,sys.stdout)
' "$@" >"$file"
xcrun devicectl device copy to --timeout 30 --device "$IOS_DEVICE_ID" \
  --domain-type appDataContainer --domain-identifier "$app" \
  --source "$file" --destination Library/Caches/codex-hosts.json
xcrun devicectl device process launch --timeout 20 --device "$IOS_DEVICE_ID" \
  --terminate-existing "$app" -- --import-hosts

#!/usr/bin/env bash
# Import one or more trusted pair files into the development app on a paired iPhone.
set -euo pipefail
umask 077
: "${IOS_DEVICE_ID:?请指定已配对的 iPhone}"
[[ $# -gt 0 ]] || { echo "用法: scripts/pair-device.sh pair.json [其他配对文件，- 表示标准输入]" >&2; exit 2; }
app=cc.raoqu.codex-mobile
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

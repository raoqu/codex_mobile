#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
device="${SIMULATOR_ID:-$(xcrun simctl list devices booted -j | python3 -c 'import json,sys
phones=[i["udid"] for devices in json.load(sys.stdin)["devices"].values() for i in devices if i["name"].startswith("iPhone")]
print(phones[-1] if phones else "")')}"
if [[ -z "$device" ]]; then
  device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print([i["udid"] for devices in json.load(sys.stdin)["devices"].values() for i in devices if i["name"].startswith("iPhone")][-1])')
  xcrun simctl boot "$device"
fi
xcrun simctl bootstatus "$device" -b >/dev/null
id=cc.raoqu.codex-mobile
xcrun simctl terminate "$device" "$id" 2>/dev/null || true
xcrun simctl install "$device" "$1"
if [[ -n "${2:-}" ]]; then
  container="$(xcrun simctl get_app_container "$device" "$id" data)"
  install -m600 "$2" "$container/Documents/pair.json"
fi
xcrun simctl launch "$device" "$id"
echo "Simulator $device"

#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .local
if [[ "${1:-}" = check ]]; then
  test -z "$(gofmt -l host server)" || { gofmt -l host server; exit 1; }
  for f in *.sh scripts/*.sh; do bash -n "$f"; done
  go vet ./...
  go test -count=1 -timeout 75s -race ./...
  xcrun swift-format lint -s ios/Sources/*.swift ios/UITests/*.swift scripts/*.swift
  scripts/ios.sh Debug
  echo "Go, Codex 本地协议、TLS 中继和 iOS 模拟器构建检查通过"
  exit
fi
group=本地开发
if [[ "${1:-}" = ui ]]; then
  group="UI 验证"
  export MOBILE_HOME="$(mktemp -d "$PWD/.local/uitest.XXXXXX")"
  export CODEX_BIN="$PWD/scripts/fixture.py"
  export DEV_PORT=18763
  export MOBILE_DESKTOP=1 MOBILE_DESKTOP_BIN="$CODEX_BIN" CODEX_HOME="$MOBILE_HOME/desktop"
  python3 scripts/desktop_fixture.py
else
  export MOBILE_HOME="$PWD/.local/dev"
fi
export MOBILE_LISTEN="127.0.0.1:${DEV_PORT:-18764}"
unset MOBILE_INBOX
mkdir -p "$MOBILE_HOME"
go build -o .local/codex-mobile-host ./host
scripts/sign.sh host .local/codex-mobile-host
if [[ ! -e "$MOBILE_HOME/state.json" ]]; then
  .local/codex-mobile-host add "$group" codex-mobile "$PWD"
fi
.local/codex-mobile-host pair "https://$MOBILE_LISTEN"
scripts/ios.sh Debug
.local/codex-mobile-host &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true' EXIT
trap 'exit 130' INT TERM
sleep 0.4
kill -0 "$pid"
scripts/sim.sh .local/xcode/Build/Products/Debug-iphonesimulator/CodexMobile.app "$MOBILE_HOME/pair.json"
if [[ "${1:-}" = ui ]]; then
  : "${SIMULATOR_ID:?设置 SIMULATOR_ID 指定测试机}"
  xcodebuild -project ios/CodexMobile.xcodeproj -scheme CodexMobile -derivedDataPath "$PWD/.local/xcode" -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -parallel-testing-enabled NO test
  exit
fi
echo "https://$MOBILE_LISTEN • iOS 模拟器已配对，发送任务会调用真实 Codex，Ctrl+C 停止"
wait "$pid"

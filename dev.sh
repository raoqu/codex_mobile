#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .local
if [[ "${1:-}" = check ]]; then
  python3 scripts/check-share.py
  test -z "$(gofmt -l host server internal)" || { gofmt -l host server internal; exit 1; }
  for f in *.sh scripts/*.sh server/standalone/*.sh macos/*.command; do bash -n "$f"; done
  go vet ./...
  go test -count=1 -timeout 75s -race ./...
  xcrun swift-format lint -s ios/Sources/*.swift ios/Share/*.swift ios/Controls/*.swift ios/UITests/*.swift scripts/*.swift macos/*.swift
  cat ios/Sources/ControlHost.swift ios/Sources/History.swift ios/Sources/CompletionTracker.swift ios/Sources/GroupOrder.swift ios/Sources/ReplyPrompt.swift scripts/history-check.swift | xcrun swift -
  cat ios/Sources/{History,TemplateLibrary,ReviewPresets}.swift scripts/template-check.swift | xcrun swift -
  cat ios/Sources/{History,InlineSyntax,MessageMarkdown,ViewedFileCache,ChatFile,CachePlan}.swift scripts/cache-plan-check.swift | xcrun swift -
  cat ios/Sources/{ViewedFileCache,FileProgress}.swift scripts/file-cache-check.swift | xcrun swift -
  cat ios/Sources/InlineSyntax.swift ios/Sources/MessageMarkdown.swift scripts/markdown-check.swift | xcrun swift -
  cat ios/Sources/PhotoCanvas.swift scripts/photo-check.swift | xcrun swift -
  scripts/check-menu.sh
  scripts/ios.sh Debug
  echo "Go, Codex 本地协议、TLS 中继和 iOS 模拟器构建检查通过"
  exit
fi
group=本地开发
if [[ "${1:-}" = ui ]]; then
  group="UI 验证"
  export MOBILE_HOST_NAME="Studio"
  export MOBILE_RELAY=https://127.0.0.1:18761
  export MOBILE_HOME="$(mktemp -d "$PWD/.local/uitest.XXXXXX")"
  export GIT_CEILING_DIRECTORIES="$MOBILE_HOME"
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
  project="$PWD"
  if [[ "${1:-}" = ui ]]; then
    # File delivery correctly rejects everything inside the host's private state.
    project="$MOBILE_HOME-output/project"
    mkdir -p "$project"
  fi
  .local/codex-mobile-host add "$group" codex-mobile "$project"
fi
.local/codex-mobile-host pair "https://$MOBILE_LISTEN"
scripts/ios.sh Debug
.local/codex-mobile-host &
pid=$!
pids=("$pid")
cleanup() {
  kill "${pids[@]}" 2>/dev/null || true
  wait "${pids[@]}" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM
pair="$MOBILE_HOME/pair.json"
if [[ "${1:-}" = ui ]]; then
  second="$MOBILE_HOME/second"
  MOBILE_HOME="$second" .local/codex-mobile-host add "独立主机" sample "$second"
  # The second UI fixture has eleven writable projects to exercise search.
  for index in {1..10}; do
    mkdir "$second/extra$index"
    MOBILE_HOME="$second" .local/codex-mobile-host add "独立主机" "Extra$index" "$second/extra$index"
  done
  # Simulate a different LAN with the wrong certificate at the direct address.
  MOBILE_HOME="$second" MOBILE_HOST_NAME=Notebook MOBILE_RELAY=https://127.0.0.1:18762 \
    .local/codex-mobile-host pair https://127.0.0.1:18763
  MOBILE_HOME="$second" MOBILE_LISTEN=127.0.0.1:18762 MOBILE_DESKTOP=0 .local/codex-mobile-host &
  pids+=("$!")
  pair="$MOBILE_HOME/hosts.json"
  umask 077
  # Studio starts as a legacy pairing, with no route in the keychain.
  python3 - "$MOBILE_HOME" <<'PY' > "$pair"
import json, pathlib, sys
d=pathlib.Path(sys.argv[1])
studio=json.loads((d/'pair.json').read_text())
studio.pop('relay')
print(json.dumps([studio,json.loads((d/'second'/'pair.json').read_text())]))
PY
fi
sleep 0.4
for child in "${pids[@]}"; do kill -0 "$child"; done
scripts/sim.sh .local/xcode/Build/Products/Debug-iphonesimulator/CodexMobile.app "$pair"
if [[ "${1:-}" = ui ]]; then
  : "${SIMULATOR_ID:?设置 SIMULATOR_ID 指定测试机}"
  shift
  xcodebuild -project ios/CodexMobile.xcodeproj -scheme CodexMobile -derivedDataPath "$PWD/.local/xcode" -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -parallel-testing-enabled NO test "$@"
  exit
fi
echo "https://$MOBILE_LISTEN • iOS 模拟器已配对，发送任务会调用真实 Codex，Ctrl+C 停止"
wait "$pid"

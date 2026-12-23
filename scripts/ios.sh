#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-Debug}"
platform="${2:-iphonesimulator}"
args=()
if [[ "$platform" = iphoneos ]]; then
  args+=( -destination 'generic/platform=iOS' )
else
  args+=( -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO )
fi
xcodebuild -quiet -project ios/CodexMobile.xcodeproj -scheme CodexMobile -configuration "$configuration" -sdk "$platform" -derivedDataPath "$PWD/.local/xcode" "${args[@]}" build

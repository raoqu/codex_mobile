#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:?menu app path}"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp server/standalone/{compose.yaml,Dockerfile,README.md,verify.sh} "$app/Contents/Resources/"
cp ios/Sources/Assets.xcassets/AppIcon.appiconset/Icon.png "$app/Contents/Resources/"
cp macos/Info.plist "$app/Contents/"
sources=(macos/*.swift)
if [[ "${2:-}" = check ]]; then
  sources+=(-D MENU_CHECK scripts/menu-check.swift)
else
  sources+=(-O)
fi
xcrun swiftc -target arm64-apple-macosx14.0 -parse-as-library "${sources[@]}" \
  -o "$app/Contents/MacOS/CodexMobileMenu"
scripts/sign.sh menu "$app"

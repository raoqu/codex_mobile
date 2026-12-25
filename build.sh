#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
commit=$(git rev-parse HEAD)
revision="$commit"
if [[ -n "$(git status --porcelain)" ]]; then revision="$revision-dirty"; fi
private="${SIGNING_KEY_FILE:-$HOME/.config/codex-mobile/release.key}"
mkdir -p .local
stage="$(mktemp -d "$PWD/.local/build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage"/{macos-arm64,linux-amd64,linux-arm64,iphoneos,iphonesimulator}
[[ -f "$private" ]] || { echo "缺少发布私钥，请设置 SIGNING_KEY_FILE" >&2; exit 1; }
export CGO_ENABLED=0
for arch in amd64 arm64; do
  GOOS=linux GOARCH="$arch" go build -trimpath -ldflags "-s -w -X main.revision=$revision" -o "$stage/linux-$arch/relay" ./server
done
GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags "-s -w -X main.revision=$revision" -o "$stage/macos-arm64/host" ./host
scripts/sign.sh host "$stage/macos-arm64/host"
for target in iphoneos iphonesimulator; do
  scripts/ios.sh Release "$target"
  app="$stage/$target/CodexMobile.app"
  ditto ".local/xcode/Build/Products/Release-$target/CodexMobile.app" "$app"
  if [[ "$target" = iphoneos ]]; then
    scripts/sign.sh device "$app"
    # Package the signed app unchanged so a phone can save a single file.
    mkdir "$stage/Payload"
    ditto "$app" "$stage/Payload/CodexMobile.app"
    (cd "$stage" && ditto -c -k --norsrc --keepParent Payload iphoneos/CodexMobile.ipa)
    rm -rf "$stage/Payload"
    ditto -x -k "$stage/iphoneos/CodexMobile.ipa" "$stage"
    scripts/sign.sh device "$stage/Payload/CodexMobile.app"
    rm -rf "$stage/Payload"
  else
    scripts/sign.sh sim "$app"
  fi
done
cp docs/DEPLOY.md .env.example scripts/release.pub scripts/qr.swift "$stage/"
echo "$revision" > "$stage/COMMIT"
cat > "$stage/RELEASE" <<META
Codex Mobile 1.38.1 ($revision)
macOS arm64, iOS arm64, iOS Simulator arm64, Linux amd64/arm64
Apple SHA1 F819C0842C0FAC385565783C2CE60FB902D8F241
Release public key SHA256 $(shasum -a 256 scripts/release.pub | awk '{print $1}')
META
(
 cd "$stage"
 find . -type f ! -name SHA256SUMS ! -name SHA256SUMS.sig | LC_ALL=C sort | while IFS= read -r file; do shasum -a 256 "$file"; done >SHA256SUMS
 openssl dgst -sha256 -sign "$private" -out SHA256SUMS.sig SHA256SUMS
 openssl dgst -sha256 -verify release.pub -signature SHA256SUMS.sig SHA256SUMS
 shasum -a 256 -c SHA256SUMS >/dev/null
)
if [[ -e dist ]]; then mv dist "$stage.previous"; fi
mv "$stage" dist
rm -rf "$stage.previous"
cat dist/RELEASE
grep -E '/(host|relay|CodexMobile|CodexMobile.ipa)$' dist/SHA256SUMS

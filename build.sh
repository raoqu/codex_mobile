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
private="$(realpath "$private")"
export CGO_ENABLED=0
for arch in amd64 arm64; do
  GOOS=linux GOARCH="$arch" go build -trimpath -ldflags "-s -w -X main.revision=$revision" -o "$stage/linux-$arch/relay" ./server
done
GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags "-s -w -X main.revision=$revision" -o "$stage/macos-arm64/host" ./host
scripts/sign.sh host "$stage/macos-arm64/host"
scripts/menu.sh "$stage/macos-arm64/CodexMobileMenu.app"
for target in iphoneos iphonesimulator; do
  scripts/ios.sh Release "$target"
  app="$stage/$target/CodexMobile.app"
  ditto ".local/xcode/Build/Products/Release-$target/CodexMobile.app" "$app"
  if [[ "$target" = iphoneos ]]; then
    scripts/sign.sh device "$app"
    [[ "$(codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -extract aps-environment raw -)" = development &&
       "$(security cms -D -i "$app/embedded.mobileprovision" | plutil -extract Entitlements.aps-environment raw -)" = development ]] ||
      { echo "主应用签名或描述文件缺少 APNs 开发权限" >&2; exit 1; }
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
cp docs/{DEPLOY,INIT}.md .env.example scripts/release.pub scripts/qr.swift "$stage/"
echo "$revision" > "$stage/COMMIT"
cat > "$stage/RELEASE" <<META
Codex Mobile 1.75.1 ($revision)
macOS arm64, iOS arm64, iOS Simulator arm64, Linux amd64/arm64
Apple SHA1 F819C0842C0FAC385565783C2CE60FB902D8F241
Release public key SHA256 $(shasum -a 256 scripts/release.pub | awk '{print $1}')
META
sign_manifest() (
 cd "$1"
 find . -type f ! -name SHA256SUMS ! -name SHA256SUMS.sig | LC_ALL=C sort | while IFS= read -r file; do shasum -a 256 "$file"; done >SHA256SUMS
 openssl dgst -sha256 -sign "$private" -out SHA256SUMS.sig SHA256SUMS
 openssl dgst -sha256 -verify release.pub -signature SHA256SUMS.sig SHA256SUMS
 shasum -a 256 -c SHA256SUMS >/dev/null
)
# A separate, signed Mac-only distribution contains no iOS provisioning
# profiles, development settings, Git metadata or local pairing material.
kit="$stage/CodexMobile"
mkdir -p "$kit"/{dist,scripts}
cp deploy.sh macos/Install.command docs/INIT.md "$kit/"
cp scripts/{host.req,release.pub,pair-device.sh} "$kit/scripts/"
cp -R "$stage"/{macos-arm64,linux-amd64,linux-arm64,COMMIT,RELEASE,release.pub,qr.swift} "$kit/dist/"
sign_manifest "$kit/dist"
ditto -c -k --norsrc --keepParent "$kit" "$stage/CodexMobile-Mac.zip"
rm -rf "$kit"
# Personal device builds use an independent copy of the tracked iOS project.
git archive --format=zip --output="$stage/CodexMobile-iOS-source.zip" "$commit" ios
git archive --format=zip --prefix=CodexMobile-Source/ --output="$stage/CodexMobile-Source.zip" "$commit"
python3 scripts/check-share.py "$stage"/CodexMobile-{Mac,iOS-source,Source}.zip
sign_archive() {
  local archive="$1"
  openssl dgst -sha256 -sign "$private" -out "$archive.sig" "$archive"
  openssl dgst -sha256 -verify scripts/release.pub -signature "$archive.sig" "$archive"
}
for archive in "$stage"/CodexMobile-{Mac,iOS-source,Source}.zip; do
  sign_archive "$archive"
done
# Share only these six files. In particular, never copy the iOS device build or a host export.
setup="$stage/CodexMobile-Setup"
mkdir "$setup"
cp "$stage"/{INIT.md,release.pub,CodexMobile-{Mac,iOS-source}.zip{,.sig}} "$setup/"
ditto -c -k --norsrc --keepParent "$setup" "$setup.zip"
rm -rf "$setup"
sign_archive "$setup.zip"
sign_manifest "$stage"
if [[ -e dist ]]; then mv dist "$stage.previous"; fi
mv "$stage" dist
rm -rf "$stage.previous"
cat dist/RELEASE
grep -E '/(host|relay|CodexMobile|CodexMobile.ipa)$' dist/SHA256SUMS

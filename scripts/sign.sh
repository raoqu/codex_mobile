#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity=F819C0842C0FAC385565783C2CE60FB902D8F241
case "$1" in
 host)
    codesign --force --sign "$identity" --identifier cc.raoqu.codex-mobile.host --timestamp=none "$2"
    codesign --verify -R scripts/host.req "$2"
    codesign -d -r- "$2"
    ;;
 menu)
    codesign --force --sign "$identity" --timestamp=none "$2"
    codesign --verify --strict -R="identifier \"cc.raoqu.codex-mobile.menu\" and certificate leaf = H\"$identity\"" "$2"
    exit 0;;
 sim)
    for extension in Share Controls; do
      codesign --force --sign "$identity" --preserve-metadata=entitlements --timestamp=none "$2/PlugIns/$extension.appex"
    done
    codesign --force --sign "$identity" --preserve-metadata=entitlements --timestamp=none "$2";;
 device) ;;
 *) exit 2;;
esac
codesign --verify --strict --verbose=2 "$2"
if [[ "$1" != host ]]; then
 for extension in Share Controls; do
   codesign --verify --strict -R="identifier \"cc.raoqu.codex-mobile.$extension\" and certificate leaf = H\"$identity\"" "$2/PlugIns/$extension.appex"
 done
 codesign --verify -R="identifier \"cc.raoqu.codex-mobile\" and certificate leaf = H\"$identity\"" "$2"
fi

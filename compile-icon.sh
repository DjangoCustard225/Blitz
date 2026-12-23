#!/bin/sh
# Compiles AppIcon.icon into AppIcon.compiled, which gives the app its clear, tinted and dark
# icons. Needs a Mac with Xcode 26 or later; .github/workflows/compile-icon.yml runs it on one.
# The result is committed, so build.sh can use it anywhere. Run it again when the icon changes.
set -eu
cd "$(dirname "$0")"
out=AppIcon.compiled
rm -rf "$out"
mkdir "$out"
xcrun actool "$PWD/AppIcon.icon" \
    --compile "$PWD/$out" \
    --app-icon AppIcon \
    --platform iphoneos \
    --target-device iphone --target-device ipad \
    --minimum-deployment-target 26.0 \
    --bundle-identifier app.blitzsign.ios \
    --output-partial-info-plist "$PWD/$out/IconInfo.plist" \
    --output-format human-readable-text --warnings --errors
python3 icon.py stamp

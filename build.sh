#!/bin/sh
# Builds Blitz.ipa. The sources are copied to a neutral folder first, so no home folder or
# user name ends up in the binary. On macOS, Xcode's actool compiles AppIcon.icon into the
# adaptive clear and tinted icon; Linux builds fall back to the flat AppIcon.png.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=${BLITZ_BUILD_DIR:-/tmp/blitz-build}
mkdir -p "$work"
rm -rf "$work/Sources" "$work/AppIcon.icon" "$work/icon-assets"   # so deleted files do not linger
cp -a "$here/Sources" "$here/Vendor" "$here/Resources" "$here/Package.swift" "$here/xtool.yml" \
      "$here/Info.plist" "$here/AppIcon.png" "$here/AppIcon.icon" "$work/"

if [ "$(uname -s)" = Darwin ] && command -v xcrun >/dev/null 2>&1 && xcrun --find actool >/dev/null 2>&1; then
    (cd "$work" && xtool dev build -c release)

    mkdir -p "$work/icon-assets"
    xcrun actool "$work/AppIcon.icon" \
        --compile "$work/icon-assets" \
        --app-icon AppIcon \
        --platform iphoneos \
        --target-device iphone --target-device ipad \
        --minimum-deployment-target 26.0 \
        --bundle-identifier app.blitzsign.ios \
        --output-partial-info-plist "$work/IconInfo.plist" \
        --output-format human-readable-text --warnings --errors

    app="$work/xtool/Blitz.app"
    cp -R "$work/icon-assets"/. "$app/"
    python3 - "$app" "$work/IconInfo.plist" <<'PY'
import pathlib
import plistlib
import sys

app = pathlib.Path(sys.argv[1])
additions = plistlib.loads(pathlib.Path(sys.argv[2]).read_bytes())
info_path = app / "Info.plist"
info = plistlib.loads(info_path.read_bytes())
# The flat fallback would take precedence over the compiled appearances.
info.pop("CFBundleIconFile", None)
for key, value in additions.items():
    if key.startswith("CFBundleIcon"):
        info[key] = value
primary = info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {})
assert primary.get("CFBundleIconName") == "AppIcon", primary
assert (app / "Assets.car").is_file()
info_path.write_bytes(plistlib.dumps(info))
(app / "AppIcon.png").unlink(missing_ok=True)
PY

    (
        cd "$work/xtool"
        rm -rf Payload Blitz.ipa
        mkdir Payload
        cp -R Blitz.app Payload/Blitz.app
        zip -qry Blitz.ipa Payload
    )
else
    (cd "$work" && xtool dev build --ipa -c release)
fi

cp "$work/xtool/Blitz.ipa" "$here/Blitz.ipa"
echo "Built $here/Blitz.ipa"

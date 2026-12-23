#!/bin/sh
# Builds Blitz.ipa, with xtool on Linux or Xcode on a Mac. The sources are copied to a neutral
# folder first, so no home folder or user name ends up in the binary.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=${BLITZ_BUILD_DIR:-/tmp/blitz-build}
app="$work/xtool/Blitz.app"
mkdir -p "$work/docs"
rm -rf "$work/Sources"   # so deleted files do not linger
cp -a "$here/Sources" "$here/Vendor" "$here/Resources" "$here/Package.swift" "$here/xtool.yml" \
      "$here/Info.plist" "$here/AppIcon.png" "$work/"
cp "$here/docs/app-icon.png" "$work/docs/"

if [ "$(uname)" = Darwin ]; then
    # xtool hangs on GitHub's Macs. All it adds is this package, which makes the library an app.
    mkdir -p "$work/app/Sources/App"
    : > "$work/app/Sources/App/stub.c"
    cat > "$work/app/Package.swift" <<'END'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "App",
    platforms: [.iOS("26.0")],
    dependencies: [.package(name: "Blitz", path: "..")],
    targets: [.executableTarget(name: "App", dependencies: [.product(name: "Blitz", package: "Blitz")])]
)
END
    build() {
        # Not "xcrun swift", which would point the linker at the macOS SDK.
        "$(xcrun --find swift)" build --package-path "$work/app" -c release --triple arm64-apple-ios26.0 \
            --sdk "$(xcrun --sdk iphoneos --show-sdk-path)" "$@"
    }
    build
    python3 "$here/bundle.py" "$(build --show-bin-path)/App" "$app"
else
    (cd "$work" && xtool dev build -c release)
fi

# The clear, tinted and dark icons, compiled earlier on a Mac (see compile-icon.sh).
status=0
python3 "$here/icon.py" add "$app" || status=$?
case $status in
    0) ;;
    3) echo "warning: AppIcon.compiled is missing or older than AppIcon.icon, so this build has" >&2
       echo "         the flat icon. Run the \"Compile icon\" workflow and commit its result." >&2 ;;
    *) exit "$status" ;;
esac

cd "$work/xtool"
rm -rf Payload Blitz.ipa
mkdir Payload
cp -R Blitz.app Payload/
zip -qry Blitz.ipa Payload
rm -rf Payload
cp Blitz.ipa "$here/Blitz.ipa"
echo "Built $here/Blitz.ipa"

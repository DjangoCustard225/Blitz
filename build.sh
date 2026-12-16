#!/bin/sh
# Builds Blitz.ipa. The sources are copied to a neutral folder first, so no home folder or
# user name ends up in the binary.
set -e
here=$(cd "$(dirname "$0")" && pwd)
work=${BLITZ_BUILD_DIR:-/tmp/blitz-build}
mkdir -p "$work"
rm -rf "$work/Sources"   # so deleted files do not linger
cp -a "$here/Sources" "$here/Vendor" "$here/Resources" "$here/Package.swift" "$here/xtool.yml" \
      "$here/Info.plist" "$here/AppIcon.png" "$work/"
(cd "$work" && xtool dev build --ipa -c release)
cp "$work/xtool/Blitz.ipa" "$here/Blitz.ipa"
echo "Built $here/Blitz.ipa"

#!/bin/sh
# Builds Blitz.ipa. The sources are copied to a neutral folder first, so no home folder or
# user name ends up in the binary.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=${BLITZ_BUILD_DIR:-/tmp/blitz-build}
mkdir -p "$work"
rm -rf "$work/Sources"   # so deleted files do not linger
cp -a "$here/Sources" "$here/Vendor" "$here/Resources" "$here/Package.swift" "$here/xtool.yml" \
      "$here/Info.plist" "$here/AppIcon.png" "$work/"
(cd "$work" && xtool dev build -c release)

# The clear, tinted and dark icons, compiled earlier on a Mac (see compile-icon.sh).
status=0
python3 "$here/icon.py" add "$work/xtool/Blitz.app" || status=$?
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

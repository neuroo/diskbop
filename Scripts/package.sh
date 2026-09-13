#!/usr/bin/env bash
#
# package.sh -- wrap dist/DiskBop.app into a .zip and a .dmg for release.
#
# Run Scripts/build-app.sh first. Signing and notarisation are the caller's:
# this only packages what is already there.
#
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
source Scripts/version.sh
diskbop_parse_version "${DISKBOP_VERSION:-$(tr -d '[:space:]' < VERSION)}"

APP="dist/DiskBop.app"
[[ -d "$APP" ]] || { echo "no $APP -- run Scripts/build-app.sh first" >&2; exit 1; }

STAGE="dist/stage"
ZIP="dist/DiskBop-$MARKETING_VERSION.zip"
DMG="dist/DiskBop-$MARKETING_VERSION.dmg"

rm -rf "$STAGE" "$ZIP" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

echo "==> $ZIP"
# ditto keeps the signature and the resource forks; zip(1) does not.
ditto -c -k --keepParent --sequesterRsrc "$APP" "$ZIP"

echo "==> $DMG"
# The volume name is a fixed string with no version in it, so the window
# layout committed for it keeps working from one release to the next.
hdiutil create \
	-volname "DiskBop" \
	-srcfolder "$STAGE" \
	-ov -format UDZO \
	-quiet \
	"$DMG"

rm -rf "$STAGE"
for file in "$ZIP" "$DMG"; do
	printf '    %s  ' "$(basename "$file")"
	du -h "$file" | cut -f1
	shasum -a 256 "$file" | sed 's/^/    sha256 /'
done

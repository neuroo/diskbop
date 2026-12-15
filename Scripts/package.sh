#!/usr/bin/env bash
#
# package.sh -- wrap dist/DiskBop.app into a .zip and a .dmg for release.
#
# Use the same CODESIGN_IDENTITY as build-app.sh to sign the disk image.
# For distribution, run the notary script to staple the app before packaging.
#
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
source Scripts/version.sh
diskbop_parse_version "${DISKBOP_VERSION:-$(cat VERSION)}"

APP="dist/DiskBop.app"
[[ -d "$APP" ]] || { echo "no $APP -- run Scripts/build-app.sh first" >&2; exit 1; }

STAGE="$(mktemp -d dist/.package.XXXXXXXX)"
ZIP="dist/DiskBop-$MARKETING_VERSION.zip"
DMG="dist/DiskBop-$MARKETING_VERSION.dmg"

trap 'rm -rf "$STAGE"' EXIT
rm -f dist/SHA256SUMS "$ZIP" "$DMG"
ditto "$APP" "$STAGE/DiskBop.app"
ln -s /Applications "$STAGE/Applications"

echo "==> $ZIP"
# ditto keeps the signature and the resource forks; zip(1) does not.
ditto -c -k --keepParent --sequesterRsrc "$APP" "$ZIP"

echo "==> $DMG"
hdiutil create \
	-volname "DiskBop" \
	-srcfolder "$STAGE" \
	-ov -format UDZO \
	-quiet \
	"$DMG"

if [[ "${CODESIGN_IDENTITY:--}" != "-" ]]; then
	echo "==> Signing the disk image"
	codesign --force --sign "$CODESIGN_IDENTITY" --timestamp \
		--identifier info.neuroo.DiskBop.dmg "$DMG"
	codesign --verify --strict "$DMG"
fi

(cd dist && shasum -a 256 "${DMG#dist/}" "${ZIP#dist/}") > "$STAGE/checksums"
mv "$STAGE/checksums" dist/SHA256SUMS
for file in "$ZIP" "$DMG"; do
	printf '    %s  ' "$(basename "$file")"
	du -h "$file" | cut -f1
	shasum -a 256 "$file" | sed 's/^/    sha256 /'
done

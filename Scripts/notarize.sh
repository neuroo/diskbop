#!/usr/bin/env bash
# Run with "app" before packaging, then "dmg" on the signed disk image.
# A timed-out job resumes by the digest of the signed payload in dist/.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source Scripts/version.sh
source Scripts/distribution.sh
diskbop_parse_version "${DISKBOP_VERSION:-$(cat VERSION)}"

die() { echo "Notarization stopped. $*" >&2; exit 1; }
case "${1:-}" in
	app) TARGET=dist/DiskBop.app; PAYLOAD="$TARGET/Contents/MacOS/DiskBop" ;;
	dmg) TARGET="dist/DiskBop-$MARKETING_VERSION.dmg"; PAYLOAD="$TARGET" ;;
	*) die "Use app before packaging, or dmg after packaging." ;;
esac
ZIP="DiskBop-$MARKETING_VERSION.zip"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
	AUTH=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${ASC_KEY_PATH:-}" && -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]]; then
	[[ -f "$ASC_KEY_PATH" ]] || die "Cannot open the App Store Connect key."
	AUTH=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
elif [[ -n "${APPLE_ID:-}" && -n "${TEAM_ID:-}" && -n "${APP_PASSWORD:-}" ]]; then
	AUTH=(--apple-id "$APPLE_ID" --team-id "$TEAM_ID" --password "$APP_PASSWORD")
	DISKBOP_TEAM_ID="$TEAM_ID"
else
	die "Set NOTARY_PROFILE or configure App Store Connect authentication. See docs/releasing.md."
fi

if [[ "$1" == app ]]; then
	diskbop_check_app "$TARGET"
else
	[[ -f "dist/$ZIP" ]] || die "Run Scripts/package.sh first."
	diskbop_check_signature "$TARGET" info.neuroo.DiskBop.dmg
fi

WORK="$(mktemp -d dist/.notary.XXXXXXXX)"
trap 'rm -rf "$WORK"' EXIT
if ! xcrun stapler validate "$TARGET" >/dev/null 2>&1; then
	HASH="$(shasum -a 256 "$PAYLOAD" | cut -d ' ' -f1)"
	RECEIPT="dist/.notary-$1-$HASH.json"
	if [[ ! -s "$RECEIPT" ]]; then
		INPUT="$TARGET"
		if [[ "$1" == app ]]; then
			INPUT="$WORK/$ZIP"
			ditto -c -k --sequesterRsrc --keepParent "$TARGET" "$INPUT"
		fi
		echo "==> Submitting $TARGET to Apple"
		xcrun notarytool submit "$INPUT" "${AUTH[@]}" --no-wait --output-format json > "$WORK/submission.json"
		jq -e '.id | strings | length > 0' "$WORK/submission.json" >/dev/null || die "No submission ID."
		mv "$WORK/submission.json" "$RECEIPT"
	fi
	ID="$(jq -er '.id | strings | select(test("^[a-fA-F0-9-]{36}$"))' "$RECEIPT")"
	echo "==> Waiting for Apple submission $ID"
	xcrun notarytool wait "$ID" "${AUTH[@]}" --timeout 30m --output-format json > "$WORK/result.json" ||
		die "Check $ID with notarytool. Repeat this step to resume."
	STATUS="$(jq -er '.status' "$WORK/result.json")"
	[[ "$STATUS" == Accepted ]] || die "Apple returned $STATUS for $ID. Inspect the notarytool log before retrying."
	[[ "$(shasum -a 256 "$PAYLOAD" | cut -d ' ' -f1)" == "$HASH" ]] || die "The signed file changed."
	xcrun stapler staple "$TARGET"
fi
diskbop_check_ticket "$TARGET"

if [[ "$1" == dmg ]]; then
	# Stapling changes the disk image. Never ship the pre-stapling checksum.
	(cd dist && shasum -a 256 "${TARGET##*/}" "$ZIP") > "$WORK/checksums"
	mv "$WORK/checksums" dist/SHA256SUMS
fi

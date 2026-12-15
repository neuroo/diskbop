#!/usr/bin/env bash
#
# verify-release.sh -- check the artifacts before they are published.
#
# Run after Scripts/package.sh, and always before creating a GitHub release.
# A published release cannot be quietly repaired, so everything worth checking
# is checked here rather than after somebody downloads it.
#
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source Scripts/version.sh
source Scripts/distribution.sh
diskbop_parse_version "${DISKBOP_VERSION:-$(cat VERSION)}"

if [[ "${HAS_NOTARY:-false}" == true && "${HAS_SIGNING_CERT:-false}" != true ]]; then
	echo "Notarization requires Developer ID signing." >&2
	exit 1
fi

DIST="${DISKBOP_DIST:-dist}"
DMG="$DIST/DiskBop-$MARKETING_VERSION.dmg"
ZIP="$DIST/DiskBop-$MARKETING_VERSION.zip"
FAILURES=0

fail() { echo "    FAIL  $*" >&2; FAILURES=$((FAILURES + 1)); }
pass() { echo "    ok    $*"; }

echo "==> Artifacts"
for artifact in "$DMG" "$ZIP"; do
	if [[ ! -f "$artifact" ]]; then
		fail "$artifact is missing"
		continue
	fi
	# A truncated upload or a failed build leaves a plausible-looking but tiny
	# file behind.
	size=$(stat -f%z "$artifact")
	if (( size < 500000 )); then
		fail "$(basename "$artifact") is only $size bytes"
	else
		pass "$(basename "$artifact") ($((size / 1024)) KB)"
	fi
done
(( FAILURES == 0 )) || { echo "==> $FAILURES problem(s)" >&2; exit 1; }

echo "==> Checksums"
# Compare against exactly these two files. Never read arbitrary paths
# from a manifest supplied alongside a download.
if (cd "$DIST" && shasum -a 256 "${DMG##*/}" "${ZIP##*/}" | cmp -s - SHA256SUMS); then
	pass "SHA256SUMS matches the image and ZIP"
else
	fail "missing or stale SHA256SUMS"
	exit 1
fi

echo "==> Zip archive"
if unzip -tq "$ZIP" > /dev/null 2>&1; then
	pass "archive integrity"
else
	fail "$(basename "$ZIP") does not pass unzip -t"
fi
# Not a pipeline into grep -q: grep exits on the first match, unzip takes
# SIGPIPE, and pipefail then reports the whole check as failed.
ZIP_ENTRIES="$(unzip -Z1 "$ZIP" 2>/dev/null || true)"
for entry in "DiskBop.app/Contents/MacOS/DiskBop" "DiskBop.app/Contents/MacOS/DiskBopAgent"; do
	if grep -qxF "$entry" <<< "$ZIP_ENTRIES"; then
		pass "contains $(basename "$entry")"
	else
		fail "no $(basename "$entry") inside the archive"
	fi
done

# Hash the executable payloads of both packages without unpacking a ZIP
# into the checkout. The ZIP is independently produced from the source app.
check_zip_payload() {
	local bundle="$1" rel from_zip from_dmg
	for rel in Contents/MacOS/DiskBop Contents/MacOS/DiskBopAgent Contents/Info.plist; do
		from_zip="$(unzip -p "$ZIP" "DiskBop.app/$rel" | shasum -a 256 | cut -d ' ' -f1)"
		from_dmg="$(shasum -a 256 "$bundle/$rel" | cut -d ' ' -f1)"
		if [[ "$from_zip" == "$from_dmg" ]]; then
			pass "matching ZIP and DMG $rel"
		else
			fail "different ZIP and DMG $rel"
		fi
	done
}

echo "==> Disk image"
# Mounted on a private path, not /Volumes/DiskBop. If anything already owns
# that name -- a volume an earlier run failed to eject, a copy of the release
# open in Finder -- macOS mounts this one at "/Volumes/DiskBop 1" and every
# check below would quietly pass or fail against the wrong disk.
MOUNT_ROOT="$(mktemp -d)"
VOLUME="$MOUNT_ROOT/DiskBop"
IMAGE="$MOUNT_ROOT/preview.dmg"
mkdir -p "$VOLUME"
DEVICE=""
cleanup_mount() {
	if [[ -n "$DEVICE" ]] && ! hdiutil detach "$DEVICE" -quiet; then
		echo "Could not detach the test image mounted at $VOLUME" >&2
		exit 1
	fi
	[[ ! -d "$VOLUME" ]] || rmdir "$VOLUME"
	rm -rf "$MOUNT_ROOT/zip"
	rm -f "$MOUNT_ROOT/attach.plist" "$IMAGE"
	rmdir "$MOUNT_ROOT"
}
trap cleanup_mount EXIT
# An independently named copy gives this check its own attachment even
# when the distribution image has already been opened in Finder.
cp "$DMG" "$IMAGE"
cmp -s "$DMG" "$IMAGE"
hdiutil verify "$IMAGE" -quiet
hdiutil attach "$IMAGE" -readonly -nobrowse -mountpoint "$VOLUME" -plist > "$MOUNT_ROOT/attach.plist"
# The order of APFS partitions in the plist varies by macOS release.
# Use the private mount point instead of guessing a device by position.
DEVICE="$VOLUME"

APP="$VOLUME/DiskBop.app"
if [[ -d "$APP" ]]; then
	pass "contains DiskBop.app"
else
	fail "no DiskBop.app"
fi
if [[ "$(readlink "$VOLUME/Applications" || true)" == "/Applications" ]]; then
	pass "Applications alias points at /Applications"
else
	fail "Applications alias is wrong or missing"
fi

echo "==> App"
check_zip_payload "$APP"
if [[ "${HAS_SIGNING_CERT:-false}" == true ]]; then
	# Check the actual two copies, including the signatures and tickets
	# reconstructed from the ZIP. A local build folder is never a substitute.
	echo "==> Developer ID"
	mkdir "$MOUNT_ROOT/zip"
	ditto -x -k "$ZIP" "$MOUNT_ROOT/zip"
	ZIP_APP="$MOUNT_ROOT/zip/DiskBop.app"
	diskbop_check_app "$APP"
	diskbop_check_app "$ZIP_APP"
	diskbop_check_signature "$DMG" info.neuroo.DiskBop.dmg
	diff -qr "$APP" "$ZIP_APP"
	pass "identical app contents in both downloads"
	if [[ "${HAS_NOTARY:-false}" == true ]]; then
		echo "==> Apple tickets and Gatekeeper"
		diskbop_check_ticket "$APP"
		diskbop_check_ticket "$ZIP_APP"
		diskbop_check_ticket "$DMG"
	fi
fi
if codesign --verify --deep --strict "$APP" 2>/dev/null; then
	pass "signature valid"
else
	fail "signature invalid"
fi

# Each reader falls back to a placeholder rather than being allowed to abort
# the run under set -e: a damaged bundle should come out as a FAIL line and a
# closing count, not a bare tool error two thirds of the way down.
PLIST="$APP/Contents/Info.plist"
SHIPPED=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST" 2>/dev/null || echo "unreadable")
if [[ "$SHIPPED" == "$MARKETING_VERSION" ]]; then
	pass "version $SHIPPED"
else
	fail "bundle says $SHIPPED, expected $MARKETING_VERSION"
fi

BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST" 2>/dev/null || echo "unreadable")
if [[ "$BUILD" == "$BUILD_NUMBER" ]]; then
	pass "build $BUILD"
else
	fail "bundle build is $BUILD, expected $BUILD_NUMBER"
fi

for binary in "$APP/Contents/MacOS/DiskBop" "$APP/Contents/MacOS/DiskBopAgent"; do
	name=$(basename "$binary")
	if [[ ! -x "$binary" ]]; then
		fail "$name is missing or not executable"
		continue
	fi
	ARCHS=$(lipo -archs "$binary" 2>/dev/null || echo "unreadable")
	if [[ "$ARCHS" == "arm64" ]]; then
		pass "$name is arm64"
	else
		fail "$name architectures are '$ARCHS'"
	fi

	# The one claim in the README a machine can check, checked on the thing
	# people actually download rather than on a build directory.
	LINKS="$(otool -L "$binary")"
	if grep -Ei 'CFNetwork|Network\.framework|libcurl' <<< "$LINKS" >/dev/null; then
		fail "$name links a networking library"
	else
		pass "$name links no networking library"
	fi
done

if [[ -f "$APP/Contents/Resources/Assets.car" ]]; then
	pass "asset catalog compiled"
else
	fail "no Assets.car"
fi
if [[ -f "$APP/Contents/Resources/AppIcon.icns" ]]; then
	pass "icon present"
else
	fail "no AppIcon.icns"
fi

# The agent is registered by the name of this file. A rename on one side
# without the other leaves "Keep indexing while DiskBop is closed" doing
# nothing at all, with no error anywhere.
AGENT_PLIST="$APP/Contents/Library/LaunchAgents/com.neuroo.diskbop.agent.plist"
if [[ -f "$AGENT_PLIST" ]]; then
	pass "agent job present"
	PROGRAM=$(/usr/libexec/PlistBuddy -c "Print :BundleProgram" "$AGENT_PLIST" 2>/dev/null || echo "missing")
	if [[ "$PROGRAM" == "Contents/MacOS/DiskBopAgent" ]]; then
		pass "agent job points at the agent"
	else
		fail "agent BundleProgram is '$PROGRAM'"
	fi
else
	fail "no LaunchAgent job for the background agent"
fi

# Check the actual signed payloads in the mounted image. A missing
# entitlement or a failed extraction is a release error.
EXPECTED=$'com.apple.security.app-sandbox\ncom.apple.security.files.bookmarks.app-scope\ncom.apple.security.files.user-selected.read-write'
for binary in "$APP" "$APP/Contents/MacOS/DiskBopAgent"; do
	name=$(basename "$binary")
	XML="$(codesign -d --entitlements - --xml "$binary" 2>/dev/null || true)"
	KEYS="$(printf '%s' "$XML" | plutil -convert xml1 -o - - 2>/dev/null \
		| grep -oE '<key>com\.apple\.security\.[^<]+</key>' | sed 's/<[^>]*>//g' | sort || true)"
	if [[ "$KEYS" != "$EXPECTED" ]]; then
		fail "$name has missing or unexpected sandbox entitlements"
		continue
	fi
	while IFS= read -r key; do
		enabled="$(printf '%s' "$XML" | plutil -convert xml1 -o - - | awk -v key="$key" '
			index($0, "<key>" key "</key>") { getline; if (index($0, "<true/>")) print "true" }
		')"
		if [[ "$enabled" == true ]]; then
			pass "$name $key"
		else
			fail "$name disabled $key"
		fi
	done <<< "$EXPECTED"
done

echo
if (( FAILURES > 0 )); then
	echo "==> $FAILURES problem(s); do not publish" >&2
	exit 1
fi
echo "==> Verified DiskBop $MARKETING_VERSION"

#!/usr/bin/env bash
#
# build-app.sh -- assemble DiskBop.app from the SwiftPM build product.
#
# There is no .xcodeproj: the package builds a plain executable and this script
# wraps it in a bundle. That keeps the repository readable and the CI job short.
#
# Usage:
#   Scripts/build-app.sh [--debug] [--arch <arm64|x86_64|universal>] [--sign <identity>]
#
# Environment:
#   DISKBOP_BUNDLE_ID   bundle identifier   (default info.neuroo.DiskBop)
#   DISKBOP_VERSION     marketing version   (default: contents of VERSION)
#   CODESIGN_IDENTITY   signing identity    (default "-", ad-hoc)
#   DISKBOP_SANDBOX     1 to sign with the sandbox entitlements (default: on
#                       for a real identity, off for ad-hoc)
#
# The sandbox is where DiskBop is meant to live, and it changes behaviour: the
# folder picker becomes the only way in, and settings move into the container.
# An ad-hoc build leaves it off by default so a source build behaves the same
# way twice, and a signed build turns it on.
#
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$PWD"

CONFIGURATION="release"
ARCHITECTURE="arm64"
IDENTITY="${CODESIGN_IDENTITY:--}"

while [[ $# -gt 0 ]]; do
	case "$1" in
		--debug) CONFIGURATION="debug"; shift ;;
		--release) CONFIGURATION="release"; shift ;;
		--arch) ARCHITECTURE="$2"; shift 2 ;;
		--sign) IDENTITY="$2"; shift 2 ;;
		*) echo "unknown option: $1" >&2; exit 2 ;;
	esac
done

BUNDLE_ID="${DISKBOP_BUNDLE_ID:-info.neuroo.DiskBop}"
source Scripts/version.sh
diskbop_parse_version "${DISKBOP_VERSION:-$(tr -d '[:space:]' < VERSION)}"
VERSION="$MARKETING_VERSION"
COPYRIGHT="Copyright © $(date +%Y) Romain Gaucher. MIT licensed."
DEPLOYMENT_TARGET="14.0"

if [[ -z "${DISKBOP_SANDBOX:-}" ]]; then
	[[ "$IDENTITY" == "-" ]] && DISKBOP_SANDBOX=0 || DISKBOP_SANDBOX=1
fi

DIST="$ROOT/dist"
APP="$DIST/DiskBop.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
LAUNCH_AGENTS="$CONTENTS/Library/LaunchAgents"
AGENT_LABEL="com.neuroo.diskbop.agent"

echo "==> Building DiskBop $VERSION (build $BUILD_NUMBER) [$CONFIGURATION, $ARCHITECTURE]"

# ---------------------------------------------------------------- executable

SWIFT_FLAGS=(--configuration "$CONFIGURATION" --disable-sandbox)
case "$ARCHITECTURE" in
	universal) SWIFT_FLAGS+=(--arch arm64 --arch x86_64) ;;
	arm64|x86_64) SWIFT_FLAGS+=(--arch "$ARCHITECTURE") ;;
	*) echo "unknown architecture: $ARCHITECTURE" >&2; exit 2 ;;
esac

swift build "${SWIFT_FLAGS[@]}" --product DiskBop
swift build "${SWIFT_FLAGS[@]}" --product DiskBopAgent
BIN_PATH="$(swift build "${SWIFT_FLAGS[@]}" --product DiskBop --show-bin-path)"
BINARY="$BIN_PATH/DiskBop"
AGENT_BINARY="$BIN_PATH/DiskBopAgent"
[[ -x "$BINARY" ]] || { echo "no executable at $BINARY" >&2; exit 1; }
[[ -x "$AGENT_BINARY" ]] || { echo "no executable at $AGENT_BINARY" >&2; exit 1; }

# -------------------------------------------------------------------- bundle

rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES" "$LAUNCH_AGENTS"
cp "$BINARY" "$MACOS/DiskBop"
# The background agent travels inside the app: SMAppService registers the
# plist from Contents/Library/LaunchAgents, and the program it names is this
# binary, so the agent is the same signed code covered by the same sandbox.
cp "$AGENT_BINARY" "$MACOS/DiskBopAgent"

echo "==> Writing the agent's launchd plist"
cp App/DiskBopAgent.plist "$LAUNCH_AGENTS/$AGENT_LABEL.plist"
AGENT_PLIST="$LAUNCH_AGENTS/$AGENT_LABEL.plist"
/usr/libexec/PlistBuddy \
	-c "Set :AssociatedBundleIdentifiers:0 $BUNDLE_ID" \
	"$AGENT_PLIST" > /dev/null
# launchd is not inside the sandbox, so it has to be told where the sandbox
# put DiskBop's Application Support folder. Pointing it at the unsandboxed
# path would watch a folder nothing ever writes to, and the agent would never
# be started again after it stopped.
if [[ "$DISKBOP_SANDBOX" == "1" ]]; then
	/usr/libexec/PlistBuddy \
		-c "Set :WatchPaths:0 ~/Library/Containers/$BUNDLE_ID/Data/Library/Application Support/DiskBop" \
		"$AGENT_PLIST" > /dev/null
fi
plutil -lint "$AGENT_PLIST" > /dev/null

echo "==> Compiling asset catalog"
xcrun actool App/Assets.xcassets \
	--compile "$RESOURCES" \
	--platform macosx \
	--minimum-deployment-target "$DEPLOYMENT_TARGET" \
	--output-partial-info-plist "$DIST/assets-partial.plist" \
	--output-format human-readable-text \
	> /dev/null

echo "==> Building icon"
iconutil --convert icns App/AppIcon.iconset --output "$RESOURCES/AppIcon.icns"

echo "==> Writing Info.plist"
cp App/Info.plist "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy \
	-c "Set :CFBundleIdentifier $BUNDLE_ID" \
	-c "Set :CFBundleShortVersionString $VERSION" \
	-c "Set :CFBundleVersion $BUILD_NUMBER" \
	-c "Set :NSHumanReadableCopyright $COPYRIGHT" \
	"$CONTENTS/Info.plist" > /dev/null
plutil -lint "$CONTENTS/Info.plist" > /dev/null

printf 'APPL????' > "$CONTENTS/PkgInfo"

# --------------------------------------------------------------------- sign

echo "==> Signing with identity: $IDENTITY"
SIGN_FLAGS=(--force --identifier "$BUNDLE_ID")
if [[ "$DISKBOP_SANDBOX" == "1" ]]; then
	SIGN_FLAGS+=(--entitlements "$ROOT/App/DiskBop.entitlements")
	echo "    sandbox entitlements included"
fi
# A Developer ID identity gets the hardened runtime and a secure timestamp so
# the result can be notarised. Ad-hoc ("-") supports neither.
if [[ "$IDENTITY" != "-" ]]; then
	SIGN_FLAGS+=(--options runtime --timestamp)
fi
# Inside out: a nested Mach-O that the outer signature merely seals is not
# itself signed, which fails notarisation and, with the hardened runtime on,
# refuses to launch. The agent gets the same entitlements as the app, so it
# runs in the same sandbox and sees the same container.
codesign "${SIGN_FLAGS[@]}" --sign "$IDENTITY" "$MACOS/DiskBopAgent"
codesign "${SIGN_FLAGS[@]}" --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP" 2>&1 | sed 's/^/    /'

# An entitlement that did not make it into the signature is a silent failure:
# the app launches and reads whatever it likes, which is not what was shipped.
if [[ "$DISKBOP_SANDBOX" == "1" ]]; then
	if codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "app-sandbox"; then
		echo "    sandbox entitlement present"
	else
		echo "the sandbox entitlement is not in the signature" >&2
		exit 1
	fi
fi

rm -f "$DIST/assets-partial.plist"

echo "==> Built $APP"
lipo -archs "$MACOS/DiskBop" | sed 's/^/    architectures: /'
du -sh "$APP" | sed 's/^/    size: /'

# The one claim in the README a machine can check, and it has to hold for both
# binaries: the agent runs when nobody is looking, so "it cannot open a
# connection" is the claim that matters most about it.
for check in "$MACOS/DiskBop" "$MACOS/DiskBopAgent"; do
	if otool -L "$check" | grep -Eiq 'CFNetwork|Network\.framework|libcurl'; then
		echo "$(basename "$check") links a networking library" >&2
		exit 1
	fi
done
echo "    no networking libraries linked"

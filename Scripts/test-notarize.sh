#!/usr/bin/env bash
# Run only against disposable fixtures and mock Apple tools, including in CI.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/mock" "$ROOT/Scripts" "$ROOT/dist/DiskBop.app/Contents/MacOS"
cp Scripts/{distribution,version,notarize}.sh "$ROOT/Scripts/"
cd "$ROOT"
echo 2026.12.15 > VERSION
echo app > dist/DiskBop.app/Contents/MacOS/DiskBop
echo agent > dist/DiskBop.app/Contents/MacOS/DiskBopAgent
echo image > dist/DiskBop-2026.12.15.dmg
echo archive > dist/DiskBop-2026.12.15.zip
cat > mock/codesign <<'SIGN'
#!/bin/bash
set -eu
[[ "$1" == -d ]] || { [[ "$1" == --verify && "${INVALID_SIGNATURE:-0}" == 0 ]]; exit; }
id=info.neuroo.DiskBop
team=ABCDE12345
case "$3" in
	*.dmg) id="$id.dmg" ;;
	*Agent) team="${AGENT_TEAM:-$team}" ;;
esac
echo "Identifier=$id"
echo "TeamIdentifier=$team"
if [[ "${UNTIMED:-0}" == 0 ]]; then echo "Timestamp=Today"; fi
if [[ "${NO_RUNTIME:-0}" == 0 ]]; then echo "CodeDirectory v=20500 flags=0x10000(runtime)"; fi
SIGN
cat > mock/xcrun <<'APPLE'
#!/bin/bash
set -eu
case "$1 $2" in
	"stapler validate") [[ -f "$3.ticket" ]] ;;
	"stapler staple")
		echo "staple $3" >> actions
		touch "$3.ticket"
		if [[ "$3" == *.dmg ]]; then echo ticket >> "$3"; fi ;;
	"notarytool submit")
		[[ -s "$3" && "$4" == --keychain-profile && "$5" == fixture ]]
		echo submit >> actions
		[[ "${FORBIDDEN:-0}" == 0 ]] || exit 1
		echo '{"id":"12345678-90ab-cdef-1234-567890abcdef"}' ;;
	"notarytool wait")
		[[ "$3" == 12345678-90ab-cdef-1234-567890abcdef ]]
		echo wait >> actions
		[[ "${TIMEOUT:-0}" == 0 ]] || exit 1
		if [[ "${CHANGE:-0}" == 1 ]]; then echo changed >> dist/DiskBop-2026.12.15.dmg; fi
		echo "{\"status\":\"${STATUS:-Accepted}\"}" ;;
	*) exit 12 ;;
esac
APPLE
cat > mock/spctl <<'ASSESS'
#!/bin/bash
set -eu
[[ "$1" == --assess && "$2" == --type ]]
case "$3" in
	execute) [[ "$5" == *.app ]] ;;
	open) [[ "$4" == --context && "$5" == context:primary-signature && "$7" == *.dmg ]] ;;
	*) exit 13 ;;
esac
echo "assess $3" >> actions
[[ "${REJECT:-0}" == 0 ]]
ASSESS
chmod +x mock/{xcrun,codesign,spctl}
export PATH="$ROOT/mock:$PATH"
for name in xcrun codesign spctl; do [[ "$(command -v "$name")" == "$ROOT/mock/$name" ]]; done
unset NOTARY_PROFILE ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID APPLE_ID TEAM_ID APP_PASSWORD DISKBOP_TEAM_ID DISKBOP_VERSION
refuse() {
	if bash Scripts/notarize.sh "$1" > output 2>&1; then
		echo "Accepted invalid $1 notarization" >&2
		exit 1
	fi
}
: > actions
refuse app
export NOTARY_PROFILE=fixture
INVALID_SIGNATURE=1 refuse app
NO_RUNTIME=1 refuse app
UNTIMED=1 refuse dmg
AGENT_TEAM=OTHER12345 refuse app
[[ ! -s actions ]]
FORBIDDEN=1 refuse app
[[ "$(cat actions)" == submit ]]
: > actions
TIMEOUT=1 refuse app
STATUS=Invalid refuse app
[[ "$(grep -c '^submit$' actions)" == 1 && "$(grep -c '^wait$' actions)" == 2 ]]
if grep -q '^staple' actions; then exit 1; fi
bash Scripts/notarize.sh app > output
REJECT=1 refuse app
bash Scripts/notarize.sh app > output
[[ "$(grep -c '^submit$' actions)" == 1 && "$(grep -c '^staple' actions)" == 1 ]]
grep -qx 'assess execute' actions
CHANGE=1 refuse dmg
[[ ! -e dist/SHA256SUMS && ! -e dist/DiskBop-2026.12.15.dmg.ticket ]]
bash Scripts/notarize.sh dmg > output
grep -qx 'assess open' actions
(cd dist && shasum -a 256 -c SHA256SUMS >/dev/null)
[[ "$(grep -c '^submit$' actions)" == 3 && "$(grep -c '^staple' actions)" == 2 ]]
echo "Notarization checks passed."

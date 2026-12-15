#!/usr/bin/env bash
#
# bump-version.sh -- set VERSION to today's date.
#
# Versions are CalVer: 2026.09.11. Running this twice in one day bumps the
# release counter instead, giving 2026.09.11.2.
#
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source Scripts/version.sh

TODAY="$(date +%Y.%m.%d)"
CURRENT="$(cat VERSION)"
diskbop_parse_version "$CURRENT"
PREVIOUS="$BUILD_NUMBER"

if [[ "$CURRENT" == "$TODAY" ]]; then
	NEXT="$TODAY.2"
elif [[ "$CURRENT" == "$TODAY."* ]]; then
	NEXT="$TODAY.$(( ${CURRENT##*.} + 1 ))"
else
	NEXT="$TODAY"
fi

diskbop_parse_version "$NEXT"
if (( BUILD_NUMBER <= PREVIOUS )); then
	echo "The next build must be newer than $CURRENT." >&2
	exit 1
fi
echo "$NEXT" > VERSION

echo "$CURRENT -> $NEXT (CFBundleVersion $BUILD_NUMBER)"
echo
echo "Commit VERSION and the changes for $NEXT, then push the branch for CI."
echo "Run the Release workflow with version $NEXT to prepare a draft."

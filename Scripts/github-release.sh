#!/usr/bin/env bash
# Use a single draft for each version, and publish only verified tag builds.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source Scripts/version.sh
diskbop_parse_version "$(cat VERSION)"

die() { echo "Release stopped. $*" >&2; exit 1; }
MODE="${1:---check}"
case "$MODE" in
	--check|--draft|--publish) ;;
	*) die "Expected --check, --draft or --publish." ;;
esac
REPO="${GITHUB_REPOSITORY:-neuroo/diskbop}"
SHA="$(git rev-parse HEAD)"
TAG="v$MARKETING_VERSION"
DIST="${DISKBOP_DIST:-dist}"
FILES=("DiskBop-$MARKETING_VERSION.dmg" "DiskBop-$MARKETING_VERSION.zip" SHA256SUMS)
[[ "$SHA" == "${GITHUB_SHA:-$SHA}" ]] || die "Checkout and workflow commit differ."
[[ -z "${DISKBOP_VERSION:-}" || "$DISKBOP_VERSION" == "$MARKETING_VERSION" ]] || die "Wrong VERSION."
TRACKED="$(git status --porcelain --untracked-files=no)"
[[ -z "$TRACKED" ]] || die "Tracked files changed after checkout."
[[ "$REPO" =~ ^[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+$ ]] || die "Invalid repository."
if [[ "${DISKBOP_PRIVATE_ONLY:-}" == 1 ]]; then
	[[ "$(gh api "repos/$REPO" --jq .private)" == true ]] || die "Expected a private repository."
	[[ "$MODE" != --publish ]] || die "Private previews cannot be published."
fi
[[ "$(gh api "repos/$REPO/commits/$SHA" --jq .sha)" == "$SHA" ]] || die "Push the commit first."

# A missing tag is normal for a draft. An API error is never a missing tag.
REF="$(gh api "repos/$REPO/git/matching-refs/tags/$TAG" |
	jq -r --arg ref "refs/tags/$TAG" '.[] | select(.ref == $ref) | .ref')"
if [[ -n "$REF" ]]; then
	[[ "$(gh api "repos/$REPO/commits/$TAG" --jq .sha)" == "$SHA" ]] || die "$TAG points elsewhere."
fi
SIGNING=adhoc
if [[ "${HAS_SIGNING_CERT:-}" == true ]]; then SIGNING=developer-id; fi
if [[ "${HAS_NOTARY:-}" == true ]]; then
	[[ "$SIGNING" == developer-id ]] || die "Notarization requires Developer ID."
	SIGNING=notarized
fi
if [[ "$MODE" == --publish ]]; then
	[[ "$SIGNING" == notarized && "$REF" == "refs/tags/$TAG" &&
		"${GITHUB_EVENT_NAME:-}" == push && "${GITHUB_REF:-}" == "$REF" ]] ||
		die "Publication requires the matching signed and notarized tag build."
fi

# Draft releases are absent from GitHub's release-by-tag endpoint. Include
# all pages so an older version cannot accidentally acquire a second draft.
MATCH="$(gh api --paginate --slurp "repos/$REPO/releases?per_page=100" |
	jq -ce --arg tag "$TAG" '[.[][] | select(.tag_name == $tag)] |
		if length > 1 then error("Multiple releases for this version") else .[0] // {} end')"
ID="$(jq -r '.id // empty' <<< "$MATCH")"
if [[ -n "$ID" ]]; then
	jq -e '.draft == true and .prerelease == true' <<< "$MATCH" >/dev/null ||
		die "$TAG already has a published release or a non-preview draft."
	jq -e --arg dmg "${FILES[0]}" --arg zip "${FILES[1]}" \
		'all(.assets[]; .name == $dmg or .name == $zip or .name == "SHA256SUMS")' \
		<<< "$MATCH" >/dev/null || die "The draft has additional assets. Review it before replacing files."
	# Manual workflows often have no access to the release certificate.
	# Keep them from overwriting a signed preview with an ad hoc build.
	BODY="$(jq -r '.body // ""' <<< "$MATCH")"
	if [[ "$SIGNING" != notarized && ( "$BODY" == *'<!-- diskbop:notarized -->'* ||
		"$BODY" == *'signed with a Developer ID and notarized by Apple'* ) ]]; then
		die "This draft is already notarized."
	fi
	if [[ "$SIGNING" == adhoc && "$BODY" == *'<!-- diskbop:developer-id -->'* ]]; then
		die "This draft already has a Developer ID signature."
	fi
fi

# Verify exactly the files that will be uploaded. The manifest uses basenames.
(cd "$DIST" && shasum -a 256 "${FILES[0]}" "${FILES[1]}" | cmp - SHA256SUMS) || die "Stale package."
WORK="$(mktemp -d)"
trap 'rm -f "$WORK/notes.md"; rmdir "$WORK"' EXIT
NOTES="$WORK/notes.md"
{
	echo "DiskBop $MARKETING_VERSION (build $BUILD_NUMBER) for Apple silicon, macOS 14 or later."
	echo
	if [[ -f "docs/releases/$MARKETING_VERSION.md" ]]; then
		cat "docs/releases/$MARKETING_VERSION.md"
		echo
	fi
	echo "### Installation"
	echo
	echo "The DMG and ZIP contain the same sandboxed app and login helper."
	echo "<!-- diskbop:$SIGNING -->"
	if [[ "$SIGNING" == notarized ]]; then
		echo "The app and disk image are signed with Developer ID and notarized by Apple."
		echo "Open the DMG and drag DiskBop to Applications, or unzip the ZIP and move the app there."
	elif [[ "$SIGNING" == developer-id ]]; then
		echo "The app, helper and disk image have timestamped Developer ID signatures."
		echo "**This preview has not been notarized by Apple.** macOS may block the download."
	else
		echo "This test build has no Apple notarization. macOS may block the download."
		echo "For local testing, build this revision with \`Scripts/build-app.sh\` and open \`dist/DiskBop.app\`."
	fi
	echo
	echo "Built from [$SHA](https://github.com/$REPO/commit/$SHA)."
	echo
	echo "### SHA-256 checksums"
	echo
	echo "Download both files and \`SHA256SUMS\` into the same folder and run \`shasum -a 256 -c SHA256SUMS\`."
	echo
	echo '```'
	cat "$DIST/SHA256SUMS"
	echo '```'
} > "$NOTES"

if [[ "$MODE" == --check ]]; then
	echo "Checked $REPO $TAG at $SHA. Existing draft ID ${ID:-none}. No changes made."
	cat "$NOTES"
	exit 0
fi

Scripts/verify-release.sh
release() { gh release "$@" --repo "$REPO"; }
TITLE="DiskBop $MARKETING_VERSION"
META=(--draft --prerelease --target "$SHA" --title "$TITLE preview" --notes-file "$NOTES")
ASSETS=("$DIST/${FILES[0]}" "$DIST/${FILES[1]}" "$DIST/SHA256SUMS")
if [[ -z "$ID" ]]; then
	release create "$TAG" "${META[@]}" "${ASSETS[@]}"
else
	# Recheck by ID before replacing only these three assets on the draft.
	gh api "repos/$REPO/releases/$ID" |
		jq -e --arg tag "$TAG" --argjson before "$MATCH" \
			'.draft and .prerelease and .tag_name == $tag and .updated_at == $before.updated_at
			and .body == $before.body and .target_commitish == $before.target_commitish
			and .assets == $before.assets' >/dev/null ||
		die "The draft changed."
	release upload "$TAG" --clobber "${ASSETS[@]}"
	release edit "$TAG" "${META[@]}"
fi

DRAFT="$(release view "$TAG" --json isDraft,isPrerelease,targetCommitish,assets,url)"
jq -e --arg sha "$SHA" \
	'.isDraft and .isPrerelease and .targetCommitish == $sha and (.assets | length) == 3' \
	<<< "$DRAFT" >/dev/null || die "Unexpected release metadata."
for file in "${FILES[@]}"; do
	hash="$(shasum -a 256 "$DIST/$file" | cut -d ' ' -f1)"
	jq -e --arg name "$file" --arg digest "sha256:$hash" \
		'any(.assets[]; .name == $name and .state == "uploaded" and .digest == $digest)' \
		<<< "$DRAFT" >/dev/null || die "Digest mismatch for $file."
	echo "Verified $file"
done
if [[ "$MODE" == --publish ]]; then
	release edit "$TAG" --verify-tag --title "$TITLE" --prerelease=false --draft=false
else
	jq -r .url <<< "$DRAFT"
fi

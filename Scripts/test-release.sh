#!/usr/bin/env bash
# Exercise release decisions offline. Every command that can contact GitHub
# or publish a release is replaced inside this temporary directory.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source Scripts/version.sh
bash Scripts/test-notarize.sh
diskbop_parse_version 2024.02.29
[[ "$BUILD_NUMBER" == 2024022901 ]]
diskbop_parse_version 2024.02.29.2
[[ "$BUILD_NUMBER" == 2024022902 ]]
diskbop_parse_version 2024.02.29.99
[[ "$BUILD_NUMBER" == 2024022999 ]]
for value in 2026.02.29 2026.06.31 2026.12.15.1 2026.12.15.0 2026.12.15.100 \
	2026.12.15.02 2026.9.1 2026.12.15. $'2026.12.15\nnext=1'; do
	if diskbop_parse_version "$value" 2>/dev/null; then echo "Accepted $value" >&2; exit 1; fi
done

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
mkdir "$ROOT/Scripts" "$ROOT/dist" "$ROOT/mock"
cp Scripts/github-release.sh Scripts/version.sh "$ROOT/Scripts"
cd "$ROOT"
echo 2026.12.15 > VERSION
echo image > dist/DiskBop-2026.12.15.dmg
echo archive > dist/DiskBop-2026.12.15.zip
(cd dist && shasum -a 256 ./*.dmg ./*.zip | sed 's@  \./@  @' > SHA256SUMS)
cat > Scripts/verify-release.sh <<'VERIFY'
#!/bin/bash
[[ "${BAD_PACKAGE:-0}" == 0 ]] || exit 1
echo "verify $HAS_SIGNING_CERT $HAS_NOTARY" >> actions
VERIFY
cat > mock/git <<'GIT'
#!/bin/bash
case "$1" in
	rev-parse) echo test-commit ;;
	status) exit 0 ;;
	*) exit 12 ;;
esac
GIT
cat > mock/gh <<'GH'
#!/bin/bash
set -euo pipefail
case "$*" in
	"api repos/example/test/commits/test-commit --jq .sha") echo test-commit ;;
	"api repos/example/test/commits/v2026.12.15 --jq .sha") echo "$TAG_SHA" ;;
	"api repos/example/test/git/matching-refs/tags/v2026.12.15")
		if [[ -n "$TAG_SHA" ]]; then echo '[{"ref":"refs/tags/v2026.12.15"}]'; else echo '[]'; fi ;;
	"api --paginate --slurp repos/example/test/releases?per_page=100") echo "$STATE" ;;
	"api repos/example/test/releases/12") jq -c '.[0][0]' <<< "${CURRENT_STATE:-$STATE}" ;;
	"release create "*|"release edit "*|"release upload "*) echo "$*" >> actions ;;
	"release view "*)
		jq -n --argjson assets "$MOCK_ASSETS" '{
			isDraft:true, isPrerelease:true, targetCommitish:"test-commit", assets:$assets, url:"ok"
		}' ;;
	*) echo "Unexpected command $*" >&2; exit 13 ;;
esac
GH
chmod +x Scripts/verify-release.sh mock/gh mock/git
export PATH="$ROOT/mock:$PATH"
[[ "$(command -v gh)" == "$ROOT/mock/gh" && "$(command -v git)" == "$ROOT/mock/git" ]]
unset GH_TOKEN GITHUB_TOKEN DISKBOP_VERSION DISKBOP_DIST DISKBOP_PRIVATE_ONLY
export GITHUB_REPOSITORY=example/test GITHUB_SHA=test-commit GITHUB_EVENT_NAME=workflow_dispatch
export GITHUB_REF=refs/heads/main HAS_SIGNING_CERT=false HAS_NOTARY=false
export TAG_SHA="" STATE='[[]]'
MOCK_ASSETS="$(cd dist && shasum -a 256 DiskBop-* SHA256SUMS |
	jq -Rsc 'split("\n") | map(select(length>0) | split("  ") | {name:.[1], state:"uploaded", digest:("sha256:"+.[0])})')"
export MOCK_ASSETS
: > actions
Scripts/github-release.sh --check > notes
grep -q 'build 2026121501' notes
grep -q 'This test build has no Apple notarization' notes
[[ ! -s actions ]]
Scripts/github-release.sh --draft > output
grep -q '^release create v2026.12.15 --draft --prerelease --target test-commit' actions
export STATE='[[{"tag_name":"v2026.12.15","id":12,"draft":true,"prerelease":true,"assets":[]}]]'
: > actions
Scripts/github-release.sh --draft > output
grep -q '^release upload v2026.12.15 --clobber' actions
grep -q '^release edit v2026.12.15 --draft --prerelease --target test-commit' actions
if grep -q 'draft=false' actions; then exit 1; fi

reject() {
	: > actions
	if Scripts/github-release.sh "$1" > output 2>&1 || [[ -s actions ]]; then
		echo "Expected refusal before modifying a release." >&2
		exit 1
	fi
}
reject --publish
HAS_NOTARY=true reject --draft
BAD_PACKAGE=1 HAS_SIGNING_CERT=true HAS_NOTARY=true reject --draft
HAS_SIGNING_CERT=true Scripts/github-release.sh --check > notes
grep -q 'timestamped Developer ID' notes
grep -q 'has not been notarized by Apple' notes
HAS_SIGNING_CERT=true HAS_NOTARY=true Scripts/github-release.sh --check > notes
grep -q 'notarized by Apple' notes
SIGNED_DRAFT="$(jq '.[0][0].body="<!-- diskbop:developer-id -->"' <<< "$STATE")"
NOTARIZED_DRAFT="$(jq '.[0][0].body="<!-- diskbop:notarized -->"' <<< "$STATE")"
STATE="$SIGNED_DRAFT" reject --draft
STATE="$NOTARIZED_DRAFT" reject --draft
STATE="$NOTARIZED_DRAFT" HAS_SIGNING_CERT=true reject --draft
: > actions
if CURRENT_STATE="$SIGNED_DRAFT" Scripts/github-release.sh --draft > output 2>&1; then exit 1; fi
grep -q 'The draft changed' output
if grep -q '^release ' actions; then exit 1; fi
TAG_SHA=test-commit HAS_SIGNING_CERT=true HAS_NOTARY=true reject --publish
TAG_SHA=test-commit GITHUB_REF=refs/tags/v2026.12.15 GITHUB_EVENT_NAME=push reject --publish
: > actions
TAG_SHA=test-commit GITHUB_REF=refs/tags/v2026.12.15 GITHUB_EVENT_NAME=push HAS_SIGNING_CERT=true HAS_NOTARY=true \
	Scripts/github-release.sh --publish > output
grep -qx 'verify true true' actions
grep -q '^release edit v2026.12.15 --verify-tag .*--prerelease=false --draft=false' actions
TAG_SHA=wrong-commit reject --draft
STATE='[[{"tag_name":"v2026.12.15","id":13,"draft":false}]]' reject --draft
STATE='[[{"tag_name":"v2026.12.15","id":12,"draft":true,"prerelease":true,"assets":[{"name":"other"}]}]]' reject --draft
if MOCK_ASSETS='[]' Scripts/github-release.sh --draft > output 2>&1; then exit 1; fi
grep -q 'Unexpected release metadata' output
CORRUPT="$(jq '.[0].digest="changed"' <<< "$MOCK_ASSETS")"
if MOCK_ASSETS="$CORRUPT" Scripts/github-release.sh --draft > output 2>&1; then exit 1; fi
grep -q 'Digest mismatch' output
echo changed > dist/DiskBop-2026.12.15.dmg
reject --draft
echo "Release checks passed."

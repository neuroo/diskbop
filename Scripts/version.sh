#!/usr/bin/env bash
#
# version.sh -- derive the bundle version numbers from a CalVer string.
#
# DiskBop versions are dates: 2026.09.11, with an optional fourth component
# for a second release on the same day (2026.09.11.2).
#
# Sourced by the other scripts, or run directly to print what a version resolves
# to:  Scripts/version.sh 2026.09.11
#
# Sets, or prints:
#   MARKETING_VERSION  what people see       e.g. 2026.09.11
#   BUILD_NUMBER       CFBundleVersion       e.g. 2026091101
#
# CFBundleVersion has to increase with every release, so the release counter is
# always present and zero padded: YYYYMMDDNN. Without the padding 2026.09.11.2
# would produce 202609112, which is larger than the next day's 20260912.

diskbop_parse_version() {
	local version="${1:-}"
	[[ -n "$version" ]] || { echo "version.sh: no version given" >&2; return 2; }

	# A version also becomes a tag, a filename and a workflow output.
	# Require one spelling per build, including the optional same-day counter.
	if ! [[ "$version" =~ ^([0-9]{4})\.([0-9]{2})\.([0-9]{2})(\.([2-9]|[1-9][0-9]))?$ ]]; then
		echo "version.sh: expected YYYY.MM.DD with an optional counter from 2 to 99" >&2
		return 2
	fi
	local year month day release
	year="${BASH_REMATCH[1]}"
	month="${BASH_REMATCH[2]}"
	day="${BASH_REMATCH[3]}"
	release="${BASH_REMATCH[5]:-1}"

	# Reject a date that does not exist, so a typo fails at build time rather
	# than shipping. BSD date silently rolls 2026-02-30 forward to 2026-03-02,
	# so compare what it gives back instead of just checking it succeeded.
	local canonical normalized
	canonical="$(printf '%04d-%02d-%02d' "$((10#$year))" "$((10#$month))" "$((10#$day))")"
	normalized="$(date -j -f "%Y-%m-%d" "$canonical" "+%Y-%m-%d" 2>/dev/null || true)"
	if [[ "$normalized" != "$canonical" ]]; then
		echo "version.sh: '$version' is not a real date" >&2
		return 2
	fi

	MARKETING_VERSION="$version"
	BUILD_NUMBER="$(printf '%04d%02d%02d%02d' "$((10#$year))" "$((10#$month))" "$((10#$day))" "$((10#$release))")"
}

# Run directly: print the resolution.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
	set -euo pipefail
	cd "$(dirname "${BASH_SOURCE[0]}")/.."
	diskbop_parse_version "${1:-$(cat VERSION)}"
	echo "MARKETING_VERSION=$MARKETING_VERSION"
	echo "BUILD_NUMBER=$BUILD_NUMBER"
fi

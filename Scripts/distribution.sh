#!/usr/bin/env bash
# Sourced by the notarization and package verification scripts.
# Require Apple's Developer ID Application certificate chain for all three
# signatures. The app establishes the team unless a team is pinned explicitly.
diskbop_check_signature() {
	local path="$1" identifier="$2" info team requirement
	requirement='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
	codesign --verify --strict "-R=$requirement" "$path" || return 1
	info="$(codesign -d --verbose=4 "$path" 2>&1)" || return 1
	team="$(sed -n 's/^TeamIdentifier=//p' <<< "$info")"
	if ! [[ "$team" =~ ^[A-Z0-9]{10}$ && "$team" == "${DISKBOP_TEAM_ID:-$team}" ]]; then
		echo "Missing or inconsistent Developer ID team on $path" >&2
		return 1
	fi
	DISKBOP_TEAM_ID="$team"
	if ! grep -Fxq "Identifier=$identifier" <<< "$info" || ! grep -q '^Timestamp=.' <<< "$info"; then
		echo "Unexpected identifier or missing timestamp on $path" >&2
		return 1
	fi
	if [[ "$identifier" != *.dmg ]] && ! grep -Eq '^CodeDirectory .*flags=.*\(.*runtime.*\)' <<< "$info"; then
		echo "Missing hardened runtime on $path" >&2
		return 1
	fi
	echo "    ok    Developer ID and secure timestamp on ${path##*/}"
}

diskbop_check_app() {
	local app="$1"
	codesign --verify --deep --strict "$app" || return 1
	diskbop_check_signature "$app" info.neuroo.DiskBop || return 1
	diskbop_check_signature "$app/Contents/MacOS/DiskBopAgent" info.neuroo.DiskBop || return 1
}

diskbop_check_ticket() {
	local path="$1"
	xcrun stapler validate "$path" || return 1
	if [[ "$path" == *.dmg ]]; then
		spctl --assess --type open --context context:primary-signature --verbose=2 "$path"
	else
		spctl --assess --type execute --verbose=2 "$path"
	fi
}

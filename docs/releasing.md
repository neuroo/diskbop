[← DiskBop](../README.md) · [Development](development.md)

# Releasing DiskBop

GitHub downloads target Apple silicon and macOS 14 or later. This page
covers **Developer ID** distribution outside the Mac App Store.

## Prepare a version

1. Run `Scripts/bump-version.sh` for a new release. `VERSION` is a calendar date,
   with an optional counter starting at `.2` for another release that day.
   Add `docs/releases/<version>.md`. Never reuse a published version.
2. Run `Scripts/test-release.sh`. It tests the release decisions and the Apple
   submission flow offline, including refusals, timeouts and changed files.
3. Push the reviewed commit to the branch and check [CI](https://github.com/neuroo/diskbop/actions/workflows/ci.yml).
   Leave tags alone for a private preview.
4. Work in a clean checkout of the tested commit. Use a separate build
   directory if a previous app in `dist` is running.

## Sign and notarize on a Mac

Use a **Developer ID Application** identity available to `codesign` and a
matching Apple developer team. Keep signing keys in the keychain. Use a
stored `notarytool` profile or configure `ASC_KEY_PATH`, `ASC_KEY_ID` and
`ASC_ISSUER_ID` in the current shell for an existing team API key. Keep
credentials, certificates and account files outside the checkout.

```bash
export CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export NOTARY_PROFILE="your-existing-notary-profile"
export HAS_SIGNING_CERT=true HAS_NOTARY=true

Scripts/build-app.sh
bash Scripts/notarize.sh app
Scripts/package.sh
bash Scripts/notarize.sh dmg
Scripts/verify-release.sh
```

- **Build** signs the helper first, then the sandboxed app with the hardened
  runtime and secure timestamps.
- **App** submits a temporary ZIP to Apple. Once Apple accepts it, the script
  staples the ticket to the app. This must happen before making the downloads.
- **Package** uses that app for both the ZIP and the DMG. The disk image gets
  its own timestamped signature.
- **DMG** submits the signed image, staples its ticket and rewrites
  `SHA256SUMS` because stapling changes the image bytes.
- **Verify** mounts a read-only copy of the image and expands the ZIP. It
  checks the Developer ID certificate chain, team, identifiers, timestamps and
  app runtime flags. It verifies both copies of the app and the image with
  `stapler` and Gatekeeper. Set `DISKBOP_TEAM_ID` to pin the expected signing team.

If Apple is slow, repeat the same notarization step on the same files.
The submission ID is saved under `dist/.notary-*.json`. A timeout resumes
that job. Inspect an invalid submission with `xcrun notarytool log` and
resolve the issue before rebuilding. If Apple reports a missing or expired
agreement, the Account Holder must review it in the
[Apple Developer account](https://developer.apple.com/account/).
See [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

## Prepare the private draft

Authenticate GitHub CLI for the repository. Keep `HAS_SIGNING_CERT=true`
and `HAS_NOTARY=true` for notarized downloads. For a signed-only testing
draft, set `HAS_NOTARY=false` and package the signed app. The notes will
warn that macOS may block it. Never distribute that preview as a finished build.

```bash
export DISKBOP_PRIVATE_ONLY=1
Scripts/github-release.sh --check
Scripts/github-release.sh --draft
```

Use `DISKBOP_DIST` to check and upload a different package directory.
`--check` previews the notes and checks GitHub state without modifying it.
`--draft` verifies the packages before uploading, keeps the prerelease
unpublished and checks the three uploaded SHA-256 digests. It refuses to
downgrade a signed or notarized draft.

Download the three assets again into an empty folder. Verify the downloads
with the same signing flags in the shell.

```bash
DISKBOP_DIST="/path/to/downloads" Scripts/verify-release.sh
```

## GitHub Actions

The [Release workflow](../.github/workflows/release.yml) uses the `release`
environment. A manual run for the checked-in version always targets a draft.
A manual run without signing credentials produces an ad hoc build and cannot
replace a Developer ID draft.

The workflow can use `DEVELOPER_ID_P12` and `DEVELOPER_ID_P12_PASSWORD`
for signing and `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID` and `NOTARY_PASSWORD`
for notarization. Local signing works independently of these repository
settings. Never commit credentials or paste them into workflow inputs.

Use the local procedure above for the current preview. Before enabling
signed releases in Actions, update the workflow to run
`bash Scripts/notarize.sh app` before packaging and
`bash Scripts/notarize.sh dmg` afterwards. The existing workflow submits
only the app. Verification requires a valid ticket on the disk image too.

## Publication

Only push an annotated `v<version>` tag once the release has been approved.
The tag must point at the tested commit and match `VERSION`. Publication by
the workflow requires both signing and notarization, passing package checks
and matching GitHub asset digests. A draft by itself creates no Git tag and
does not change repository visibility.

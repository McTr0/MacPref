# Releasing MacPref

Run these commands from the directory containing `Package.swift`. Keep the version in `VERSION` fixed at `0.1.0`. Use the manifest's build time and source revision to identify a package.

## 1. Share source

Review the intended files in Git. The source exporter reads the index, including a first commit's staged files. It rejects unstaged changes, untracked files outside ignore rules, links, unsupported paths and selected credential or personal path patterns. It also checks local Markdown links. Run it from a Git working tree with Python 3.9 or newer.

```sh
git status --short
git diff --cached --check
python3 scripts/source-archive.py --output artifacts/MacPref-0.1.0-source.zip
cd artifacts
unzip -tq MacPref-0.1.0-source.zip
shasum -a 256 MacPref-0.1.0-source.zip > SOURCE-SHA256SUMS
shasum -a 256 -c SOURCE-SHA256SUMS
cd ..
```

Choose a new filename for a subsequent export. Review the ZIP contents, images, commit author and email before publishing. The exporter does not inspect prior commits or interpret screenshots. A source ZIP excludes Git history, generated apps, local logs and build caches. Keep credentials and personal data out of the repository even if you plan to distribute only the ZIP.

Test a fresh extraction using the commands below. Publishing source does not require a signing identity or notarization profile. The later sections concern binary releases. Configure private reporting and repository protections on the host when available.

## 2. Review and validate a binary release

1. Read `VALIDATION.md` and complete the applicable [release checklist](RELEASE_CHECKLIST.md). Keep unresolved real-system tests visible in release notes.
2. Confirm `VERSION` is `0.1.0`, prepare release notes, and review the [MIT license](../LICENSE), the security description and the README.
3. Run the tests and check English/Chinese switching and persistence in the isolated preview.
4. Commit reviewed source on the release branch. Public signing refuses an uncommitted or dirty tree. Configure the intended remote, private vulnerability reporting, branch protection, and required CI checks before opening the repository to contributions.

```sh
bash scripts/test.sh
bash scripts/build.sh --arch universal
bash scripts/verify.sh dist/MacPref.app universal
```

Keep architecture claims precise: compiling an Intel slice on Apple Silicon is not an Intel runtime test. The CI matrix uses [GitHub's macOS 26 arm64 and Intel runner labels](https://docs.github.com/en/actions/reference/runners/github-hosted-runners); remote CI must actually pass before recording it as verified. The native maintenance tests use fixtures, not administrator modifications on runner system files.

## 3. Local release candidate

```sh
bash scripts/release.sh --local --arch universal
```

This runs tests, builds both architectures, verifies the app, and creates a new timestamped directory under `artifacts/` containing:

- `MacPref-VERSION-ARCH-local.zip` — full ad-hoc signed app, explicitly not notarized.
- `release-manifest.json` — version, requested architecture, compiler, source revision/dirty state, build time, minimum macOS, channel, and notarization flag.
- `LICENSE`, `BUILD-STATUS.txt`, `SHA256SUMS`, and `CHANGELOG.md` if one is present in the project.

`--output /absolute/new/directory` selects a fresh destination; existing output is never overwritten. CI and tag workflows only create these local candidates and have read-only repository permissions. They do not import signing secrets or publish a public release.

## 4. Public signed and notarized binaries

Use a trusted Mac with the appropriate **Developer ID Application** certificate already available in Keychain. Store notarization credentials in a `notarytool` keychain profile using Apple's documented setup, outside the repository. Do not put a password, certificate, API key, or profile export in source or CI logs.

```sh
MACPREF_SIGN_IDENTITY='Developer ID Application: YOUR IDENTITY' \
MACPREF_NOTARY_PROFILE='YOUR KEYCHAIN PROFILE' \
bash scripts/release.sh --arch universal
```

The script requires a clean committed tree, signs helper and app with hardened runtime and secure timestamps, submits the ZIP to Apple, requires an **Accepted** result, staples and validates the ticket, runs Gatekeeper assessment, then creates the final ZIP and checksums. Failure leaves staging diagnostics in `.build/release.*`; it never silently emits a notarized success flag or falls back to a local build. Notary diagnostics and credential profiles are not delivered as release files.

These steps follow Apple's [notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) and [Developer ID distribution guidance](https://developer.apple.com/developer-id/). Local candidates do not satisfy them. No Gatekeeper/quarantine bypass is part of the installation instructions.

## 5. Publish after review

After CI, manual acceptance, signatures, and checksums have been reviewed, create the version tag matching `VERSION` and a draft release in the intended repository. Upload only the final approved artifact directory, include its checksum file and the remaining validation limits, then publish the reviewed draft. Publishing, remote selection, Developer ID credentials, and GitHub release creation require maintainer action and are not performed by this source preparation.

Verify an extracted copy on a different Mac, including language resources, clean startup, and the embedded helper. The production bundle identifier is `local.macpref.app` and the data root is `MacPref` in Application Support.

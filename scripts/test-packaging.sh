#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="$PROJECT_DIR/dist/MacPref.app"
STAGING="$(mktemp -d /private/tmp/macpref-packaging.XXXXXX)"
trap 'rm -rf -- "$STAGING"' EXIT
expect_failure() {
  if "$@" > "$STAGING/expected-failure.log" 2>&1; then
    printf 'Unexpected success: %s\n' "$1" >&2; exit 1
  fi
}
bash "$PROJECT_DIR/scripts/verify.sh" "$APP"
expect_failure env -u MACPREF_SIGN_IDENTITY -u MACPREF_NOTARY_PROFILE bash "$PROJECT_DIR/scripts/release.sh"
expect_failure bash "$PROJECT_DIR/scripts/release.sh" --local --output "$STAGING"
ditto "$APP" "$STAGING/marked.app"
plutil -insert MacPrefFixtureRoot -string '/private/tmp/synthetic-fixture' "$STAGING/marked.app/Contents/Info.plist"
expect_failure bash "$PROJECT_DIR/scripts/verify.sh" "$STAGING/marked.app"
ditto "$APP" "$STAGING/tampered.app"
printf 'tampered' >> "$STAGING/tampered.app/Contents/Resources/AppIcon.icns"
expect_failure bash "$PROJECT_DIR/scripts/verify.sh" "$STAGING/tampered.app"
ditto "$APP" "$STAGING/no-location.app"
codesign --remove-signature "$STAGING/no-location.app"
codesign --force --sign - --options runtime --timestamp=none "$STAGING/no-location.app"
expect_failure bash "$PROJECT_DIR/scripts/verify.sh" "$STAGING/no-location.app"
ditto "$APP" "$STAGING/no-purpose.app"
plutil -remove NSLocationUsageDescription "$STAGING/no-purpose.app/Contents/Info.plist"
codesign --force --sign - --options runtime --timestamp=none --entitlements "$PROJECT_DIR/Resources/MacPref.entitlements" "$STAGING/no-purpose.app"
expect_failure bash "$PROJECT_DIR/scripts/verify.sh" "$STAGING/no-purpose.app"
bash "$PROJECT_DIR/scripts/verify.sh" "$APP"
printf '%s\n' 'Packaging guards passed.'

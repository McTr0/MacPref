#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(tr -d '\n' < "$PROJECT_DIR/VERSION")"
LOCAL=false
ARCHITECTURE=universal
IDENTITY="${MACPREF_SIGN_IDENTITY:-}"
NOTARY_PROFILE="${MACPREF_NOTARY_PROFILE:-}"
OUTPUT=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --local) LOCAL=true; shift ;;
    --arch) ARCHITECTURE="${2:?missing architecture}"; shift 2 ;;
    --sign-identity) IDENTITY="${2:?missing identity}"; shift 2 ;;
    --notary-profile) NOTARY_PROFILE="${2:?missing notary profile}"; shift 2 ;;
    --output) OUTPUT="${2:?missing output directory}"; shift 2 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
done
if $LOCAL; then
  IDENTITY='-'
  NOTARY_PROFILE=''
  CHANNEL=local
else
  case "$IDENTITY" in 'Developer ID Application:'*) ;; *) printf '%s\n' 'Public release requires a Developer ID Application identity. Use --local for an unnotarized candidate.' >&2; exit 2 ;; esac
  [ -n "$NOTARY_PROFILE" ] || { printf '%s\n' 'Public release requires a notarytool keychain profile.' >&2; exit 2; }
  CHANNEL=notarized
  git -C "$PROJECT_DIR" rev-parse --verify HEAD >/dev/null 2>&1 || { printf '%s\n' 'Public releases require committed source.' >&2; exit 2; }
  [ -z "$(git -C "$PROJECT_DIR" status --porcelain)" ] || { printf '%s\n' 'Public releases require a clean working tree.' >&2; exit 2; }
fi
case "$ARCHITECTURE" in native|arm64|x86_64|universal) ;; *) printf '%s\n' 'Invalid architecture.' >&2; exit 2 ;; esac
if [ -z "$OUTPUT" ]; then OUTPUT="$PROJECT_DIR/artifacts/MacPref-$VERSION-$CHANNEL-$(date -u +%Y%m%dT%H%M%SZ)"; fi
case "$OUTPUT" in /*) ;; *) printf '%s\n' 'Output must be an absolute path.' >&2; exit 2 ;; esac
[ ! -e "$OUTPUT" ] || { printf '%s\n' 'Output already exists; refusing to overwrite it.' >&2; exit 2; }
# Finish checks before signing or contacting Apple. The public path fails closed.
bash "$PROJECT_DIR/scripts/test.sh"
bash "$PROJECT_DIR/scripts/build.sh" --arch "$ARCHITECTURE" --sign-identity "$IDENTITY"
APP="$PROJECT_DIR/dist/MacPref.app"
bash "$PROJECT_DIR/scripts/verify.sh" "$APP" "$ARCHITECTURE"
bash "$PROJECT_DIR/scripts/test-packaging.sh"
mkdir -p "$PROJECT_DIR/.build"
STAGING="$(mktemp -d "$PROJECT_DIR/.build/release.XXXXXX")"
mkdir "$STAGING/output"
NAME="MacPref-$VERSION-$ARCHITECTURE"
NOTARIZED=false
if ! $LOCAL; then
  for executable in "$APP" "$APP/Contents/Helpers/MacPrefHelper"; do
    codesign -dv --verbose=4 "$executable" 2>&1 | grep -q '^Authority=Developer ID Application:'
    codesign -dv --verbose=4 "$executable" 2>&1 | grep -q 'flags=.*runtime'
  done
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$STAGING/notarize.zip"
  xcrun notarytool submit "$STAGING/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$STAGING/notary-result.json"
  [ "$(plutil -extract status raw "$STAGING/notary-result.json")" = 'Accepted' ] || { printf '%s\n' 'Notarization was not accepted. See the retained .build/release.*/notary-result.json.' >&2; exit 1; }
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
  NOTARIZED=true
fi
bash "$PROJECT_DIR/scripts/verify.sh" "$APP" "$ARCHITECTURE"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$STAGING/output/$NAME-$CHANNEL.zip"
cp "$APP/Contents/Resources/LICENSE" "$STAGING/output/"
if [ -f "$PROJECT_DIR/CHANGELOG.md" ]; then
  cp "$PROJECT_DIR/CHANGELOG.md" "$STAGING/output/"
fi
MANIFEST="$STAGING/output/release-manifest.json"
plutil -create xml1 "$MANIFEST"
plutil -insert version -string "$VERSION" "$MANIFEST"
plutil -insert architecture -string "$ARCHITECTURE" "$MANIFEST"
plutil -insert channel -string "$CHANNEL" "$MANIFEST"
plutil -insert notarized -bool "$NOTARIZED" "$MANIFEST"
plutil -insert minimumMacOS -string '26.0' "$MANIFEST"
plutil -insert builtAtUTC -string "$(date -u +%FT%TZ)" "$MANIFEST"
plutil -insert compiler -string "$(swift --version | head -n 1)" "$MANIFEST"
revision="$(git -C "$PROJECT_DIR" rev-parse --verify HEAD 2>/dev/null || printf 'uncommitted')"
plutil -insert sourceRevision -string "$revision" "$MANIFEST"
dirty=false
if [ "$revision" = 'uncommitted' ] || [ -n "$(git -C "$PROJECT_DIR" status --porcelain 2>/dev/null || printf 'unknown')" ]; then dirty=true; fi
plutil -insert sourceDirty -bool "$dirty" "$MANIFEST"
plutil -convert json "$MANIFEST"
if $LOCAL; then printf '%s\n' 'Local build: ad-hoc signed, not notarized. Build from source or complete Developer ID signing and notarization before public binary distribution.' > "$STAGING/output/BUILD-STATUS.txt"; fi
(
  cd "$STAGING/output"
  checksum_files=(./*)
  shasum -a 256 "${checksum_files[@]}" > SHA256SUMS
  shasum -a 256 -c SHA256SUMS
)
mkdir -p "$(dirname "$OUTPUT")"
mv "$STAGING/output" "$OUTPUT"
printf 'Release artifacts: %s\n' "$OUTPUT"

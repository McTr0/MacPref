#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$PROJECT_DIR/dist/MacPref.app}"
EXPECTED_ARCH="${2:-native}"
PLIST="$APP/Contents/Info.plist"
VERSION="$(tr -d '\n' < "$PROJECT_DIR/VERSION")"
fail() { printf 'Verification failed: %s\n' "$1" >&2; exit 1; }
[ -f "$PLIST" ] || fail 'missing Info.plist'
for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
  [ "$(plutil -extract "$key" raw "$PLIST")" = MacPref ] || fail "incorrect $key"
done
[ "$(plutil -extract CFBundleIdentifier raw "$PLIST")" = 'local.macpref.app' ] || fail 'incorrect bundle identifier'
for key in CFBundleShortVersionString CFBundleVersion; do
  [ "$(plutil -extract "$key" raw "$PLIST")" = "$VERSION" ] || fail "incorrect $key"
done
[ "$(plutil -extract LSMinimumSystemVersion raw "$PLIST")" = '26.0' ] || fail 'minimum macOS version mismatch'
for key in NSLocationUsageDescription NSLocationWhenInUseUsageDescription; do
  [ -n "$(plutil -extract "$key" raw "$PLIST" 2>/dev/null)" ] || fail 'missing Wi-Fi location permission purpose'
done
ENTITLEMENTS_PATH="$(mktemp "${TMPDIR:-/tmp}/macpref-entitlements.XXXXXX")"
trap 'rm -f "$ENTITLEMENTS_PATH"' EXIT
codesign --display --entitlements - --xml "$APP" > "$ENTITLEMENTS_PATH" 2>/dev/null || fail 'cannot read entitlements'
[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.personal-information.location' "$ENTITLEMENTS_PATH" 2>/dev/null)" = 'true' ] || fail 'missing location resource entitlement'
if plutil -extract MacPrefFixtureRoot raw "$PLIST" >/dev/null 2>&1 || plutil -extract MacPrefPreviewLanguage raw "$PLIST" >/dev/null 2>&1; then fail 'preview data in production bundle'; fi
for binary in "$APP/Contents/MacOS/MacPref" "$APP/Contents/Helpers/MacPrefHelper"; do
  [ -x "$binary" ] || fail 'missing executable'
  architectures="$(lipo -archs "$binary")"
  case "$EXPECTED_ARCH" in
    native) expected="$(uname -m)" ;;
    arm64|x86_64) expected="$EXPECTED_ARCH" ;;
    universal) expected='arm64 x86_64' ;;
    *) fail 'unsupported architecture expectation' ;;
  esac
  for arch in $expected; do
    case " $architectures " in *" $arch "*) ;; *) fail "missing $arch slice" ;; esac
    minimum="$(xcrun vtool -arch "$arch" -show-build "$binary" | awk '$1 == "minos" {print $2}')"
    [ "$minimum" = '26.0' ] || fail "unexpected $arch deployment target: $minimum"
  done
  if otool -L "$binary" | awk '/compatibility version/ {print $1}' | grep -vE '^(/System/Library/|/usr/lib/|@rpath/libswift)' | grep -q .; then fail 'non-system runtime dependency'; fi
done
for language in en zh-Hans; do
  resources="$APP/Contents/Resources/MacPref_MacPrefCore.bundle/Contents/Resources/$language.lproj"
  for file in Localizable.strings Localizable.stringsdict; do
    [ -f "$resources/$file" ] || fail "missing $language/$file"
    plutil -lint "$resources/$file" >/dev/null
  done
  for key in CFBundleName CFBundleDisplayName; do
    [ "$(plutil -extract "$key" raw "$APP/Contents/Resources/$language.lproj/InfoPlist.strings")" = MacPref ] || fail "incorrect $language app name"
  done
  [ -n "$(plutil -extract NSLocationUsageDescription raw "$APP/Contents/Resources/$language.lproj/InfoPlist.strings" 2>/dev/null)" ] || fail 'missing localized Wi-Fi location permission purpose'
done
catalog="$APP/Contents/Resources/MacPref_MacPrefCore.bundle/Contents/Resources/FeaturePackages"
for source in "$PROJECT_DIR"/Sources/MacPrefCore/FeaturePackages/*.js; do
  cmp -s "$source" "$catalog/${source##*/}" || fail "missing or incorrect offline module: ${source##*/}"
done
[ -s "$APP/Contents/Resources/AppIcon.icns" ] || fail 'missing app icon'
[ -s "$PROJECT_DIR/LICENSE" ] && cmp -s "$PROJECT_DIR/LICENSE" "$APP/Contents/Resources/LICENSE" || fail 'missing or mismatched license'
unexpected="$(find "$APP/Contents" \( -name '*.py' -o -name '*.p12' -o -name '*.p8' -o -name '.macpref-fixture' -o -type d -name '*.app' \) -print)"
[ -z "$unexpected" ] || fail 'unexpected runtime or private files'
codesign --verify --deep --strict "$APP"
printf 'Verified version %s (%s).\n' "$VERSION" "$EXPECTED_ARCH"

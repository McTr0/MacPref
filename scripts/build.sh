#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MacPref"
FIXTURE_ROOT=""
PREVIEW_LANGUAGE=""
ARCHITECTURE="native"
SIGN_IDENTITY="${MACPREF_SIGN_IDENTITY:--}"
VERSION="$(tr -d '\n' < "$PROJECT_DIR/VERSION")"
if [ "$VERSION" != '0.1.0' ]; then printf '%s\n' 'VERSION must be 0.1.0' >&2; exit 2; fi
while [ "$#" -gt 0 ]; do
  case "$1" in
    --preview) FIXTURE_ROOT="${2:?preview requires an isolated fixture home}"; APP_NAME="MacPref Preview"; shift 2 ;;
    --language) PREVIEW_LANGUAGE="${2:?language requires en or zh-Hans}"; shift 2 ;;
    --arch) ARCHITECTURE="${2:?arch requires native, arm64, x86_64, or universal}"; shift 2 ;;
    --sign-identity) SIGN_IDENTITY="${2:?missing signing identity}"; shift 2 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
done
if [ -n "$PREVIEW_LANGUAGE" ]; then
  if [ -z "$FIXTURE_ROOT" ] || { [ "$PREVIEW_LANGUAGE" != "en" ] && [ "$PREVIEW_LANGUAGE" != "zh-Hans" ]; }; then
    printf '%s\n' '--language is only available for previews, with en or zh-Hans.' >&2; exit 2
  fi
fi
ARCH_FLAGS=(--arch "$(uname -m)")
case "$ARCHITECTURE" in
  native) ;;
  arm64|x86_64) ARCH_FLAGS=(--arch "$ARCHITECTURE") ;;
  universal) ARCH_FLAGS=(--arch arm64 --arch x86_64) ;;
  *) printf 'Unsupported architecture: %s\n' "$ARCHITECTURE" >&2; exit 2 ;;
esac
if [ -n "$FIXTURE_ROOT" ] && [ "$SIGN_IDENTITY" != '-' ]; then
  printf '%s\n' 'Preview builds must use local ad-hoc signing.' >&2; exit 2
fi
mkdir -p "$PROJECT_DIR/.build/module-cache" "$PROJECT_DIR/dist"
swift build --package-path "$PROJECT_DIR" --scratch-path "$PROJECT_DIR/.build" --disable-sandbox -c release "${ARCH_FLAGS[@]}" --product MacPref
swift build --package-path "$PROJECT_DIR" --scratch-path "$PROJECT_DIR/.build" --disable-sandbox -c release "${ARCH_FLAGS[@]}" --product MacPrefHelper
BIN_DIR="$(swift build --package-path "$PROJECT_DIR" --scratch-path "$PROJECT_DIR/.build" -c release "${ARCH_FLAGS[@]}" --show-bin-path)"
STAGING_DIR="$(mktemp -d "$PROJECT_DIR/.build/package.XXXXXX")"
APP_DIR="$STAGING_DIR/$APP_NAME.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Helpers" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/MacPref" "$APP_DIR/Contents/MacOS/MacPref"
cp "$BIN_DIR/MacPrefHelper" "$APP_DIR/Contents/Helpers/MacPrefHelper"
cp -R "$BIN_DIR/MacPref_MacPrefCore.bundle" "$APP_DIR/Contents/Resources/"
cp -R "$PROJECT_DIR/Resources/en.lproj" "$PROJECT_DIR/Resources/zh-Hans.lproj" "$APP_DIR/Contents/Resources/"
cp "$PROJECT_DIR/LICENSE" "$APP_DIR/Contents/Resources/LICENSE"
xcrun swiftc -module-cache-path "$PROJECT_DIR/.build/module-cache" "$PROJECT_DIR/scripts/make-icon.swift" -o "$PROJECT_DIR/.build/make-icon"
"$PROJECT_DIR/.build/make-icon" "$APP_DIR/Contents/Resources/AppIcon.icns"
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.macpref.app</string>
<key>CFBundleName</key><string>MacPref</string>
<key>CFBundleDisplayName</key><string>MacPref</string>
<key>CFBundleExecutable</key><string>MacPref</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
<key>CFBundleShortVersionString</key><string>0.0.0</string>
<key>CFBundleVersion</key><string>0.0.0</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSLocationUsageDescription</key><string>Read the names of saved Wi-Fi networks.</string>
<key>NSLocationWhenInUseUsageDescription</key><string>Read the names of saved Wi-Fi networks.</string>
</dict></plist>
PLIST
/usr/bin/plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string "$VERSION" "$APP_DIR/Contents/Info.plist"
if [ -n "$FIXTURE_ROOT" ]; then
  /usr/bin/plutil -insert MacPrefFixtureRoot -string "$FIXTURE_ROOT" "$APP_DIR/Contents/Info.plist"
  /usr/bin/plutil -replace CFBundleIdentifier -string local.macpref.preview "$APP_DIR/Contents/Info.plist"
  /usr/bin/plutil -replace CFBundleName -string "$APP_NAME" "$APP_DIR/Contents/Info.plist"
  /usr/bin/plutil -replace CFBundleDisplayName -string "$APP_NAME" "$APP_DIR/Contents/Info.plist"
  # plutil cannot mutate OpenStep .strings in place. Convert the staged
  # copies first, retaining every localized privacy description.
  for language in en zh-Hans; do
    info_strings="$APP_DIR/Contents/Resources/$language.lproj/InfoPlist.strings"
    /usr/bin/plutil -convert binary1 "$info_strings"
    /usr/bin/plutil -replace CFBundleName -string "$APP_NAME" "$info_strings"
    /usr/bin/plutil -replace CFBundleDisplayName -string "$APP_NAME" "$info_strings"
  done
  if [ -n "$PREVIEW_LANGUAGE" ]; then
    /usr/bin/plutil -insert MacPrefPreviewLanguage -string "$PREVIEW_LANGUAGE" "$APP_DIR/Contents/Info.plist"
  fi
fi
SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY" --options runtime)
if [ "$SIGN_IDENTITY" = '-' ]; then SIGN_FLAGS+=(--timestamp=none); else SIGN_FLAGS+=(--timestamp); fi
codesign "${SIGN_FLAGS[@]}" "$APP_DIR/Contents/Helpers/MacPrefHelper"
codesign "${SIGN_FLAGS[@]}" --entitlements "$PROJECT_DIR/Resources/MacPref.entitlements" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
if [ -z "$FIXTURE_ROOT" ]; then bash "$PROJECT_DIR/scripts/verify.sh" "$APP_DIR" "$ARCHITECTURE"; fi
DESTINATION="$PROJECT_DIR/dist/$APP_NAME.app"
previous="$STAGING_DIR/replaced.app"
if [ -d "$DESTINATION" ]; then
  mv "$DESTINATION" "$previous"
fi
if ! mv "$APP_DIR" "$DESTINATION"; then
  if [ -d "$previous" ]; then mv "$previous" "$DESTINATION"; fi
  exit 1
fi
rm -rf -- "$STAGING_DIR"
printf 'Built %s\n' "$DESTINATION"

#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${DEEP_CLEAN_BUILD_DIR:-$PROJECT_DIR/native/.build-xcode}"
APP_DIR="$PROJECT_DIR/dist/Deep Clean.app"
CONFIGURATION="${CONFIGURATION:-Release}"
# Xcode handles Swift package resource accessors and macOS asset catalogs correctly.
# XCODEBUILD_PACKAGE_FLAGS: cờ thêm cho bước tải package (CI dùng netrc thay keychain).
# shellcheck disable=SC2086
xcodebuild -project "$PROJECT_DIR/native/DeepClean.xcodeproj" -scheme DeepClean-macOS \
    ${XCODEBUILD_PACKAGE_FLAGS:-} -configuration "$CONFIGURATION" -derivedDataPath "$BUILD_DIR" \
    -destination "platform=macOS,arch=$(uname -m)" CODE_SIGNING_ALLOWED=NO build
mkdir -p "$PROJECT_DIR/dist"
# Replace only the generated app bundle owned by this build script.
if [ -d "$APP_DIR" ]; then /bin/rm -rf -- "$APP_DIR"; fi
/usr/bin/ditto "$BUILD_DIR/Build/Products/$CONFIGURATION/Deep Clean.app" "$APP_DIR"
rm -rf "$BUILD_DIR/AppIcon.iconset"
swift "$PROJECT_DIR/scripts/create-app-icon.swift" "$BUILD_DIR/AppIcon.iconset"
iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
# Ad-hoc signing is for local use. Distribution needs Developer ID + notarization.
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
printf '\nBuilt: %s\n' "$APP_DIR"

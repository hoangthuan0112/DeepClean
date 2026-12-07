#!/bin/bash
# Build ứng dụng và đặt vào dist.noindex/Deep Clean.app.
#
# Thư mục sản phẩm có đuôi .noindex nên Spotlight bỏ qua: các bản build không
# lẫn vào kết quả tìm kiếm cùng bản đã cài trong /Applications.
#
#   bash scripts/build-macos.sh                       bản có sẵn (Photonix nếu đã checkout, nếu không thì native)
#   DEEP_CLEAN_EDITION=native bash scripts/build-macos.sh    ép build bản native, mã nguồn mở
#
# Project Xcode được sinh bằng XcodeGen từ các file project*.yml, nên không có
# .xcodeproj nào nằm trong git (xem native/project.base.yml).
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
NATIVE_DIR="$PROJECT_DIR/native"
PHOTONIX_DIR="$NATIVE_DIR/PhotonixEdition"
BUILD_DIR="${DEEP_CLEAN_BUILD_DIR:-$NATIVE_DIR/.build-xcode.noindex}"
APP_DIR="$PROJECT_DIR/dist.noindex/Deep Clean.app"
CONFIGURATION="${CONFIGURATION:-Release}"

command -v xcodegen >/dev/null || { echo "Chưa có xcodegen (brew install xcodegen)" >&2; exit 1; }

# Bản Photonix nằm ở repo riêng tư, checkout vào native/PhotonixEdition.
EDITION="${DEEP_CLEAN_EDITION:-}"
if [ -z "$EDITION" ]; then
    if [ -f "$PHOTONIX_DIR/project.yml" ]; then EDITION=photonix; else EDITION=native; fi
fi

case "$EDITION" in
    photonix)
        [ -f "$PHOTONIX_DIR/project.yml" ] || { echo "Chưa checkout bản Photonix vào $PHOTONIX_DIR" >&2; exit 1; }
        SPEC_DIR="$PHOTONIX_DIR"; XCODEPROJ="DeepCleanPhotonix.xcodeproj" ;;
    native)
        SPEC_DIR="$NATIVE_DIR"; XCODEPROJ="DeepClean.xcodeproj" ;;
    *) echo "DEEP_CLEAN_EDITION phải là photonix hoặc native" >&2; exit 1 ;;
esac
echo "Bản: $EDITION"

(cd "$SPEC_DIR" && xcodegen generate --quiet)

# XCODEBUILD_PACKAGE_FLAGS: cờ thêm cho bước tải package (CI dùng netrc thay keychain).
# shellcheck disable=SC2086
xcodebuild -project "$SPEC_DIR/$XCODEPROJ" -scheme DeepClean \
    ${XCODEBUILD_PACKAGE_FLAGS:-} -configuration "$CONFIGURATION" -derivedDataPath "$BUILD_DIR" \
    -destination "platform=macOS,arch=$(uname -m)" CODE_SIGNING_ALLOWED=NO build

mkdir -p "$PROJECT_DIR/dist.noindex"
# Replace only the generated app bundle owned by this build script.
if [ -d "$APP_DIR" ]; then /bin/rm -rf -- "$APP_DIR"; fi
/usr/bin/ditto "$BUILD_DIR/Build/Products/$CONFIGURATION/Deep Clean.app" "$APP_DIR"
# Icon do chính bản build dựng ra (scripts/make-app-icon.sh, chạy ở post-build).
# Ad-hoc signing is for local use. Distribution needs Developer ID + notarization
# (scripts/release.sh).
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

# Xcode có bước RegisterWithLaunchServices, nên mỗi lần build là bản vừa dựng lại
# hiện trong Spotlight/launcher cạnh bản đã cài ở /Applications. Gỡ đăng ký cả
# hai bản sao của build này; mở bằng `open` vẫn chạy bình thường.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister
if [ -x "$LSREGISTER" ]; then
    "$LSREGISTER" -u "$BUILD_DIR/Build/Products/$CONFIGURATION/Deep Clean.app" >/dev/null 2>&1 || true
    "$LSREGISTER" -u "$APP_DIR" >/dev/null 2>&1 || true
fi

printf '\nBuilt: %s (%s)\n' "$APP_DIR" "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP_DIR/Contents/Info.plist")"

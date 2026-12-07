#!/bin/bash
# Build "Deep Clean Dev" (native/PhotonixEdition/project.dev.yml), cài vào
# /Applications bên cạnh bản phát hành rồi mở lên.
#
#   scripts/dev.sh             build Debug
#   scripts/dev.sh --release   build Release (tối ưu, giống bản người dùng nhận)
#
# Bản thử nghiệm có định danh, tên, icon (lưới blueprint) riêng và không có
# Sparkle, nên nó không tự cập nhật thành bản phát hành. Định danh khác nên
# thiết lập, lịch sử quét và quyền thư mục cũng tách khỏi bản phát hành: thử ở
# đây rồi mới chạy scripts/release.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PHOTONIX="$ROOT/native/PhotonixEdition"
BUNDLE_ID="dev.deepclean.macos.dev"
CONFIG=Debug
case "${1:-}" in
    --release) CONFIG=Release ;;
    "") ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Không hiểu tuỳ chọn: $1" >&2; exit 2 ;;
esac

[ -d "$PHOTONIX" ] || { echo "error: chưa checkout native/PhotonixEdition." >&2; exit 1; }
command -v xcodegen >/dev/null || { echo "error: chưa cài xcodegen (brew install xcodegen)" >&2; exit 1; }

echo "==> Build Deep Clean Dev ($CONFIG)"
cd "$PHOTONIX"
xcodegen generate --quiet --spec project.dev.yml
mkdir -p "$PHOTONIX/build"
LOG="$PHOTONIX/build/dev-build.log"
if ! xcodebuild -project DeepCleanPhotonixDev.xcodeproj -scheme DeepClean -configuration "$CONFIG" \
        -derivedDataPath build/DerivedData-Dev.noindex \
        -destination "platform=macOS,arch=$(uname -m)" build >"$LOG" 2>&1; then
    grep -E "error:" "$LOG" | sort -u | head -20
    echo "error: build thất bại, nhật ký đầy đủ ở $LOG" >&2
    exit 1
fi

APP="$PHOTONIX/build/DerivedData-Dev.noindex/Build/Products/$CONFIG/Deep Clean Dev.app"
DEST="/Applications/Deep Clean Dev.app"
[ -d "$APP" ] || { echo "error: không thấy $APP" >&2; exit 1; }

echo "==> Cài vào $DEST"
osascript -e "quit app id \"$BUNDLE_ID\"" >/dev/null 2>&1 || true
sleep 1
# Chỉ xoá đúng bản thử nghiệm do script này cài.
if [ -d "$DEST" ]; then /bin/rm -rf -- "$DEST"; fi
/usr/bin/ditto "$APP" "$DEST"
# Xcode đăng ký luôn bản trong thư mục build, nên nó hiện trong Spotlight/launcher
# cạnh bản vừa cài. Chỉ giữ đăng ký cho bản ở /Applications.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister
[ -x "$LSREGISTER" ] && "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true

# Mở qua LaunchServices để macOS hỏi quyền cho chính app đó.
open "$DEST"
echo "Deep Clean Dev $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/Contents/Info.plist") đang chạy."
echo "Bản phát hành ở /Applications/Deep Clean.app không bị động tới."

#!/bin/bash
# Tạo bộ cài DMG: mở ra, kéo "Deep Clean" vào Applications.
#   npm run package:macos                 # build rồi đóng gói
#   SKIP_BUILD=1 npm run package:macos    # dùng dist.noindex/Deep Clean.app đã build
#   SIGN_IDENTITY="Apple Development: …" npm run package:macos
#     ký bằng chứng chỉ của bạn thay vì ad-hoc (giữ quyền macOS đã cấp qua các lần cập nhật).
#     Muốn máy khác mở không bị cảnh báo thì cần "Developer ID Application" + notarize.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$PROJECT_DIR/dist.noindex/Deep Clean.app"

[ "${SKIP_BUILD:-0}" = 1 ] || bash "$PROJECT_DIR/scripts/build-macos.sh"
[ -d "$APP_DIR" ] || { echo "Không thấy $APP_DIR — chạy npm run build:macos trước." >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP_DIR/Contents/Info.plist")
DMG="$PROJECT_DIR/dist.noindex/DeepClean-$VERSION.dmg"

if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --deep --timestamp=none --sign "$SIGN_IDENTITY" "$APP_DIR"
    codesign --verify --deep --strict "$APP_DIR"
fi

STAGING=$(mktemp -d "${TMPDIR:-/tmp}/deep-clean-dmg.XXXXXX")
trap '/bin/rm -rf -- "$STAGING"' EXIT
/usr/bin/ditto "$APP_DIR" "$STAGING/Deep Clean.app"
ln -s /Applications "$STAGING/Applications"
cat > "$STAGING/Cài đặt.txt" <<'EOF'
Deep Clean — cài đặt

1. Kéo "Deep Clean" vào thư mục Applications.
2. Mở Deep Clean từ Applications (hoặc Launchpad).

Nếu macOS báo "không thể mở vì không xác minh được nhà phát triển":
  macOS 15 trở lên: mở System Settings › Privacy & Security, kéo xuống,
                    bấm "Open Anyway" cạnh dòng Deep Clean, rồi mở lại app.
  macOS 14:         chuột phải vào Deep Clean › Open › Open.
Cảnh báo này xuất hiện vì app chưa được Apple công chứng (notarize).

Gỡ cài đặt: xóa "Deep Clean" khỏi Applications. Dữ liệu lịch sử nằm ở
~/Library/Application Support/Deep Clean (xóa nếu muốn).
EOF

[ ! -e "$DMG" ] || /bin/rm -f -- "$DMG"
hdiutil create -volname "Deep Clean" -srcfolder "$STAGING" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
printf '\nBộ cài: %s (%s)\n' "$DMG" "$(du -h "$DMG" | cut -f1)"

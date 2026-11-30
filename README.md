# Deep Clean

Ứng dụng macOS tìm cache, thư mục build và gói cài qua terminal còn sót lại từ quá trình code, rồi tạo script dọn dẹp để bạn xem lại trước khi chạy.

## Ứng dụng macOS native

Bản SwiftUI + AppKit thuần (không thư viện UI ngoài) có trong [`native/`](native/README.md).
Yêu cầu macOS 14+ và Xcode.

```bash
npm run build:macos
npm run start:macos
```

`npm run build` / `npm run setup` cũng build bản native; `npm start` mở ứng dụng.
Bản `.app` nằm tại `dist/Deep Clean.app`, chạy độc lập sau khi build.
Xem [hướng dẫn native](native/README.md) để biết kiến trúc, kiểm thử và vị trí dữ liệu.

### Bộ cài

```bash
npm run package:macos
```

Tạo `dist/DeepClean-<phiên bản>.dmg` (universal: Apple Silicon + Intel). Mở DMG và kéo Deep Clean vào
Applications. App ký ad-hoc, chưa được Apple công chứng, nên trên máy khác (hoặc khi tải qua mạng) macOS sẽ
chặn lần mở đầu: vào System Settings › Privacy & Security › "Open Anyway". Phát hành rộng cần chứng chỉ
"Developer ID Application" + notarize. `SIGN_IDENTITY="<tên chứng chỉ>"` ký bằng chứng chỉ của bạn thay
vì ad-hoc; `SKIP_BUILD=1` đóng gói bản đã build sẵn.

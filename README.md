# Deep Clean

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

## Bản web ban đầu

App chạy cục bộ để tìm cache, thư mục build và gói cài qua terminal còn sót lại từ quá trình code trên macOS. Giao diện dùng [Photonix](https://www.photonix.dev/) (`@photonix/ultimate` + `@photonix/icons`, link từ `../photonix`).

## Chạy

```bash
npm run setup:web   # lần đầu: cài và build giao diện web
npm run start:web   # mở http://localhost:4377
```

Quét từ terminal, không cần giao diện: `npm run scan`.

## Cách hoạt động

**Quét** (`server/scanner.mjs`)
- Chỉ dùng `readdir`, `lstat`, `access` và `du -skx`, tức là chỉ đọc tên, kích thước và thời gian sửa. Không mở nội dung file nào.
- Bỏ qua iCloud (`~/Library/Mobile Documents`, `~/Library/CloudStorage`), `~/Pictures` (thư viện Photos), `/Volumes` (ổ ngoài) và dữ liệu app sandbox. Không theo symlink, không vượt sang volume khác (`du -x`).
- Thư mục nào macOS trả lỗi quyền (EPERM/EACCES) thì bỏ qua và liệt kê trong tab "Đã bỏ qua".
- Có ba nguồn: cache toàn cục của công cụ (npm, pnpm, Yarn, Homebrew, pip, Xcode, Gradle…), gói và phiên bản cài qua terminal (nvm, `npm -g`, Homebrew, pyenv, DeviceSupport) và thư mục rác trong dự án (`node_modules`, `.next`, `.turbo`, `target`, `build`, `.venv`…). Một thư mục chỉ được nhận là của dự án khi có file đánh dấu đi kèm (vd `package.json`, `Cargo.toml`); app chỉ kiểm tra file đó có tồn tại hay không.

**Phân loại** (`server/rules.mjs`)
- *Có thể xóa an toàn*: công cụ tự tạo lại hoặc tải lại khi cần.
- *Cần xem lại*: có thể mất dữ liệu hoặc cấu hình, phải cài lại thủ công, hoặc thư mục có thể đang được commit hay dùng để deploy.

**Dọn dẹp** (`server/scripts.mjs`)
1. Tick các mục rồi bấm **Tạo script dọn dẹp**. Script được ghi vào `data/scripts/cleanup-*.sh` nhưng chưa chạy, nên chưa có gì bị xóa.
2. Xem lại script, bấm **Dọn dẹp** rồi xác nhận. Chỉ lúc này script mới chạy, và log được lưu thành file `.log` bên cạnh.
- Ưu tiên lệnh clean chính thức của từng công cụ (`npm cache clean --force`, `pnpm store prune`, `brew cleanup`, `cargo clean`, `flutter clean`, `xcrun simctl delete unavailable`…). Chỉ khi công cụ không có lệnh clean thì script mới xóa thư mục (có nhãn "Xóa thư mục"), và chỉ xóa bên trong `$HOME`.
- Mục nào cần lệnh chính thức mà công cụ chưa được cài thì app không tự xóa.

**So sánh** (`server/history.mjs`)
- Mỗi lần quét được ghi vào `data/history.json`. Lần quét sau đọc lại file này, so sánh và đánh dấu các mục **Tăng**, **Mới**, **Giảm**, cùng những mục đã biến mất.

Server chỉ lắng nghe trên `127.0.0.1` và chặn request đến từ trang web khác.

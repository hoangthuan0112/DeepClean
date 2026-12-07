# Deep Clean

Ứng dụng macOS tìm cache, thư mục build và gói cài qua terminal còn sót lại từ quá trình code, rồi tạo script dọn dẹp để bạn xem lại trước khi chạy.

## Hai bản

Deep Clean có hai bản dùng chung một lõi:

| Bản | Nơi chứa | Giao diện |
|---|---|---|
| **native** | repo này, mã nguồn mở | SwiftUI + AppKit chuẩn, không phụ thuộc framework trả phí |
| **Photonix** | [repo riêng tư](https://github.com/hoangthuan0112/DeepClean-Photonix), checkout vào `native/PhotonixEdition/` | dựng bằng PhotonixUI (framework mua bản quyền) |

Repo này tự nó build và chạy được: `scripts/build-macos.sh` ra bản native khi không có
`native/PhotonixEdition/`, và ra bản Photonix khi thư mục đó được checkout vào. CI cũng build
bản native, nên không cần giấy phép hay secret nào.

Lõi quét và luật dọn dẹp nằm ở [`native/DeepCleanCore`](native/DeepCleanCore) — một Swift package
độc lập, ai cũng clone về chạy `swift test` được, không cần giấy phép nào. Phần chung của ứng dụng
(target, ký, Info.plist, cách đánh số phiên bản) ở `native/project.base.yml`; mỗi bản chỉ thêm giao
diện của mình. Project Xcode sinh bằng [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`) nên không có `.xcodeproj` nào trong git.

Phiên bản không sửa tay: `scripts/set-version.sh` lấy `MAJOR.MINOR` từ tag `vMAJOR.MINOR` mới nhất,
`PATCH` và build number từ số commit. Mở phiên bản mới bằng `git tag v1.2 && git push origin v1.2`.

## Ứng dụng macOS native

Bản SwiftUI + AppKit thuần (không thư viện UI ngoài) có trong [`native/`](native/README.md).
Yêu cầu macOS 14+, Xcode và XcodeGen.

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

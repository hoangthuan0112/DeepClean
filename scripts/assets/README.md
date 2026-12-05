# Tài nguyên cho icon ứng dụng

`photonix-illustration-search-accent-dark@3x.png` — bản chép nguyên vẹn của
`…/IllustrationAccentSearch.imageset/SearchDark@3x.png` (288×288, minh hoạ
"Search" tông accent, giao diện tối). Đây là bản app icon đang dùng, vì nền tile
là `backgroundNeutralPrimaryInverse` (#111111).

`photonix-illustration-search-accent-light@3x.png` — bản cho nền sáng, chép từ
`photonix/native/ios/PhotonixUI/Sources/PhotonixUI/Resources/PhotonixIllustrations.xcassets/Accent/IllustrationAccentSearch.imageset/Search@3x.png`
(288×288, minh hoạ "Search" tông accent, giao diện sáng — Figma render chính
thức của `@photonix/illustrations`).

`scripts/create-app-icon.swift` ưu tiên đọc thẳng từ repo photonix cạnh repo này
để luôn khớp bản mới nhất, và quay về dùng bản chép này khi không tìm thấy.
Minh hoạ ấy cũng là logo trong app qua `PhxIllustrationView(.search)`.

Cập nhật khi Photonix xuất lại minh hoạ:

    cp ../../photonix/native/ios/PhotonixUI/Sources/PhotonixUI/Resources/PhotonixIllustrations.xcassets/Accent/IllustrationAccentSearch.imageset/Search@3x.png \
       scripts/assets/photonix-illustration-search-accent-light@3x.png
    cp ../../photonix/native/ios/PhotonixUI/Sources/PhotonixUI/Resources/PhotonixIllustrations.xcassets/Accent/IllustrationAccentSearch.imageset/SearchDark@3x.png \
       scripts/assets/photonix-illustration-search-accent-dark@3x.png

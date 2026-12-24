# Deep Clean for macOS

Ứng dụng **SwiftUI + AppKit thuần**, không dùng thư viện UI bên ngoài, yêu cầu macOS 14 trở lên.
Ứng dụng đóng gói chạy độc lập, không cần Node.js, trình duyệt hay server.

## Build và mở

Từ thư mục gốc:

```bash
npm run build:macos
npm run start:macos
```

Hoặc không dùng npm:

```bash
bash scripts/build-macos.sh
open "dist.noindex/Deep Clean.app"
```

Cần Xcode được chọn bằng `xcode-select` và Swift 5.9+. Không có dependency bên ngoài:
`native/Package.swift` chỉ gồm core, app và kiểm thử. Mở `native/DeepClean.xcodeproj` bằng Xcode để phát triển.

Build script tạo app release, vẽ icon bằng AppKit + SF Symbols (`scripts/create-app-icon.swift`) và ký ad-hoc.
Bản hiện tại phục vụ chạy cục bộ; để phân phối rộng cần Developer ID và notarization.
Không bật App Sandbox vì chức năng quét và các CLI cần truy cập nhiều dự án trong home.

Khi quét từ home, app bỏ qua `~/Desktop`, `~/Documents` và `~/Downloads` (macOS sẽ hiện hộp thoại xin quyền);
dự án trong các thư mục đó được quét khi bạn chọn bằng "Chọn thư mục…". Thư mục sâu hơn 14 cấp được ghi vào
bộ lọc "Đã bỏ qua". Mục có thư mục con không đọc được hiển thị dung lượng "≥" (mức tối thiểu).
Bản Node mặc định của nvm và bản `node` trên PATH không bao giờ được gợi ý gỡ.

## Giao diện

Toàn bộ dùng thành phần chuẩn của macOS, font hệ thống và SF Symbols, tự theo Sáng/Tối và màu nhấn của hệ thống.

**Thanh hành động dưới đáy:** màn tổng quan, danh sách kết quả và Ứng dụng đều có một thanh cố định ở dưới đáy. Bên trái là tóm tắt những gì đã chọn, bên phải là nút chính **Dọn dẹp…** / **Chuyển vào Thùng rác…** (⌘⌫). Lúc đang quét, thanh này chứa nút **Dừng quét** (⌘.). Khi chưa đánh dấu gì, thanh có thêm nút **Đánh dấu mục có thể tạo lại** để chọn nhanh mọi cache và output build an toàn.

**Thanh menu:** `MenuBarExtra` (kiểu cửa sổ) với biểu tượng Deep Clean, bật/tắt trong Cài đặt. Popover hiện:
- Ổ khởi động: % đã dùng, dung lượng trống, sức khỏe ổ theo trạng thái SMART mà macOS theo dõi (`diskutil info -plist`), kèm tên ổ.
- Bộ nhớ: đã dùng theo cách Activity Monitor (app + wired + nén), dung lượng nén, nhãn áp lực bộ nhớ (`kern.memorystatus_vm_pressure_level`).
- Swap: dung lượng đã dùng (`vm.swapusage`), thanh mức tính so với RAM (cam ≥ 25 %, đỏ ≥ 50 %).
- Lần quét gần nhất, nút **Quét máy Mac** (mở cửa sổ chính để theo dõi), tiến độ và nút Dừng khi đang quét.

- Mạng: kết luận, ping và % mất gói của ba chặng, tốc độ tải xuống/lên.

Số liệu máy chỉ làm mới mỗi 3 giây khi popover đang mở; riêng mạng đo ở chế độ nền (tắt được). Cài đặt có ba công tắc để hiện tốc độ, ping và % mất gói dạng chữ cạnh biểu tượng trên thanh menu. Khi bật thanh menu, đóng cửa sổ chính không thoát app; mở lại từ biểu tượng hoặc Dock.

**Bộ nhớ:** RAM đang dùng, phần nén, swap và áp lực bộ nhớ, cùng danh sách ứng dụng đang mở xếp theo bộ nhớ chiếm (cột "Bộ nhớ" của Activity Monitor, cộng cả tiến trình phụ nằm trong bundle như Chrome Helper).
- **Giải phóng RAM** chạy `/usr/sbin/purge` sau hộp thoại mật khẩu quản trị để xả bộ nhớ đệm đĩa, rồi báo RAM và swap giảm bao nhiêu.
- **Thu hồi swap**: macOS chỉ trả swap khi tiến trình giữ nó thoát, nên trang này thoát êm (hoặc thoát rồi mở lại) các ứng dụng đã chọn. Không buộc đóng: ứng dụng có tài liệu chưa lưu sẽ hỏi trước. Deep Clean không bao giờ xóa tệp swap trong `/private/var/vm`.

**Mạng:** cho biết lỗi nằm ở chặng nào, thứ mà Speedtest không nói được.
- Tốc độ đọc từ bộ đếm byte 64-bit của card mạng (`NET_RT_IFLIST2`), không tải thử gì.
- Ping ICMP mỗi 2 giây (mỗi giây khi đang xem) tới router, chặng ngay sau router và 1.1.1.1 (dự phòng 8.8.8.8, 9.9.9.9); % mất gói tính trên 60 lượt gần nhất.
- Chặng giữa tự dò bằng gói TTL 2: địa chỉ nội bộ là **Modem**; nếu router quay số thẳng (hoặc modem chạy bridge và không trả lời) thì đó là nút đầu tiên của **Nhà mạng**. Có thể nhập địa chỉ modem trong Cài đặt.
- Mất gói ở chặng giữa chỉ bị tính là lỗi khi Internet cũng mất gói, vì nhiều router ưu tiên thấp việc trả lời ping.
- Lịch sử từng phút giữ 7 ngày trong `network/` của thư mục dữ liệu, cùng 200 đợt mất gói trên 5 % gần nhất. Xuất CSV hoặc sao chép báo cáo để gửi nhà mạng. Thông báo macOS nhiều nhất 10 phút một lần.

**Ứng dụng:** mặc định chỉ hiện ứng dụng gỡ được (bộ lọc có kèm số lượng). Cột *Dùng lần cuối* lấy từ Spotlight (`kMDItemLastUsedDate`), sắp xếp được để tìm app lâu không dùng. Nhãn *Đang mở* cập nhật theo NSWorkspace. Dung lượng đo các app gỡ được trước.

**Cài đặt** (mục cuối sidebar, ⌘6 hoặc ⌘,): Form nhóm kiểu System Settings với tiêu đề có ô biểu tượng màu — giao diện, màn hình khi mở app (màn bắt đầu hoặc kết quả gần nhất), đơn vị dung lượng (thập phân như Finder hoặc nhị phân), nảy Dock khi quét xong, số lượt quét giữ lại (10/30/100), Xóa lịch sử… (có xác nhận), quét chuyên sâu và mở thư mục dữ liệu app. Không còn cửa sổ Settings riêng: ⌘, và nút bánh răng trên thanh menu mở thẳng trang này.

**Màn hình bắt đầu:** app luôn mở vào màn hình trước khi quét: nút lớn **Quét máy Mac** (Return / ⌘R), link quét một thư mục, và ba ô: dung lượng ổ đĩa khởi động (thanh chuyển cam/đỏ khi gần đầy), lần quét gần nhất (nút **Xem kết quả** mở lại mà không quét lại), phạm vi quét kèm công tắc quét chuyên sâu. Nút ‹ Quay lại (⌘[) ở bên trái thanh công cụ của màn kết quả đưa bạn về màn này.

**Cửa sổ:** `NavigationSplitView` với sidebar Smart Scan, Ứng dụng, Lịch sử quét (badge hiện số mục đã đánh dấu /
ứng dụng đã chọn). Kết quả quét là trang con trong `NavigationStack`, quay lại bằng nút back trên toolbar.

**Toolbar:** toolbar unified chỉ chứa thao tác phụ (quay lại, lọc, quét lại, chi tiết). Lọc loại dữ liệu bằng
segmented control giữa toolbar, lọc phạm vi/dung lượng bằng menu Lọc, tìm kiếm bằng `.searchable` (⌘F).
Toolbar dùng `.toolbar {}` thường, không dùng toolbar tùy biến `.toolbar(id:)`: trên macOS 27, đổi màn hình
giữa các toolbar tùy biến làm AppKit ném `NSToolbarItemViewer's min/max size is nan` và crash app.

**Chọn và đánh dấu:**
- Smart Scan phân biệt *chọn dòng* (highlight, nhiều dòng như Finder) và *đánh dấu để dọn* (checkbox kiểu Music).
  Space đánh dấu/bỏ đánh dấu các dòng đang chọn; checkbox nhóm có trạng thái "một phần" (`NSButton`).
- Inspector (`.inspector`, ⌥⌘I) hiện chi tiết một mục, hoặc tổng hợp khi chọn nhiều mục.
- Ứng dụng: chọn dòng như Finder rồi "Chuyển vào Thùng rác…" (⌘⌫); ứng dụng được bảo vệ chọn được để xem nhưng không bị gỡ.
- Nhấp đúp: mục quét → hiện trong Finder; ứng dụng → mở. Menu chuột phải có Hiện trong Finder, Sao chép đường dẫn…

**Menu và phím tắt:**

| Phím | Lệnh |
|---|---|
| ⌘R / ⌘O / ⌘. | Quét máy Mac / Quét thư mục… / Dừng quét |
| ⌘⌫ | Dọn dẹp… (mục đã đánh dấu) hoặc Chuyển vào Thùng rác… (ứng dụng) |
| Space | Đánh dấu / bỏ đánh dấu dòng đang chọn |
| ⇧⌘D | Bỏ đánh dấu tất cả |
| ⌘1 ⌘2 ⌘3 ⌘4 ⌘5 ⌘6 | Smart Scan, Ứng dụng, Bộ nhớ, Mạng, Lịch sử quét, Cài đặt |
| ⌃⌘S, ⌥⌘I, ⌥⌘T | Hiện/ẩn sidebar, inspector, toolbar |
| ⌘, | Cài đặt |

**Sheet và hộp thoại:** script dọn và gỡ ứng dụng mở trong sheet, nút mặc định/huỷ theo Return/Esc, xác nhận bằng
`confirmationDialog`, lỗi bằng `alert`. Khi quét xong lúc app ở nền, biểu tượng Dock nảy để báo.

## Kiến trúc

- `Sources/DeepClean`: vòng đời ứng dụng, model trên main actor và giao diện.
- `Sources/DeepCleanCore`: scanner, quy tắc, tiến trình CLI, lịch sử và script.
- `Tests/DeepCleanCoreTests`: kiểm thử bằng dữ liệu tạm, không dọn dữ liệu thật.
- `Sources/DeepCleanCore/Resources/rules.json`: đủ 45 global + 32 project rules.

`rules.json` là nguồn quy tắc duy nhất — sửa trực tiếp file này khi thêm/đổi quy tắc. Những quy tắc node_modules có
lockfile được đánh giá lại trong Swift; gói npm global, nvm, pyenv, Homebrew,
DeviceSupport và XDG cache được thu thập trực tiếp từ hệ thống.

`Sources/DeepCleanCore/Installed.swift` thu thập model AI và công cụ CLI cài qua terminal, mỗi mục kèm
lệnh gỡ chính thức nếu công cụ có:

| Nguồn | Từng mục | Cách gỡ |
|---|---|---|
| Ollama | mỗi model trong `ollama list` (Ollama phải đang chạy) | `ollama rm <model>` |
| LM Studio | `~/.lmstudio/models/<publisher>/<repo>` | xóa thư mục (LM Studio không có lệnh gỡ) |
| GPT4All | file `.gguf`/`.bin` trong `~/Library/Application Support/nomic.ai/GPT4All` | xóa file |
| Hugging Face / MLX | mỗi repo trong `~/.cache/huggingface/hub` (giữ nguyên token) | xóa thư mục repo |
| pipx, uv tool | mỗi venv / tool | `pipx uninstall`, `uv tool uninstall` |
| cargo install | mỗi crate trong `cargo install --list` | `cargo uninstall` |
| go install | mỗi binary trong `~/go/bin` | xóa file (Go không có lệnh gỡ) |
| pnpm -g, bun -g | mỗi gói cấp cao nhất | `pnpm remove -g`, `bun remove -g` |
| conda | mỗi môi trường trong `envs/` | `conda env remove -n` |

Thư mục ẩn trong home (và `~/.local/share/*`) lớn hơn 200 MB mà chưa có quy tắc được báo kèm hướng dẫn
gỡ (vd `~/.gemini` → Gemini CLI), nhưng không bao giờ được đưa vào script dọn.

Cache chưa có quy tắc riêng được nhận diện theo vị trí và cấu trúc (`ExtraCaches.swift`): thư mục cache của
mọi app Electron/Chromium trong `Application Support` (nhận ra nhờ `Code Cache` hoặc `GPUCache`), và mọi
thư mục con đủ lớn của `~/Library/Caches`. Quét chuyên sâu thêm cache của app sandbox
(`Containers/*/Data/Library/Caches`), module cache của clang và bản sao ứng dụng `*.code_sign_clone`
trong `/var/folders`. Lịch sử phiên của các trợ lý AI (Claude Code, Codex, Antigravity) chỉ được báo dung
lượng kèm hướng dẫn: không tái tạo được nên không bao giờ nằm trong script dọn.
Test dùng `ToolEnvironment` giả nên không gọi CLI thật trên máy.

Scanner chạy ngoài main actor, không theo symlink và không đi sang volume khác.
Bỏ qua Library ngoài các đường dẫn đã liệt kê trong quy tắc và các vị trí cache nêu trên, Photos, iCloud
và media. Có thể dừng quét sau tác vụ hiện tại; một lệnh đo `du`
có timeout tối đa 10 phút. Quét thư mục chỉ quét thư mục đã chọn trong home,
không bổ sung cache toàn cục.

## Dọn dẹp và lịch sử

### Applications

Liệt kê các bundle `.app` trong `/Applications`, `~/Applications` và các thư mục ứng dụng hệ thống,
kể cả thư mục con (tối đa 5 cấp). Không duyệt helper bên trong bundle, symlink, volume khác hay toàn bộ ổ đĩa.
Danh sách dùng `PhxList` / `PhxListItem`, có tìm kiếm, bộ lọc và chọn nhiều ứng dụng.
Icon lấy trực tiếp từ AppKit và được cache; có sắp xếp theo tên hoặc dung lượng.
Dung lượng bundle được đo bằng `du -skx` ở nền và cập nhật trên từng dòng; chưa bao gồm
cache và dữ liệu trong Library. Lỗi đo hiển thị “Không đo được”, không thay bằng 0.
Ứng dụng hệ thống và Deep Clean đang dùng được bảo vệ.

**Rà dữ liệu liên quan** tạo danh sách bundle, preferences, cache, logs, saved state,
HTTP storage, WebKit và sandbox container khớp chính xác bundle ID trong Library của người dùng,
rồi mở rộng sang:

- tác vụ nền trong `~/Library/LaunchAgents`, `/Library/LaunchAgents` và `/Library/LaunchDaemons` mang bundle ID
  của app hoặc chạy chương trình bên trong app (được `launchctl bootout` trước khi gỡ);
- Group Containers mà app khai báo trong chữ ký (`codesign --entitlements`); nhóm còn app khác dùng thì giữ;
- thư mục cache, tạm và bản sao chữ ký của người dùng trong `/var/folders` mang đúng bundle ID;
- helper trong `/Library/PrivilegedHelperTools`, dữ liệu `/Library/...` khớp bundle ID, liên kết trong
  `/usr/local/bin` trỏ vào app và biên nhận gói cài (`pkgutil --forget`);
- những gì Homebrew Cask ghi nhận app để lại (`Resources/cask-leftovers.json`, sinh bằng
  `scripts/update-cask-leftovers.py`; chỉ lấy đường dẫn, nhãn launchd và mã gói, không bao giờ chạy lệnh
  từ danh mục).

Các mục chỉ khớp tên, hồ sơ ứng dụng, thư mục ẩn `~/.<tên app>` và mục trong danh mục không mang bundle ID
cần chọn thủ công. Nếu còn bản cài dùng cùng bundle ID, dữ liệu liên quan được giữ lại. Mục ngoài home chỉ
được nhận khi là con trực tiếp của một thư mục hệ thống trong danh sách cho phép; chúng gom vào một script
chạy qua hộp thoại mật khẩu quản trị của macOS và bị xóa hẳn, không vào Thùng rác. Không đụng tới Keychain,
dữ liệu của người dùng khác hay system extension. Sau khi gỡ, quyền riêng tư của app được đặt lại bằng
`tccutil reset All`.

**Tìm phần sót lại** liệt kê dữ liệu mang bundle ID mà không ứng dụng nào còn dùng — kể cả app nằm ngoài
`/Applications` mà Spotlight biết. Chỉ sandbox container, Application Scripts, saved state và tác vụ nền
trỏ tới chương trình không còn tồn tại được chọn sẵn, và chỉ khi không còn app nào cùng nhà phát triển;
phần còn lại cần xem trước. Dùng chung màn hình xem trước và các bước kiểm tra của việc gỡ.

Sau khi duyệt và xác nhận, ứng dụng phải đóng trước khi gỡ. App kiểm tra lại bundle ID,
inode và đường dẫn thật; dùng `NSWorkspace.recycle` chuyển bundle vào Thùng rác trước,
chỉ tiếp tục gỡ dữ liệu khi bundle tương ứng đã chuyển thành công. Lỗi từng phần được ghi
trong kết quả; ngoài script quản trị nêu trên, file không đủ quyền được giữ lại. Có thể khôi phục thủ công
từ Thùng rác. Dung lượng chỉ được giải phóng khi người dùng dọn Thùng rác.
Nhật ký và ánh xạ vị trí Thùng rác lưu tại `uninstalls/uninstall-UUID.json` trong thư mục dữ liệu app.

### Smart Scan

1. Chọn mục, đọc tác động trong bảng chi tiết.
2. Chọn **Xem script dọn dẹp**: chỉ ghi file, chưa chạy.
3. Chọn **Chạy dọn dẹp** và xác nhận để thực thi.
4. Đọc output trực tiếp; app tự quét lại sau khi hoàn tất.

Quét và dọn không chạy đồng thời. Script ưu tiên các lệnh cần CLI dự án trước
khi xóa node_modules, gộp lệnh trùng và bỏ thao tác xóa thư mục con nếu đã chọn
xóa thư mục cha. Kiểm tra lại đường dẫn và symlink trước khi chạy.
Xóa thư mục thủ công chỉ được thực hiện bên trong home; script kiểm tra thêm
đường dẫn cha thực ngay trước khi gọi rm. Không có cơ chế chống một tiến trình
khác cố ý thay đường dẫn ở đúng thời điểm giữa kiểm tra và xóa.

Lệnh clean chính thức có thể dọn nhiều output liên quan hơn một mục đã tick.
Dung lượng hiển thị loại phần chồng lấn cha/con, nhưng không trừ hard link hay
ước tính phần prune giữ lại; không cam kết đây là số byte sẽ giải phóng.

Dữ liệu lưu tại `~/Library/Application Support/Deep Clean/`:

- `history.json`: tối đa 30 lần quét, so sánh tăng/giảm và mục mới.
- `scripts/cleanup-UUID.sh` và `.log`: script đã xem và output chạy. Ổ đĩa đầy, không ghi được thì vẫn dọn, chỉ không lưu lại hai tệp này.

## Kiểm thử

```bash
swift test --package-path native
"dist.noindex/Deep Clean.app/Contents/MacOS/DeepClean" --self-check
```

52 test cho DeepCleanCore: quy tắc quét, kế hoạch dọn, gỡ ứng dụng, lịch sử (giới hạn, xóa), đơn vị dung lượng,
và số liệu thanh menu (`SystemMetricsTests`: parse `diskutil` plist, ánh xạ SMART, công thức bộ nhớ kiểu
Activity Monitor, swap so với RAM, đọc số liệu thật của máy).

**CI:** `.github/workflows/macos.yml` chạy trên `macos-15` mỗi lần push lên `main`, mỗi pull request hoặc chạy tay:
unit test → build app → `--self-check` → `--render-preview` → kiểm thử điều hướng trong cửa sổ thật
(`--ui-test-navigation`, giới hạn 90 giây). Ảnh preview và app được đính kèm làm artifact.

`--preview` khi chạy binary hiển thị dữ liệu minh họa để kiểm tra bố cục;
các mục minh họa không thể dọn. Mở ứng dụng bình thường để dùng dữ liệu thật.

`--render-preview` xuất 20 ảnh offscreen của view hierarchy (màn hình, Settings và 2 sheet) ở light/dark,
tới `/private/tmp/deep-clean-ui-preview/`; không chụp màn hình người dùng và không chạy dọn/gỡ.
Thêm `--compact` để kiểm tra bố cục ở kích thước nhỏ.

`--preview --ui-test-navigation -ApplePersistenceIgnoreState YES` mở cửa sổ thật với dữ liệu minh họa,
tự mở kết quả, đi vào từng danh mục rồi quay lại, chuyển sang Ứng dụng, sau đó thoát với mã 0.
Dùng để bắt lỗi crash khi điều hướng (toolbar, NavigationStack) mà không cần bấm tay.

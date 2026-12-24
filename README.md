# VCAM iOS — tiến độ và ghi chú bàn giao

**Cập nhật 24/12/2026 · iOS 15 · phiên bản 0.2.27 (build 27) · bản trước trên main: [7f13a45](https://github.com/vinguoianhyeulaem-droid/vcam-ios/commit/7f13a45f371b5c393b2728937ace0a52b15fc4b5).**

## Di chuyển nhãn camera (0.2.26)

Kéo trực tiếp nhãn **VCAM · Camera trước/sau**, thả ở đâu nhãn ở đó trong vùng an toàn. Vị trí được nhớ riêng cho từng app target và tự điều chỉnh khi xoay máy hoặc đổi ống kính. **Chạm hai lần** vào nhãn để đưa về giữa phía trên. Chỉ vùng nhãn nhận thao tác; nếu che nút camera, kéo nhãn sang bên.

## Chỉ thay ảnh khi chụp (0.2.27)

Chọn một ảnh dễ nhận biết, vào **☰ → Bật PreviewLayer**, mở lại **☰ → Chỉ thay ảnh khi chụp**. Dấu ✓ là đang bật. Tùy chọn mặc định tắt, được lưu riêng và chỉ có hiệu lực khi PreviewLayer bật. Vẫn dùng một ảnh, không tự chuyển.

- Bản 0.2.26 chỉ gỡ lớp ảnh trên PreviewLayer. Bản 0.2.27 còn xóa khung VCAM đã lưu trong bộ nhớ và trả video thật cho VideoDataOutput, kể cả với `layer=0 data=1`. Bỏ dấu ✓ hoặc tắt PreviewLayer để khôi phục luồng video VCAM.
- **Giới hạn:** đường chụp ảnh tĩnh AVFoundation vẫn nhận JPEG VCAM. App tự lấy khung video để lưu có thể lưu ảnh camera thật. Xem trước bằng camera thật không đảm bảo ảnh đã lưu là ảnh VCAM.
- **Kiểm tra:** đóng hẳn và mở lại target sau khi nâng cấp. Tìm `VideoDataOutput · native frame → delegate` hoặc `PreviewLayer · native preview`, di chuyển máy rồi chụp một lần. Tìm `next reply=OK` và `still JPEG prepared` rồi mở ảnh đã lưu để đối chiếu. Bỏ dấu ✓, giữ nguyên ảnh đang chọn và kiểm tra preview VCAM trở lại.

## PreviewLayer đơn ảnh (0.2.24)

Bật **☰ → Bật PreviewLayer** để dùng một ảnh cố định cho các target đã chọn. VCAM ẩn hai dòng **Chọn nhiều ảnh** và **Tự chuyển ảnh sau khi chụp**, chỉ cho chọn một ảnh mỗi lần. Chụp hoặc lưu không làm chuyển ảnh.

Nếu đang có bộ nhiều ảnh, VCAM dùng ảnh viền xanh và giữ lại danh sách cùng vị trí từng target. Ảnh nhập thay thế trong PreviewLayer là ảnh tạm, không ghi đè bộ cũ. Tắt PreviewLayer để khôi phục bộ cũ và các công tắc. Nếu ban đầu không có bộ ảnh, tiếp tục dùng ảnh vừa chọn.

**☰ → Bật PreviewLayer / Tắt PreviewLayer**. Mặc định tắt, lưu chung cho các target đã chọn. Với target chỉ dùng VideoDataOutput như lần thử bên dưới, nên để tắt. Khi bật, [VCPreviewLayer.h](tweak/VCPreviewLayer.h) chỉ thêm lớp ảnh khi có kết nối PreviewLayer hoạt động và JPEG hợp lệ. Hook bố trí lại ảnh theo kích thước, kiểu co giãn và chế độ phản chiếu của layer. Tắt sẽ gỡ lớp ảnh; hook đã nạp chỉ gọi xử lý gốc khi không còn lớp ảnh.

Đây là lớp hiển thị, không sửa dữ liệu ảnh chụp hoặc tự tăng vị trí. Các đường chụp và VideoDataOutput vẫn xử lý như trước. Khi app dùng cả hai, chúng đọc cùng vị trí; không suy ra ảnh lưu từ nội dung màn hình.

**Kiểm tra trên máy:** chọn ảnh 2/3 rồi bật PreviewLayer. Xác nhận chỉ hiện ảnh 2 ở dạng đơn, lưu hai lần vẫn giữ ảnh đó. Thay ảnh, mở lại VCAM rồi tắt PreviewLayer: bộ ba ảnh và viền ở ảnh 2 phải trở lại. Với target có `active layer=1`, tìm `PreviewLayer ready` và kiểm tra khi xoay máy, đảo camera.

**Đo lúc mở camera:** tweak bắt đầu lấy JPEG khi app đăng ký delegate video và xác nhận lại token trước khi dựng frame. Daemon ghi nhật ký trên hàng đợi riêng. So sánh vài lần mở mới: `preview timing` báo `lock` (chờ khóa phía tweak) và `IPC` (gửi, chờ và nhận phản hồi). `preview prefetched` cho biết đã lấy trước JPEG. Đo đến `preview → video delegate`, không chỉ nhìn thời gian daemon trả lời. Chưa đo lại trên iPhone.

## Nhận diện đường preview (0.2.22)

**Kiểm thử 24/12, 18:30–18:31:** cả hai lần đo trên target camera đều thấy `layer=0 data=1`. Hai lần lưu chuyển 1 → 2 → 3, đều có `new frame delivered`. Sau khi tweak nạp lại, vị trí vẫn là ảnh 3. Chưa có lý do thêm hook PreviewLayer cho luồng này.

**Cần theo dõi:** khi chưa có cache, tweak nhận JPEG sau 6.016 ms (khoảng 6 giây), trong khi daemon ghi 368 ms. Hai lần chuyển trong phiên chỉ mất 181 ms và 140 ms để nhận JPEG. Chưa xác định phần thời gian chờ còn lại; nếu lặp lại, đo riêng thời gian chờ khóa IPC và thời gian gửi/nhận.

Bật VCAM, chọn target có ảnh, xóa nhật ký rồi đóng hẳn và mở lại target. Mở camera ít nhất 2 giây, thử đảo camera rồi vào **☰ → Nhật ký chuyển ảnh** tìm `preview routes`. Ví dụ:

`preview routes · AVCaptureVideoPreviewLayer=1 · AVCaptureVideoDataOutput=1 · active layer=1 data=1`

Hai số đầu là số kết nối của từng loại trong phiên camera. Hai số sau là số kết nối đang bật và hoạt động tại thời điểm kiểm tra. Ví dụ trên có cả hai đường, không khẳng định app đang hiển thị đường nào. Nếu cả hai bằng 0, chưa thấy kết nối tương ứng tại thời điểm đọc. Không có dòng log khác với kết quả 0/0.

Tweak đọc cấu hình khi mở phiên, sau khi đổi cấu hình và kiểm tra lại sau khoảng 1 giây. Chỉ ghi khi có kết quả mới trong phiên, không ghi từng frame. Lớp gắn muộn hơn có thể chưa được ghi nhận cho đến lần kiểm tra tiếp theo.

## Giao diện VCAM

Mở **☰ → Giao diện** và chọn **Sáng**, **Tối** hoặc **Theo điện thoại** (mặc định). Dấu ✓ cho biết lựa chọn đang lưu. VCAM đổi ngay và nhớ khi mở lại. Chọn Theo điện thoại để tự đổi cùng iOS, kể cả khi đang mở app. Không đổi giao diện app target.

## Camera trước/sau trên app target

- Bỏ chế độ “Chỉ thay ảnh khi chụp”. VCAM thay cả preview và ảnh chụp như 0.2.17. Bản nâng cấp bỏ qua công tắc cũ, giữ danh sách ảnh, vị trí và tùy chọn tự chuyển.
- Khi VCAM bật, đã có ảnh và camera của target đang chạy, nhãn **VCAM · Camera trước** hoặc **VCAM · Camera sau** hiện ở vị trí đã lưu, có thêm tên ống kính nếu nhận diện được. Nhãn không tự tắt sau 2 giây và không được ghép vào ảnh.
- Kiểm tra: mở camera hơn 5 giây, đổi sau → trước → sau, xoay máy, chụp rồi kiểm tra ảnh và vị trí tiếp theo. Nhãn phải cập nhật tại chỗ, không che thao tác. Khi dừng camera, đưa app xuống nền hoặc tắt VCAM, nhãn phải ẩn.

**Lý do bỏ chế độ cũ:** log 0.2.19 lúc 17:54 ghi nhận 3 lần PhotoKit tạo ảnh, nhưng không có yêu cầu lấy ảnh VCAM trước khi đóng dấu. Không còn mã nguồn app chụp để tích hợp. Không dùng riêng tín hiệu lưu PhotoKit để tăng vị trí khi chưa gửi frame VCAM.

**Log 0.2.16 lúc 14:08:** PhotoKit báo lưu thành công, STORE chuyển 1 → 2/3. Cả 5 lần tạo JPEG ảnh 2 đều có `decode + encode JPEG` nhưng không thấy `write JPEG` hay `ready`. Chưa đủ dữ liệu để kết luận daemon bị hệ thống dừng hay thiếu RAM.

**Bản 0.2.17:** VCAM chuẩn bị JPEG lần lượt trước khi đưa ảnh mới vào danh sách. Nhập ảnh có thể lâu hơn, nhưng daemon chỉ đọc JPEG có sẵn. Sau nâng cấp, mở VCAM và đợi xử lý ảnh cũ còn thiếu JPEG, không cần nhập lại. Kiểm tra `[VCAM JPEG] migrate 2 ready` nếu ảnh 2 chưa có JPEG. Chọn ảnh 1, chụp hai lần, kiểm tra target hiện lần lượt ảnh 2 và 3. Nếu thấy `waiting-for-vcam-jpeg`, tìm dòng `failed` theo số ảnh. Dòng `[DAEMON] 0.2.17 start pid=...` giúp nhận biết daemon khởi động lại.

## Chọn gói cài đặt

[GitHub Actions](https://github.com/vinguoianhyeulaem-droid/vcam-ios/actions) chỉ build **Rootless arm64** khi push hoặc chạy thủ công. Tải artifact `VCAM-iOS-rootless`, giải nén để lấy DEB `iphoneos-arm64`. Workflow vẫn kiểm tra kiến trúc gói và từng binary.

**Tạm dừng RootHide arm64e (24/12/2026):** bản build trực tiếp bị báo văng khi mở và mất thêm thời gian build. Với RootHide, tạm dùng patch trên thiết bị để chuyển đổi gói Rootless trước khi cài. Chưa xác minh gói chuyển đổi khắc phục lỗi văng. Đã giữ [script chuẩn bị](scripts/prepare-roothide.sh) và chú thích phần cấu hình RootHide trong [workflow](.github/workflows/build.yml) để có thể bật lại.

**Lịch sử:** trên 0.2.13, VCAM hiện 3/3 nhưng target đứng ở ảnh 2. Bản 0.2.14 tách hàng đợi báo lưu và bổ sung kiểm tra sau 350 ms và 1 giây.

**Đọc log 0.2.14:** `frameSaved sent` chỉ báo gửi, không xác nhận đổi ảnh. Sau `[STORE]` tìm `[DAEMON] preview request after save` → `preview reply` (số ảnh, byte, thời gian) → `[TWEAK] preview JPEG ... received` → `preview ready` → `preview → video delegate`.

Sau lần chụp thứ hai, giữ màn hình camera mở ít nhất 3 giây. Dòng `check +1s` so sánh ảnh đã lưu, ảnh đã dựng và ảnh chuyển vào delegate. Nếu vẫn dựng ảnh cũ, tweak yêu cầu lại JPEG một lần, không tăng cursor. Nếu ảnh mới đã dựng nhưng chưa chuyển cho delegate, xem `inputAge` và `deliveryAge` (giây từ khung đầu vào và khung gửi gần nhất). `pending=1` nghĩa là đã có yêu cầu preview đang chờ hoặc xử lý. Kiểm tra này không thể giải phóng một lời gọi IPC bị treo vĩnh viễn.

## Lấy nhật ký chuyển ảnh

1. Cài bản mới, đóng hẳn rồi mở lại app target để nạp tweak mới. Trong VCAM bật tự chuyển, chọn ảnh 1 trong ít nhất 3 ảnh khác nhau.
2. Mở **☰ → Nhật ký chuyển ảnh**, bấm thùng rác để xóa log cũ (không xóa ảnh). Mở target, chụp 2 lần cách nhau khoảng 2 giây, ghi lại ảnh nào đã lưu và preview sau mỗi lần.
3. Quay lại màn hình nhật ký, bấm làm mới rồi **Sao chép log**. Log giữ 200 dòng gần nhất trên máy, có bundle ID, trạng thái và số ảnh, không ghi nội dung ảnh hay token. Rà lại bundle ID trước khi chia sẻ.

| Dấu hiệu | Cần đối chiếu |
|---|---|
| Có preview nhưng không có `capture request`, `still callback`, `PhotoKit begin` hoặc `frameSaved event` | Chưa thấy sự kiện qua các đường đang theo dõi. Kiểm tra API lưu thật của app và đường IPC; không suy ra chắc chắn app chưa chụp. |
| `PhotoKit begin` nhưng không có `frameSaved` | Xem lý do lọc, tuổi frame, `success` và `photo`. |
| `[STORE] ... next 1 → 2/3` hoặc `frameSaved 1 → 2/3` | Daemon đã lưu vị trí mới. Nếu vẫn 1 → 1, xem lý do giữ hoặc mã lỗi ở cuối dòng. |
| Cursor đã đổi nhưng ảnh chưa đổi | Tìm `preview retry`, `preview ready`, `preview → video delegate` và `[VCAM] Viền chọn`. Dựng xong không đồng nghĩa target đã hiển thị. |

Thời gian đầu dòng là lúc ghi log. Dòng tweak gửi bất đồng bộ, có thể đến sau dòng store; so sánh `t=` (giây từ lúc máy khởi động) để xem thứ tự phát sinh. Nếu IPC mất hoàn toàn, dòng tweak có thể chỉ có trong log hệ thống với tiền tố `[VCAM_IOS]`.

## Kiểm tra nhanh

| Thao tác | Kết quả mong đợi |
|---|---|
| Bật VCAM, chọn đúng app target, bật nhiều ảnh và tự chuyển. Nhập 3 ảnh dễ phân biệt A, B, C. Chọn C bằng tay. | Target nhận C, VCAM viền xanh ở ô 3. Trước đây có lúc chỉ nhận A, B. |
| Chụp C, quay về VCAM rồi mở lại target. | VCAM chọn A (1/3), target hiện A. Chỉ đổi app hoặc xem preview không được nhảy thêm. |
| Chụp tiếp A rồi B. Tắt tự chuyển và chụp C hai lần. | Khi bật: A → B → C, mỗi lần đúng một bước. Khi tắt: giữ C. |
| Đang ở B, thêm D, E. Thử cả chọn B bằng tay và tự chuyển từ A. | Thứ tự A–E, vẫn chọn **B** (2/5), target vẫn nhận B. Chỉ B có viền xanh, không tô xanh ô thêm ảnh hoặc ảnh đang nhập. Mỗi ảnh đã lưu có nút × đỏ. |
| Mở VCAM sau nâng cấp, đợi chuẩn bị xong, chụp A → B rồi tắt VCAM. | B có JPEG ngay khi đổi ảnh, không cần mở trình sửa. Khi tắt, trả camera thật. |

Khi báo lỗi, ghi **phiên bản đã cài**, ảnh thực sự lưu, ảnh trên preview và số ô đang chọn khi quay lại VCAM.

## Nếu vẫn không chuyển

1. **Xác định sự kiện.** [Capture.m](tweak/Capture.m) gọi `next` khi xử lý ảnh tĩnh. Nếu app lấy frame video rồi đóng dấu thời gian, đường này có thể không chạy. Bản mới theo dõi giao dịch PhotoKit tạo ảnh thành công và gửi `frameSaved`. Nếu app tự lưu file, có thể dùng [VCFrameCapture.h](shared/VCFrameCapture.h): giữ `VCFrameToken(sample)` của frame được chọn, gọi `VCFrameSaved(token)` khi lưu thành công.
2. **Phân biệt mất sự kiện với lỗi giao diện.** Tìm log `[VCAM_IOS]` của target và daemon: `frameSaved`, `next bundle=`, `preview refreshed`. Đối chiếu `cursors[bundle]` trong `/var/mobile/Library/VCAMIOS/state.plist` trước và sau khi chụp. Chỉ số trong file tính từ 0, trên màn hình từ 1. Nếu cursor không đổi, kiểm tra sự kiện, công tắc, bundle và lỗi IPC. Nếu cursor đổi nhưng viền xanh không đổi, kiểm tra phần đồng bộ giao diện.
3. **Giới hạn hiện tại.** PhotoKit suy đoán dựa trên frame gần nhất (dưới 1,5 giây) và bỏ qua 5 giây sau yêu cầu ảnh tĩnh để hạn chế đếm đôi. Có thể bỏ sót lần lưu muộn hoặc nhận nhầm một ảnh khác được lưu khi camera đang mở. Token cũ bị từ chối với `stale-frame`. Không dùng việc mở lại VCAM làm tín hiệu chụp.
4. **Nếu ô ảnh đen**, bật “Bật log trên ảnh” và xem “Nhật ký nhập ảnh”. So sánh thumbnail với ảnh trong trình chỉnh sửa trước khi kết luận mất file.
5. **Nếu hiện camera thật khi chuyển ảnh**, tìm log `preview retry` và `preview refreshed`. Lỗi IPC, ảnh thiếu hoặc dựng ảnh thất bại không còn xóa preview đang hoạt động. Khi lỗi kéo dài, ảnh cũ có thể đứng lại. Bản sửa này áp dụng cho luồng video đã nhận preview, không phải khung đầu tiên khi mở camera hay đường chụp ảnh tĩnh.

## Mã nguồn và kiểm thử

- [VCController.m](app/VCController.m): nhập, lưới, chỉnh sửa, xóa, đồng bộ viền chọn khi trở lại ứng dụng.
- [VCStore.m](shared/VCStore.m): lưu ảnh, chuẩn bị JPEG, chọn thủ công và cursor riêng từng target. [Daemon](daemon/main.m) xử lý IPC. `preview` chỉ đọc; `next` và `frameSaved` có thể chuyển ảnh. VCAM hiển thị vị trí của target vừa chuyển gần nhất.
- [VCImageIO.h](shared/VCImageIO.h): giải mã, sửa hướng và xử lý ảnh đen. Thumbnail và JPEG cho target được tạo riêng.
- **Kiểm thử:** trên macOS chạy `sh tests/run-store-tests.sh` để chạy [test kho ảnh](tests/store_image_test.m). Test này không mô phỏng hook PhotoKit hay giao diện iPhone. Máy Windows hiện tại chưa chạy được bộ test dùng Apple SDK.
- **Build:** [Workflow](.github/workflows/build.yml) đóng gói DEB, không chạy bộ test kho ảnh. Chưa xác minh bản 0.2.27 trên iPhone.

## Nhật ký thay đổi — mới nhất trước

| Ngày | Commit | Thay đổi |
|---|---|---|
| 24/12/2026 | 0.2.27 | Khi bật cả PreviewLayer và chỉ thay lúc chụp, trả camera thật cho cả hai đường preview. |
| 24/12/2026 | 0.2.26 | Kéo nhãn camera tự do, lưu vị trí riêng từng target, chạm hai lần để đặt lại. |
| 24/12/2026 | 0.2.25 | Thêm tùy chọn xem camera thật trên PreviewLayer và giữ đường chụp ảnh tĩnh VCAM. |
| 24/12/2026 | 0.2.24 | PreviewLayer chỉ dùng một ảnh, ẩn hai tùy chọn và khôi phục bộ ảnh cũ khi tắt. |
| 24/12/2026 | 0.2.23 | PreviewLayer tùy chọn, tải trước JPEG, ghi log nền và đo thời gian chờ khóa/IPC. |
| 24/12/2026 | 0.2.22 | Ghi số kết nối PreviewLayer và VideoDataOutput trong Nhật ký chuyển ảnh. |
| 24/12/2026 | 0.2.21 | Thêm menu giao diện sáng, tối, theo điện thoại và lưu lựa chọn. |
| 24/12/2026 | 0.2.20 | Bỏ chế độ chỉ thay lúc chụp. Đổi popup trước/sau thành nhãn nổi trong phiên camera. |
| 24/12/2026 | 0.2.19 | Bổ sung log nạp tweak, mở target, video thật và lưu PhotoKit khi chưa có token ảnh tĩnh. |
| 24/12/2026 | 0.2.18 | Thêm chế độ chỉ thay lúc chụp, API lấy JPEG trước khi đóng dấu và xác nhận sau lưu. Sửa kích thước ô khi lưới tạm thời quá hẹp. |
| 24/12/2026 | 0.2.17 | Tạo JPEG trong VCAM trước khi nhập, bổ sung JPEG thiếu cho ảnh cũ và ghi PID daemon. |
| 24/12/2026 | 0.2.16 | Chuẩn bị JPEG nền, tránh chờ khóa khi tải preview, ghi log các bước và kiểm thử tranh chấp khóa. |
| 24/12/2026 | 0.2.15 | Thêm job RootHide arm64e song song với rootless arm64, kiểm tra DEB và kiến trúc Mach-O. |
| 24/12/2026 | 0.2.14 | Tách báo lưu khỏi hàng đợi preview, thêm log gửi/nhận JPEG và test hai lần lưu với ảnh chưa chuẩn hóa. |
| 24/12/2026 | 0.2.13 | Nhật ký chuyển ảnh riêng cho tweak, daemon và giao diện VCAM; có làm mới, sao chép và xóa. |
| 24/12/2026 | 0.2.12 | Thêm vào cuối giữ vị trí từng target, chỉ viền xanh ảnh được chọn; giữ preview trong lúc chờ khung thay thế. |
| 24/12/2026 | `23895bd` | Bổ sung nhận diện lưu ảnh PhotoKit; thêm ảnh chọn ảnh mới đầu tiên thay vì giữ ảnh cũ; hiện nút × đỏ. |
| 23/12/2026 | `e1d9bcd` | Đồng bộ viền xanh, số thứ tự và cuộn tới ảnh kế tiếp khi quay lại VCAM. Không tự tạo sự kiện chụp. |
| 23/12/2026 | `44b586d` | Chuẩn bị JPEG trước khi chọn thủ công; giữ vị trí ô cũ lúc thêm ảnh; thêm tín hiệu lưu frame từ app kiểm thử. |
| 22/12/2026 | `17bdb42` | Thêm điều khiển thumbnail và công tắc tự chuyển sau khi chụp. |
| 22/12/2026 | `6fd0c54`, `cece3da` | Ưu tiên ảnh gốc hiện có, tách nhập ảnh, tạo thumbnail và chuẩn hóa JPEG; tối ưu cập nhật preview. |
| Trước đó | `00836bc`, `ff3fcf2` | Cập nhật preview trực tiếp và bổ sung cách nhập dự phòng qua PhotoKit. |

**Cách cập nhật:** sau mỗi đợt sửa, cập nhật phần đầu và thêm một dòng nhật ký. Ghi riêng kết quả build, test và phản hồi iPhone; chỉ đánh dấu hết lỗi khi đã kiểm chứng. Khi hành vi thay đổi, sửa cả bảng kiểm tra nhanh.

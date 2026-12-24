# VCAM iOS — tiến độ và ghi chú bàn giao

**Cập nhật 24/12/2026 · iOS 15 · phiên bản 0.2.19 (build 19) · bản trước trên main: [f522ac0](https://github.com/vinguoianhyeulaem-droid/vcam-ios/commit/f522ac0630f5fe70687a1f1767d32136b29ee6c4).**

**Log 0.2.18 lúc 16:10:** cả 3 JPEG đã sẵn sàng, vị trí vẫn 1/3. Không thấy sự kiện target. Bản cũ chỉ ghi khi đã có preview lưu sẵn và có thể chưa theo dõi PhotoKit trong chế độ chỉ thay lúc chụp. Không thể kết luận tweak chưa nạp từ log này.

**Kiểm tra 0.2.19:** chọn target trước, xóa log rồi đóng hẳn và mở lại target, chụp và lưu một lần.

1. Tìm `hooks installed` hoặc `target active`. Nếu cả hai đều thiếu, kiểm tra target đã chọn, phiên bản tweak đã nạp và kết nối daemon.
2. `live video → delegate` xác nhận đã gửi video thật trong chế độ chỉ thay khi chụp. Đây không phải tín hiệu nhấn chụp.
3. Tìm `capture request` hoặc `still capture request` cho ảnh tĩnh, `shutter snapshot: ready` cho app lấy frame có tích hợp. Nếu chỉ thấy `PhotoKit saved without still token` mà không có yêu cầu chụp, kiểm tra đoạn xử lý nút chụp bên dưới. Log PhotoKit này chỉ để đối chiếu, không tự chuyển ảnh. Với app đã tích hợp, cần có thêm `frameSaved` sau khi lưu.

## Chỉ thay ảnh khi chụp

Công tắc chung cho các target đã chọn, mặc định **tắt** (giữ cách thay cả preview). Khi bật, daemon ngừng cấp JPEG cho preview, tweak bỏ khung đã lưu và trả video camera thật. Bật/tắt không đặt lại vị trí đang chọn.

- **Ảnh tĩnh qua AVFoundation:** tweak trả ảnh VCAM trong callback chụp. Chỉ tự chuyển khi PhotoKit lưu thành công JPEG tương ứng hoặc cùng CGImage. Tweak theo dõi lần chụp gần nhất trong 60 giây. Ảnh đã mã hóa lại, đóng dấu hoặc lưu riêng cần xác nhận từ ứng dụng.
- **App tự lấy frame video rồi đóng dấu:** chỉ cài DEB không đủ. Nếu app không tích hợp, nó sẽ lưu frame camera thật. Thêm [VCFrameCapture.h](shared/VCFrameCapture.h) vào app kiểm thử. Trong xử lý nút chụp, gọi hàm dưới đây **trước khi đóng dấu**, không gọi cho từng frame. Các hàm hiển thị, đóng dấu và lưu trong ví dụ là của app target.

```objc
VCRequestShutterImage(^(NSData *jpeg, NSString *token, NSString *error) {
    if ([error isEqual:@"live-preview"] || [error isEqual:@"disabled-or-unselected"] ||
        [error isEqual:@"no-provider"]) {
        [self captureNormally];
        return;
    }
    UIImage *image = jpeg ? [UIImage imageWithData:jpeg] : nil;
    if (!image || !token.length) { [self showCaptureError:error]; return; }
    [self stampAndSave:image completion:^(BOOL saved) {
        if (saved) VCFrameSaved(token);
    }];
});
```

Kết quả yêu cầu trả về trên main queue. Chỉ xác nhận một lần sau khi lưu thành công, không xác nhận khi hủy. Kiểm tra bằng A/B: preview phải chuyển động theo camera, hủy A rồi chụp lại vẫn thấy A; lưu A thành công thì lần tiếp theo nhận B. Log mong đợi: `shutter snapshot: ready` → `frameSaved`. Tắt công tắc để quay lại cách cũ.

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
- **Build:** [Workflow](.github/workflows/build.yml) đóng gói DEB, không chạy bộ test kho ảnh. Chưa xác minh bản 0.2.19 trên iPhone.

## Nhật ký thay đổi — mới nhất trước

| Ngày | Commit | Thay đổi |
|---|---|---|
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

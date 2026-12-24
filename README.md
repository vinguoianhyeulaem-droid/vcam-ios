# VCAM iOS — tiến độ và ghi chú bàn giao

**Cập nhật 24/12/2026 · iOS 15 rootless · phiên bản 0.2.12 (build 12) · bản trước trên main: [23895bd](https://github.com/vinguoianhyeulaem-droid/vcam-ios/commit/23895bd).**

**Đang kiểm tra:** người dùng báo sau khi chụp ảnh 1, lúc chuyển sang ảnh 2 có khi target hiện camera thật. Bản 0.2.12 giữ preview khi lỗi tạm thời, giữ vị trí khi thêm ảnh và chỉ tô xanh ảnh đang chọn. Chưa xác nhận trên iPhone. Cần kiểm tra cả ảnh đã lưu lẫn preview với app tự viết theo luồng Timestamp.

## Kiểm tra nhanh

| Thao tác | Kết quả mong đợi |
|---|---|
| Bật VCAM, chọn đúng app target, bật nhiều ảnh và tự chuyển. Nhập 3 ảnh dễ phân biệt A, B, C. Chọn C bằng tay. | Target nhận C, VCAM viền xanh ở ô 3. Trước đây có lúc chỉ nhận A, B. |
| Chụp C, quay về VCAM rồi mở lại target. | VCAM chọn A (1/3), target hiện A. Chỉ đổi app hoặc xem preview không được nhảy thêm. |
| Chụp tiếp A rồi B. Tắt tự chuyển và chụp C hai lần. | Khi bật: A → B → C, mỗi lần đúng một bước. Khi tắt: giữ C. |
| Đang ở B, thêm D, E. Thử cả chọn B bằng tay và tự chuyển từ A. | Thứ tự A–E, vẫn chọn **B** (2/5), target vẫn nhận B. Chỉ B có viền xanh, không tô xanh ô thêm ảnh hoặc ảnh đang nhập. Mỗi ảnh đã lưu có nút × đỏ. |
| Chụp A → B khi B chưa được chuẩn hóa, sau đó tắt VCAM. | Khi chờ, giữ A hoặc tạm ngừng gửi khung khác định dạng, rồi hiện B. Khi tắt, trả camera thật. |

Khi báo lỗi, ghi **mã commit đã cài**, ảnh thực sự lưu, ảnh trên preview và số ô đang chọn khi quay lại VCAM. Bản này hiển thị VCAM iOS 0.2.12; các bản trước cùng hiển thị 0.2.11.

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
- **Build:** [GitHub Actions](https://github.com/vinguoianhyeulaem-droid/vcam-ios/actions) → chọn đúng commit → tải artifact `VCAM-iOS-rootless` nếu build thành công. [Workflow](.github/workflows/build.yml) đóng gói DEB, không chạy bộ test kho ảnh. Chưa xác minh build 0.2.12 trên iPhone.

## Nhật ký thay đổi — mới nhất trước

| Ngày | Commit | Thay đổi |
|---|---|---|
| 24/12/2026 | 0.2.12 | Thêm vào cuối giữ vị trí từng target, chỉ viền xanh ảnh được chọn; giữ preview trong lúc chờ khung thay thế. |
| 24/12/2026 | `23895bd` | Bổ sung nhận diện lưu ảnh PhotoKit; thêm ảnh chọn ảnh mới đầu tiên thay vì giữ ảnh cũ; hiện nút × đỏ. |
| 23/12/2026 | `e1d9bcd` | Đồng bộ viền xanh, số thứ tự và cuộn tới ảnh kế tiếp khi quay lại VCAM. Không tự tạo sự kiện chụp. |
| 23/12/2026 | `44b586d` | Chuẩn bị JPEG trước khi chọn thủ công; giữ vị trí ô cũ lúc thêm ảnh; thêm tín hiệu lưu frame từ app kiểm thử. |
| 22/12/2026 | `17bdb42` | Thêm điều khiển thumbnail và công tắc tự chuyển sau khi chụp. |
| 22/12/2026 | `6fd0c54`, `cece3da` | Ưu tiên ảnh gốc hiện có, tách nhập ảnh, tạo thumbnail và chuẩn hóa JPEG; tối ưu cập nhật preview. |
| Trước đó | `00836bc`, `ff3fcf2` | Cập nhật preview trực tiếp và bổ sung cách nhập dự phòng qua PhotoKit. |

**Cách cập nhật:** sau mỗi đợt sửa, cập nhật phần đầu và thêm một dòng nhật ký. Ghi riêng kết quả build, test và phản hồi iPhone; chỉ đánh dấu hết lỗi khi đã kiểm chứng. Khi hành vi thay đổi, sửa cả bảng kiểm tra nhanh.

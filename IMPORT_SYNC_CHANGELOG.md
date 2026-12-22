# Nhật ký tối ưu import và đồng bộ ảnh

## Quản lý ảnh ngay trong lưới

- Thêm ô **+ Thêm ảnh** cuối lưới: đặt ảnh ở cuối trong chế độ nhiều ảnh, thay ảnh trong chế độ một ảnh. Nút góc phải cho phép xóa riêng từng ảnh khỏi VCAM sau khi xác nhận.
- Chạm một lần để mở **Chọn ảnh**, **Cắt**, **Lật** hoặc mở trình chỉnh sửa. Nhấn giữ rồi kéo để đổi thứ tự, không cần bật chế độ riêng. Ô thêm không tham gia kéo. **Chọn ảnh** đặt ảnh cho lần chụp tiếp theo; đổi thứ tự hoặc xóa ảnh đặt lại chuỗi từ đầu.
- Thêm **Tự chuyển ảnh sau khi chụp** ngay dưới **Chọn nhiều ảnh**. Mặc định bật như trước: app target tiến đến ảnh sau và quay về đầu sau ảnh cuối. Tắt thì mỗi app target giữ ảnh đang tới lượt; bật lại tiếp tục từ ảnh đó. Xem trước không tự tăng con trỏ. Không thay cache hay giới hạn giải mã.
- Cần thử trên iPhone: kéo qua nhiều hàng, hủy kéo, thêm/xóa ở cả hai chế độ và chụp liên tiếp khi bật/tắt công tắc. Đã thêm ca kiểm thử kho ảnh cho việc giữ ảnh, bật lại và quay vòng.

## 2026-12-22 — Ưu tiên nhận ảnh hiện tại từ Photos

- Đổi chế độ của PHPicker từ `Automatic` sang `Current` trong [VCController.m](app/VCController.m) để ưu tiên biểu diễn hiện tại của ảnh và tránh chuyển mã khi có thể. Đường nhận bằng file vẫn chạy trước; giữ các phương án dự phòng PhotoKit, dữ liệu của provider và UIImage.
- Giữ cách lưu batch nguyên tử và đúng thứ tự chọn. Không bắt import đợi JPEG: sau khi lưu, pipeline hiện có ưu tiên chuẩn bị JPEG đầu tiên trên đĩa. Không thay đổi giao thức đồng bộ hoặc hook camera.
- Không tăng giới hạn hiện có: tối đa 6 tác vụ import, 2 fallback nặng, 2 tác vụ tạo thumbnail và 1 lượt chuẩn hóa JPEG liên tiến trình. Mức cost của cache thumbnail vẫn là 20 MiB; đây không phải giới hạn RAM của cả app.

## Kiểm chứng trên thiết bị

So sánh với bản trước trên cùng iPhone và cùng bộ ảnh. Thử JPEG, HEIC đã chỉnh sửa, ảnh chỉ có trên iCloud và quyền Ảnh giới hạn; kiểm tra ảnh không bị mất hoặc sai hướng. Đo riêng thời gian từ khi chọn xong đến lúc commit và đến khi app nhận hiển thị ảnh mới; theo dõi peak RAM của app nhập, daemon và app nhận. Xem nhật ký import và log `preview refreshed` để tách thời gian nhận file, commit, IPC và render.

Chưa build iOS hay đo trên iPhone. Giữ nguyên các giới hạn xử lý không đồng nghĩa peak RAM chắc chắn không đổi, vì Photos có thể trả về định dạng khác.

Xem [FAST_IMPORT.md](FAST_IMPORT.md) và [FAST_PIPELINE_0.2.11.md](FAST_PIPELINE_0.2.11.md) để biết lịch sử pipeline trước thay đổi này.

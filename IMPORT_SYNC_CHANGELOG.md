# Nhật ký tối ưu import và đồng bộ ảnh

## 2026-12-22 — Ưu tiên nhận ảnh hiện tại từ Photos

- Đổi chế độ của PHPicker từ `Automatic` sang `Current` trong [VCController.m](app/VCController.m) để ưu tiên biểu diễn hiện tại của ảnh và tránh chuyển mã khi có thể. Đường nhận bằng file vẫn chạy trước; giữ các phương án dự phòng PhotoKit, dữ liệu của provider và UIImage.
- Giữ cách lưu batch nguyên tử và đúng thứ tự chọn. Không bắt import đợi JPEG: sau khi lưu, pipeline hiện có ưu tiên chuẩn bị JPEG đầu tiên trên đĩa. Không thay đổi giao thức đồng bộ hoặc hook camera.
- Không tăng giới hạn hiện có: tối đa 6 tác vụ import, 2 fallback nặng, 2 tác vụ tạo thumbnail và 1 lượt chuẩn hóa JPEG liên tiến trình. Mức cost của cache thumbnail vẫn là 20 MiB; đây không phải giới hạn RAM của cả app.

## Kiểm chứng trên thiết bị

So sánh với bản trước trên cùng iPhone và cùng bộ ảnh. Thử JPEG, HEIC đã chỉnh sửa, ảnh chỉ có trên iCloud và quyền Ảnh giới hạn; kiểm tra ảnh không bị mất hoặc sai hướng. Đo riêng thời gian từ khi chọn xong đến lúc commit và đến khi app nhận hiển thị ảnh mới; theo dõi peak RAM của app nhập, daemon và app nhận. Xem nhật ký import và log `preview refreshed` để tách thời gian nhận file, commit, IPC và render.

Chưa build iOS hay đo trên iPhone. Giữ nguyên các giới hạn xử lý không đồng nghĩa peak RAM chắc chắn không đổi, vì Photos có thể trả về định dạng khác.

Xem [FAST_IMPORT.md](FAST_IMPORT.md) và [FAST_PIPELINE_0.2.11.md](FAST_PIPELINE_0.2.11.md) để biết lịch sử pipeline trước thay đổi này.

# VCAM iOS 0.2.9 — cập nhật ảnh không phải thoát target mỗi lượt

Bản nền: 0.2.8 import-fix. Giữ nguyên phần sửa import, quyền PhotoKit và xử lý ảnh.

## Nguyên nhân xác định trong source cũ
VCCopyCachedPreviewBuffer dùng VCCachedVideoJPEG ?: VCNext(). Sau khi có JPEG lần đầu, nó không hỏi daemon về ảnh mới nữa. Đồng thời video callback dispatch_sync vào cache queue và hỏi status đồng bộ theo khung hình. Việc khởi động lại ứng dụng target xóa cache trong tiến trình.

## Thay đổi
- Store gửi Darwin notification com.example.vcamios.preview.changed sau khi lưu trạng thái, import, chỉnh sửa hoặc chuyển cursor nhiều ảnh thành công. Không gửi byte ảnh trong notification, không đổi cơ chế quyền hoặc target.
- Daemon có message preview: tính chính ảnh mà nextForBundle sẽ dùng, nhưng không tiêu thụ cursor. Chỉ gửi JPEG khi token UUID + nhận dạng file thay đổi. Với cùng token, chỉ trả phản hồi nhỏ. Token nhận được cả sửa ảnh cùng UUID. Lazy JPEG có thể đổi token một lần.
- Tweak làm mới bất đồng bộ theo notification. Khi target được đưa lên trước màn hình, làm mới preview đã từng dùng. Có lần kiểm tra dự phòng mỗi giây khi camera đang gửi frame, không chạy timer liên tục khi camera không có frame.
- Hàng đợi riêng nhận JPEG và tạo CVPixelBuffer. Video callback chỉ giữ hoặc lấy tham chiếu pixel buffer dưới khóa ngắn, không gọi IPC hoặc render ảnh đồng bộ. Giữ ảnh trước đến khi buffer đúng kích thước mới sẵn sàng; khi không được bật hoặc không còn ảnh, dọn buffer sau phản hồi daemon.
- Một lượt làm mới đang chạy, gộp thay đổi, bỏ kết quả render đã lỗi thời bằng generation. Không decode lại khi ảnh và định dạng không đổi. Một JPEG và một pixel buffer cache, có thêm buffer tạm khi đổi ảnh.
- Với nhiều ảnh, preview luôn xem ảnh kế tiếp của cursor; chỉ chụp ảnh thật sự qua next mới tiến cursor, không tiến theo các frame. Chụp tĩnh vẫn giữ đường next/status hiện tại, không đổi logic chụp thật của camera.
- Cả app và daemon dùng chung VCStore.m. Cần build lại toàn bộ aggregate package.

## Cài đặt
Giải nén và chép thư mục source vào repo hiện tại, giữ .git, .github và CI. Build 0.2.9 cài đè 0.2.8. Sau khi cài, phải mở lại những app target còn đang chạy một lần để tiến trình nạp dylib mới (và daemon mới được khởi động qua postinst). Sau đó luồng preview do tweak quản lý được thiết kế để cập nhật khi thay ảnh mà không cần thoát target ở mỗi lượt. Không tác động lên ảnh target đã chụp/lưu trước đó hoặc cache riêng của target ngoài đường hook hiện có.

Độ trễ thực tế phụ thuộc IPC, thời gian chuẩn hóa JPEG lần đầu và render pixel. Nếu notification không tới, sẽ hỏi lại sau khoảng một giây khi có frame và không có lượt làm mới đang chạy. Dự phòng ảnh đang chờ render có thể hiển thị buffer cũ trong thời gian ngắn; khi chưa có buffer thì đường camera gốc được giữ như trước. Không cam kết độ trễ bằng 0 trên mọi thiết bị. Chưa build, chạy test, kiểm thử hay đo lag trên iPhone theo yêu cầu để người dùng tự kiểm thử.

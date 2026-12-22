# VCAM iOS 0.2.10 — tăng tốc live refresh và giảm công việc lặp

Bản nền là 0.2.9. Giữ toàn bộ luồng import 0.2.8, notification, cursor và trạng thái target từ 0.2.9.

## Tăng tốc đường nhận ảnh mới
- Khi thay toàn bộ ảnh, chuẩn hóa JPEG 1600 px của ảnh được chọn đầu tiên ngay trong lúc import, sau khi đã publish ô preview nguồn. Với nhiều ảnh, bước này có thể chạy trong lúc chờ các provider còn lại. Nếu ảnh đầu tiên không nhận được, chuẩn bị ảnh thành công đầu tiên trước khi commit.
- Dùng đúng bộ chuẩn hóa/giới hạn JPEG cũ. Không giảm độ phân giải hay chất lượng ảnh. Đưa JPEG đã chuẩn bị vào staging cùng ảnh nguồn, rồi promote cả hai trước khi công bố trạng thái mới. Không giữ JPEG toàn batch trong RAM, không thay thế bản gốc bằng ảnh thu nhỏ. Nếu chuẩn bị hoặc promote JPEG không thành công, giữ bản nguồn để dùng đường lazy cũ.
- Hàng đợi prepare chỉ thực hiện một JPEG mỗi lúc, gồm cả prefetch. Không prefetch lại ảnh đầu nếu đã có JPEG; chỉ chuẩn bị tiếp một ảnh. Khi thêm ảnh vào cuối, không trì hoãn commit để chuẩn hóa ảnh mới vì cursor vẫn khởi đầu ở ảnh cũ.
- Notification vẫn là cách làm mới chính. Nếu notification không đến, target đang nhận video và có ảnh hợp lệ hỏi token sau khoảng 200 ms kể từ lần phản hồi trước thay vì 1 giây; target không có ảnh/không được chọn giữ nhịp 1 giây. Chỉ một request đang chạy. Không chạy timer liên tục khi không có video frame. Khi app trở lại foreground, yêu cầu kiểm tra lại nhưng không tự hủy một lượt render hợp lệ chỉ vì sự kiện foreground.
- Daemon vẫn trả token nhẹ khi nội dung không đổi; chỉ gửi JPEG khi cần. Không thay giao thức chụp tĩnh hoặc thiết lập target.
- Tạo CMVideoFormatDescription một lần cùng pixel buffer, giữ và dùng lại theo từng frame. Pixel và format description được đổi cùng lúc dưới khóa ngắn; các frame đang dùng vẫn có tham chiếu riêng. Không thêm công việc decode/IPC vào camera callback.
- Hàng đợi làm mới riêng được xếp QoS user-initiated. Không tạo thêm cache ảnh; vẫn một JPEG và một pixel buffer đang dùng, hai pixel buffer tạm thời lúc đổi. Có log thời gian IPC, render, tổng thời gian của lượt cập nhật.

## Giới hạn
Việc chuẩn bị trước dịch chi phí từ lúc target chờ sang lúc import. Với ảnh đơn, đặc biệt ảnh lớn hoặc iCloud, thời gian trước khi hoàn tất nhập có thể tăng; với ảnh đã lưu và thao tác chỉnh sửa, JPEG vốn đã sẵn sàng. Poll dự phòng 200 ms không phải đảm bảo xuất hình trong 200 ms, còn phụ thuộc IPC, decode, render, lịch xử lý iOS và nhận frame đầu tiên. Poll nhanh hơn tạo thêm một số IPC/state lookup nhỏ khi camera đang chạy; không có bằng chứng đo CPU/RAM thực tế. Không cam kết 0 lag.
Không chạy build hoặc kiểm thử/benchmark theo chỉ dẫn người dùng để người dùng tự kiểm thử.

## Áp dụng
Chép source vào repo hiện tại, giữ .git/.github/CI; build cả package 0.2.10. Cài đè và khởi động lại các app target đang chạy một lần để nạp dylib mới. Những lần đổi ảnh tiếp theo dùng live refresh. Để hỗ trợ xác định độ trễ nếu còn chậm, nhật ký import ghi first JPEG staged và commit; log target [VCAM_IOS] preview refreshed ghi ipc/render/total theo ms.

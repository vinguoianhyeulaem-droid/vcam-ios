# VCAM iOS 0.2.8 — sửa luồng nhận ảnh từ Photos

Bản nền: source người dùng gửi, package 0.2.7 (tiêu đề app/plist trước đó còn 0.2.3).

## Lỗi trong log
- File representation public.image và public.jpeg đều trả NSItemProviderErrorDomain -1000.
- Có assetIdentifier nhưng PhotoKit ở trạng thái NotDetermined (0). Luồng cũ chỉ đọc trạng thái, không yêu cầu quyền, nên không thể dùng phương án dự phòng.
- Staging thành công, song không có dữ liệu ảnh để commit. Chưa có căn cứ xác định vì sao dịch vụ provider của thiết bị trả -1000.

## Luồng mới
- Yêu cầu quyền PhotoKit qua hộp thoại iOS khi lần đầu chọn ảnh. Vẫn mở PHPicker khi người dùng không cấp quyền. Không vượt qua giới hạn quyền của hệ thống.
- Bắt đầu nhận dữ liệu sau khi picker đóng; dùng chế độ Automatic, ưu tiên UTI cụ thể đã đăng ký, rồi public.image.
- Thử lấy file; nếu thất bại, đọc PhotoKit theo assetIdentifier trong phạm vi đã cấp (ảnh dữ liệu hiện tại, sau đó ảnh render); nếu vẫn thất bại, thử data representation và UIImage của chính provider.
- File tạm được sao chép trong callback. Kiểm tra giới hạn 64 MiB và metadata trước khi đưa vào staging. Đường dự phòng UIImage thu nhỏ tối đa 1600 px, khác với đường file/data vẫn giữ bản nguồn.
- Mỗi yêu cầu chờ provider tối đa 30 giây, PhotoKit tối đa 90 giây; hủy yêu cầu và bỏ qua callback đến muộn. Các ngưỡng này áp dụng cho từng callback, không phải toàn batch; ảnh iCloud tải chậm có thể cần chọn lại sau khi tải về.
- Giữ tối đa sáu tác vụ nhập và hai tác vụ fallback dùng dữ liệu/UIImage. Giữ thứ tự chọn, commit, lưu ảnh, chỉnh sửa, cache, daemon và tweak hiện có. Batch không lưu được ảnh nào không xóa bộ ảnh cũ.
- Nhật ký ghi rõ đường lấy ảnh, lỗi, timeout, trạng thái quyền, kích thước staging và kết quả lưu. Không ghi assetIdentifier hoặc tên ảnh.

## Áp dụng
Giải nén, chép nội dung thư mục vcam-ios vào repository gốc, giữ .git, .github và các thư viện CI hiện có của em. Bản trả về chỉ chứa source, không chứa lịch sử .git, không chứa .deb. Build lại quy trình Theos hiện tại (iOS SDK >= 15) và cài package 0.2.8. Framework UniformTypeIdentifiers đã được thêm vào app/Makefile.

Mở ứng dụng, chọn ảnh và cho phép truy cập ảnh cần dùng khi iOS hỏi. Nếu đã từ chối, kiểm tra Cài đặt, Quyền riêng tư, Ảnh, VCAM iOS. Với ảnh iCloud, tải ảnh về máy trước nếu mạng chậm. Nếu chưa nhận được ảnh, gửi toàn bộ Nhật ký nhập ảnh sau khi batch kết thúc.

Chưa chạy build hoặc kiểm thử theo yêu cầu để người dùng tự kiểm thử. Không xác nhận lỗi -1000 đã biến mất trên iPhone; bản vá xử lý thêm các đường dự phòng và trạng thái quyền đã xác định từ source/log.

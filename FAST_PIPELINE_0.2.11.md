# VCAM iOS 0.2.11 — tách import, thumbnail và JPEG theo nhu cầu

Bản nền 0.2.10. Mục tiêu giảm độ trễ tổng và công việc giải mã lặp, không tăng giới hạn ảnh hoặc cache. Giữ nguyên các fallback Photos/PhotoKit của 0.2.8 và live refresh của 0.2.9/0.2.10.

## Các thay đổi

- Import chỉ nhận, sao chép, kiểm tra dữ liệu/metadata và commit file nguồn. Bỏ rào chờ tạo JPEG staged từ 0.2.10; commit vẫn nguyên tử và giữ thứ tự chọn. Không thay đường nhập file hoặc xử lý quyền. Với nhiều ảnh vẫn chờ đủ kết quả của batch (giữ nghĩa thay toàn bộ/thêm vào cuối).
- Ngay sau commit, gửi thông báo đổi ảnh theo cơ chế hiện có và ưu tiên duy nhất ảnh đầu tiên cần dùng trên prepareQueue. Không chờ JPEG mới mở lại control, không prefetch toàn bộ danh sách. App và daemon dùng cùng khóa từng ID; không tạo derivative trùng. Một khóa chuẩn hóa liên tiến trình giới hạn mức đồng thời ở một JPEG cache miss, nhưng đọc JPEG đã có không cần khóa chuẩn hóa này.
- Thumbnail đọc trực tiếp URL bằng ImageIO ở kích thước ô (320/1280 như trước), không còn gọi dataForID cho tất cả ô chỉ để hiển thị. Chỉ dùng normalizer/UIImage dự phòng khi ảnh trong store không hiện được hoặc bị đen; ở staging nếu chưa hiện được đợi commit. Giữ thumbnail nguồn không đen theo UUID và kích thước trong NSCache sẵn có (20 MiB cost limit), tái sử dụng sau commit, không xóa rồi giải mã lại chỉ vì file đã được chuyển từ staging sang store.
- Đường JPEG không mã hóa lại chỉ dùng JPEG nhỏ tối đa 1600 px, 8 MiB, đúng hướng, RGB 8-bit, một ảnh hoàn chỉnh, thumbnail kiểm tra không đen. Bộ kiểm tra marker chấp nhận JFIF đơn giản không có thumbnail, APP/COM lạ, EXIF, ICC hoặc dữ liệu nối thêm. Nếu không đáp ứng đầy đủ, đi qua normalizer cũ (giữ chất lượng 0.9, xử lý EXIF/ICC và fallback ảnh đen). Không hạ chất lượng hay kích thước giới hạn cho tốc độ. Đường nhanh giữ nguyên byte JPEG phù hợp thay vì thêm một lượt nén mất dữ liệu.
- Preview daemon chụp snapshot lựa chọn và token dưới state.lock, rồi đọc/chuẩn hóa ảnh ngoài state.lock. Token được lấy dưới cùng image lock với dữ liệu; sau đó đối chiếu lại ảnh/cursor/token hiện tại. Nếu thay ảnh giữa chừng thì thử lại có giới hạn, trả retry nếu vẫn thay liên tục. Tweak giữ frame cũ và yêu cầu lại khi nhận retry, không gán nhầm byte từ ảnh cũ vào token mới. Chụp tĩnh và cursor next vẫn giữ nguyên ngữ nghĩa giao thức.
- Tiếp tục nhận notification trực tiếp, làm mới ở queue riêng, kiểm tra dự phòng 200 ms khi target đã có ảnh và camera có frame, 1 s khi không có ảnh. Giữ cache pixel/format description của 0.2.10, không chạy IPC/decode trong camera callback.

## Giới hạn thực tế

Không bảo đảm nhanh hơn trên mọi ảnh: ảnh lớn, HEIC, ảnh cần sửa hướng, ảnh đen lỗi giải mã và ảnh chỉ có trên iCloud vẫn cần xử lý thật. Tốc độ đồng bộ còn phụ thuộc IPC, lịch xử lý iOS và render pixel. Khi commit xong mà JPEG chưa sẵn sàng, target vẫn chờ JPEG đầu tiên trên hàng đợi nền. Không có thêm cache ảnh hoặc giới hạn RAM tăng, nhưng RSS và độ trễ chưa được đo; khóa chuẩn hóa giảm số decode nặng chạy song song nhưng có thể khiến yêu cầu khác đợi lượt. Cache thumbnail dùng cùng mức chi phí 20 MiB trước đây, đây không phải trần RAM toàn tiến trình.

Chưa chạy build, test hoặc benchmark theo yêu cầu người dùng. Cần build lại cả app, daemon, tweak bằng quy trình Theos hiện có. Cài 0.2.11 rồi mở lại app target đang chạy một lần để nạp dylib mới. Những lần đổi ảnh tiếp theo vẫn dùng live refresh. Log import ghi commit, priority JPEG; log target preview refreshed ghi ipc/render/total. Log NORM báo JPEG original compatible nếu đi đường không mã hóa lại.

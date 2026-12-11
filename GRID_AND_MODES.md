# VCAM iOS 0.2.3 — công tắc chọn ảnh và lưới

Nền là bản 0.2.2 progressive. Bản mới có đủ code, không cần áp dụng lần lượt các patch cũ. Chép nội dung thư mục vcam-ios vào gốc repo đang build, giữ .github và ci-libs. Build lại aggregate package để cả app và daemon dùng shared/VCStore.m mới. Không chỉ thay VCController.m từ bản 0.2.0.

## Chế độ chọn ảnh

Công tắc Bật ứng dụng chỉ cập nhật enabled. Không xóa ảnh hay đổi chế độ chọn ảnh.

Chuyển công tắc Chọn nhiều ảnh từ bật sang tắt đặt multiple=false, xóa toàn bộ images, đặt start=0 và xóa cursors. VCStore.update dọn cả file .source và .jpg của những ảnh bị loại dưới khóa riêng từng ID. App bỏ activeID và cache giao diện sau khi ghi state thành công. Không giữ lại một ảnh từ bộ nhiều ảnh khi tắt.

Trong chế độ một ảnh, người dùng chọn một ảnh mới. Khi bật Chọn nhiều ảnh, ảnh đang hiển thị được chuyển thành phần tử đầu tiên thật sự của images, không chỉ đổi vị trí start. Không tạo bản sao trùng ID. Những ảnh khác trong danh sách được giữ phía sau. Chuỗi bắt đầu từ số 1 và cursors được reset. Bật khi đang trống vẫn trống, không phục hồi ảnh đã xóa ở bước tắt.

Giữ enabled và targets khi đổi chế độ. Lưu state thất bại thì không dọn file ảnh cũ, UI đọc lại giá trị lưu thật. Không đổi chế độ trong lúc nhập/chỉnh ảnh đang chạy.

## Lưới ảnh

Thay dải UIStackView ngang bằng UICollectionView với ô tái sử dụng. Mỗi ảnh có một ô vuông, số thứ tự ở góc, viền xanh cho ảnh đang chọn. Ảnh dùng aspect-fit để thấy toàn bộ nội dung, không crop chỉ để lấp ô.

Số cột tự theo chiều rộng. Trên vùng nội dung 288 point của SE, có ba cột, cạnh ô 90 point. Khoảng cách 8 point. Lưới cao tối đa ba hàng nhìn thấy; ảnh nhiều hơn cuộn dọc bên trong lưới. Không giới hạn tổng số ảnh chọn, không tạo sẵn một UIView cho từng ảnh trong danh sách dài. Các ô trống chỉ là item của data source, cell chỉ được UIKit tạo/tái sử dụng khi cần.

Chạm ô để xem/chọn ảnh bắt đầu, giữ ô để đưa lên trước, đưa xuống sau và xóa, như chức năng cũ. Preview lớn và các nút Xoay, Lật, Cắt vẫn giữ. Thumbnail chỉ decode cho các cell cần hiển thị, cùng cache 256px. Preview vẫn 1000px. Giữ khóa generation và kiểm tra identifier của cell để callback nền không đưa nhầm ảnh vào cell đã tái sử dụng.

Luồng nhập từng phần từ 0.2.2 vẫn dùng: các ô đánh số có từ khi picker trả kết quả, ảnh nào nhận xong cập nhật đúng ô đó. Lúc thêm vào cuối, tạm hiển thị lưới batch đang nhập; sau commit hiển thị cả danh sách cũ và mới. Giữ Nhật ký nhập ảnh trong menu. Sáu là số yêu cầu file tối đa chạy đồng thời, không phải giới hạn số ảnh.

## Phạm vi code

app/VCController.m chuyển sang collection view và tách handler công tắc. app/VCGridGeometry.h chứa phép tính bố cục dùng trực tiếp trong UI. shared/VCStore.h và .m thêm setMultiple:currentIdentifier: dùng transaction update hiện có. control và Info.plist tăng 0.2.3. daemon/main.m, tweak và VCCropController.m không đổi.

## Kiểm chứng

Đã chạy actual C helper VCGridGeometryForWidth trên Linux: 48 tổ hợp chiều rộng/số ảnh, có trường hợp 10.000 ảnh, và ba kiểm tra biên. Kiểm tra không vượt chiều rộng và viewport không quá ba hàng. Đã chạy lại 15 assertions của VCSequence. Đã kiểm tra shell, plist, cân bằng delimiter Objective-C và ZIP.

Đã mở rộng tests/store_image_test.m cho đổi mode: đưa ảnh hiện tại lên đầu, giữ enabled/targets, reset cursor, tắt xóa cả ảnh, bật danh sách trống không khôi phục ảnh, một ảnh không bị nhân đôi. Bộ native này chưa chạy vì Linux không có Apple SDK. Trên macOS chạy sh tests/run-store-tests.sh.

Chưa compile iOS 0.2.3 và chưa kiểm tra giao diện thực trên iPhone trong môi trường này. Kiểm thử geometry C không xác nhận UICollectionView hay thao tác UIKit đã chạy đúng trên thiết bị.

# VCAM iOS 0.2.2 — hiện ảnh từng phần và đo thời gian

Bản này nối tiếp 0.2.1 sau phản hồi chọn sáu ảnh còn chờ Đang xử lý ảnh. Screenshot không xác định được ảnh đang thấy là ảnh cũ hay mới, cũng không đo được độ trễ. Mã 0.2.1 có một rào chờ xác định được: dispatch_group_notify chỉ đưa danh sách mới lên UI sau khi tất cả provider đã trả file và copy xong. Hai request đang chờ giữ cả bốn ảnh còn lại chưa được yêu cầu. Bản 0.2.2 sửa hai điểm đó; chưa kết luận chúng là toàn bộ nguyên nhân khác biệt với FakePicture.

## Thay đổi so với 0.2.1

Tối đa sáu yêu cầu file đang chạy, thay cho hai. Không nạp sáu ảnh lớn vào NSData. Thumbnail/preview vẫn chỉ có tối đa hai tác vụ decode đồng thời trên displayQueue. JPEG prefetch có hàng đợi riêng tối đa hai tác vụ. Provider của Photos tự quản lý tài nguyên bên trong, nên tăng số request vẫn cần theo dõi RAM thực tế trên SE.

Khi picker trả kết quả, UI dựng các ô đánh số đúng thứ tự chọn. Một file về và được giữ thành công thì ô tương ứng được tải thumbnail, preview được đưa lên ngay khi có ảnh sẵn sàng. Trong lúc nhập, preview chọn ảnh có chỉ số nhỏ nhất trong các ảnh đã sẵn sàng. Ảnh số 1 về sau sẽ thay preview tạm của ảnh số 3, nhưng vị trí thumbnail và thứ tự lưu không đổi. Không đổi state hay cho chỉnh ảnh khi batch chưa commit.

Đây là preview tạm của batch mới. Lúc thêm vào cuối, các ô đang nhập tạm hiển thị riêng; khi hoàn tất sẽ hiện danh sách cũ cộng ảnh mới như trước. Chỉ ảnh commit thành công mới dùng cho target. Một ảnh đã hiện thumbnail chưa có nghĩa cả bộ đã lưu xong. Khi một file còn chờ, công tắc/chỉnh ảnh/chọn target vẫn khóa để bảo toàn transaction cũ.

File tạm của NSItemProvider vẫn được copy ngay bên trong callback. Không chuyển file tạm ra xử lý sau khi callback kết thúc, không dùng hard link vào file của Photos. File nguồn sau copy thuộc staging riêng. NSFileManager trên APFS đã hỗ trợ clone tự động; không coi việc thêm một lời gọi clone riêng là bằng chứng tăng tốc.

Commit, state schema, 1600px JPEG lazy cache, thứ tự, append/replace, crop, target và các hook camera giữ như 0.2.1. Khi batch thành công đủ ảnh, bỏ popup xác nhận thành công để không ngắt thao tác. Lỗi/thiếu ảnh vẫn có thông báo. Header app/package tăng 0.2.2. Chỉ VCController.m và metadata phiên bản thay đổi trong code chạy so với 0.2.1; shared store, daemon và tweak giữ nguyên byte.

## Lấy log trên điện thoại

Sau khi cài bản này, thử lại đúng sáu ảnh. Bấm menu ba gạch, chọn Nhật ký nhập ảnh, bấm Sao chép rồi dán nội dung gửi lại. Khi đang nhập, bấm ba gạch sẽ mở nhật ký trực tiếp, không cần đợi xong. Log là ảnh chụp trạng thái tại lúc mở hộp thoại; để lấy bản đủ, đóng hộp thoại rồi mở lại sau khi nhập xong.

Nhật ký chỉ nằm trong RAM của lần mở app, chỉ giữ lượt nhập gần nhất, tối đa khoảng 64 nghìn ký tự. Không ghi tên ảnh, asset ID hay vị trí cá nhân. Cần lấy trước khi đóng hẳn app.

Các mốc thời gian dùng monotonic systemUptime, đơn vị ms tính từ lúc nhận kết quả picker.

- picker returned và picker dismissal finished tách callback với animation đóng picker.
- item N provider request xác định thời điểm thực sự gửi yêu cầu.
- provider returned after ... ms đo thời gian chờ NSItemProvider, gồm công việc bên trong Photos mà app không nhìn thấy.
- copy ... bytes ... ms đo copy sang file thuộc app.
- metadata ... ms đo đọc thông số ảnh không decode đầy đủ.
- display decode ... ms đo thumbnail/preview, không gồm toàn bộ thời gian nằm chờ trong displayQueue.
- preview assigned on main là thời điểm gán UIImage trên main, không phải phép đo frame đã xuất hiện trên màn hình.
- commit ... ms là thời gian commit cả batch, có cả chờ khóa store nếu đang bị giữ.
- final preview assigned và JPEG prepare tách giao diện cuối khỏi tạo JPEG cho target.

Nếu provider chiếm phần lớn thời gian, thay thumbnail hay nén sẽ không xử lý được phần chờ đó; cần tiếp tục đối chiếu representation/provider của Photos. Nếu copy, metadata hay commit chiếm thời gian, log sẽ chỉ rõ. Một lần thử không chứng minh FakePicture dùng API nào, không tự kết luận cơ chế của nó.

## Áp dụng và kiểm tra

Chép nội dung thư mục vcam-ios vào gốc repo đang dùng, giữ .github và ci-libs. Build lại package như trước. Bản này đã có đầy đủ thay đổi shared/daemon Makefile từ 0.2.1, không chép mỗi VCController.m vào source 0.2.0.

Chưa có SDK Apple trong môi trường sửa mã. Bộ test C thứ tự ảnh đã chạy lại; các kiểm tra cú pháp shell/plist và cấu trúc nguồn đã chạy. Bộ test native ImageIO/shared có từ 0.2.1 vẫn kèm theo, chưa chạy tại Linux. Chưa đo iPhone, chưa xác nhận build iOS 0.2.2, chưa khẳng định nhanh bằng FakePicture.

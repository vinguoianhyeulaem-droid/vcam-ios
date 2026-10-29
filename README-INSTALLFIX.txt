VCAM iOS 0.1.1 — vá cài đặt cho Dopamine rootless thông thường

File cài đã đóng gói: vcam-ios-0.1.1-installfix.deb.
Cài đè lên 0.1.0 bằng Sileo, không cần biên dịch lại. Không chuyển qua Patcher/RootHide.
Vẫn cần RocketBootstrap rootless đã cài trước đó. Bản vá không bỏ dependency.

Nguyên nhân đã thấy trong ảnh: postinst gọi /bin/launchctl và dừng với exit 127, chưa chạy bước bootstrap daemon.
Bản mới tìm launchctl trong PATH ưu tiên /var/jb/usr/bin và /var/jb/bin. Nếu không tìm được thì vẫn báo lỗi, không giả vờ cài thành công.
Bổ sung đường tìm uicache cho lúc cài và gỡ; giữ lỗi daemon thực tế khi bootstrap thất bại.
Thêm đích ghi stdout/stderr daemon tại /var/mobile/Library/VCAMIOS/daemon.log.

Đây chỉ là sửa script và cấu hình launchd, chưa sửa thuật toán thay ảnh.
App, tweak và daemon Mach-O giữ nguyên từng byte từ file vccam 0.1.deb người dùng gửi; không ký lại hay biên dịch lại executable.
Package version 0.1.1; giao diện app vẫn có thể ghi 0.1.
Đã kiểm tra cấu trúc .deb, 16 kiểm tra script trong mô phỏng, và checksum 3 executable.
Chưa cài bản vá trên iPhone thực tế, chưa xác nhận daemon chạy hay Timemark nhận được ảnh.

Sau cài, kiểm tra Sileo không còn lỗi postinst/launchctl, respring rồi đóng hẳn và mở lại Timemark để thử.
Nếu còn lỗi, gửi toàn bộ phần cài đặt mới. Nếu cài thành công nhưng ảnh vẫn thật, gửi daemon.log nếu file có nội dung, rồi mới kiểm tra tiếp hook camera.

Bản vá nguồn đi kèm gồm control và layout/; chép các file trùng tên vào dự án hiện có trước những lần build sau.

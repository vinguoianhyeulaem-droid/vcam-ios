# VCAM iOS 0.1 — bộ mã nguồn thử nghiệm

Dành cho cấu hình đã cung cấp: iPhone SE 2016, iOS 15.6, Dopamine rootless, Sileo.
Đây là mã nguồn Theos. Chưa biên dịch cho iOS, chưa tạo `.deb`, chưa cài thử trên máy và chưa xác nhận hoạt động trong Timemark.
Không đổi tên ZIP thành `.deb` và không cài ZIP bằng Sileo.

## Đã viết

- App UIKit/Objective-C: bật/tắt, chọn nhiều ảnh, chọn nhiều app target từ app đã cài.
- Bộ chọn ảnh iOS 15 dùng thứ tự được đánh số trong picker. Có thêm ảnh vào cuối hoặc thay toàn bộ.
- Preview ảnh được chọn, các thumbnail, chiều ngang/dọc, xoay 90 độ, lật ngang, cắt vùng tùy chọn.
- Chạm thumbnail để bắt đầu chụp từ ảnh đó; giữ để đổi thứ tự hoặc xóa ảnh.
- Menu đặt lại về ảnh 1 và xóa toàn bộ. Không có preview luồng chụp.
- Ảnh nhập là bản JPEG riêng, chuẩn hóa EXIF và thu nhỏ tối đa 1600 pixel để phù hợp SE 2016.
- Cursor riêng theo bundle ID, lưu bền vững, quay vòng. Sửa/xóa/đổi thứ tự và chọn tay sẽ đặt lại vị trí phù hợp.
- Daemon chạy bằng user mobile lấy ảnh từ kho chung và chuyển qua RocketBootstrap/AppSupport IPC.
- Tweak bọc delegate của `AVCapturePhotoOutput capturePhotoWithSettings:delegate:`.
- Đường hỗ trợ: callback hiện đại `captureOutput:didFinishProcessingPhoto:error:`; thay `fileDataRepresentation` và `CGImageRepresentation` của photo được chọn, đồng bộ metadata kích thước/hướng của ảnh thay thế.
- Callback camera lỗi/RAW không lấy ảnh kế tiếp. Đọc lại cùng photo không tăng cursor.
- Giữ delegate gốc và chuyển tiếp callback khác, dọn proxy khi hoàn tất capture.

## Giới hạn cần biết trước khi build

Link App Store không cho biết Timemark phiên bản đang cài sử dụng `AVCapturePhotoOutput`, camera cũ hay frame/video pipeline.
Mã này không tự chứng minh Timemark đã nhận ảnh. Cần thử và đọc log.
Không hỗ trợ `AVCaptureStillImageOutput` cũ, video/Live Photo, RAW/HEIF, `fileDataRepresentationWithCustomizer:`, `pixelBuffer`, `AVCaptureVideoDataOutput`, Metal hoặc đọc GPU buffer trực tiếp.
JPEG thay thế không mang metadata camera gốc. `AVCaptureResolvedPhotoSettings`, preview camera và các representation chưa hook vẫn là dữ liệu camera gốc.
Nếu app target chỉ đọc pixel buffer hoặc đường chưa hook, ảnh nhận được vẫn có thể là ảnh camera thật.
Cursor tăng khi delegate nhận photo thành công và daemon cung cấp ảnh, không đợi target lưu/gửi xong. Hủy hoặc lỗi ở bước xử lý sau có thể tiêu thụ vị trí.
Có thể đồng bộ nhiều capture bằng daemon, nhưng xử lý burst/bracketing chưa kiểm thử.
Danh sách app dùng API private `LSApplicationWorkspace`; có ô nhập bundle ID dự phòng nếu máy không trả danh sách.
Tweak filter dùng UIKit để hỗ trợ chọn target lúc chạy; handler kiểm tra target trước khi thay ảnh. Đây không phải bản tối ưu injection chỉ một app.
IPC kiểm tra bundle ID được gửi lên, chưa xác thực audit token của caller. Không xem whitelist này là ranh giới bảo mật trước app/tweak độc hại trên cùng máy. Kho chỉ chứa ảnh người dùng đã chọn, không đọc toàn bộ thư viện Photos.
Package phụ thuộc bản RocketBootstrap **rootless** tương thích iOS 15/Dopamine. Chưa xác nhận package này có sẵn trong nguồn Sileo của máy bạn; không dùng bản rootful thay thế.
Entitlements no-container/no-sandbox và launchd cần được jailbreak chấp nhận khi ký/cài. Đây là các điểm phải kiểm tra thực tế.

## Môi trường build

Khuyến nghị Mac có Xcode command-line tools, Theos và iOS SDK hỗ trợ deployment target 15.0.
Cài Theos theo tài liệu chính thức, không dùng iOS SDK không rõ nguồn:

- https://theos.dev/docs/installation
- https://theos.dev/docs/rootless
- https://theos.dev/docs/packaging
- https://github.com/rpetrich/RocketBootstrap

Ngoài SDK, cần headers/library Substrate và **librocketbootstrap arm64 rootless** trong thư mục thư viện rootless của Theos.
AppSupport là framework private của iOS, dự án có khai báo interface tối thiểu trong `shared/VCMessaging.h`.
Không cần thư viện Android hay CameraX.

Từ thư mục dự án:

```sh
export THEOS=/duong-dan/toi/theos
make clean
make package FINALPACKAGE=1
```

File `.deb` được Theos tạo trong `packages/` **sau khi build thành công**. Kiến trúc package phải là `iphoneos-arm64`, Mach-O arm64, đường cài dưới `/var/jb`.
Nếu compiler báo lỗi, gửi nguyên log build để sửa theo SDK đang dùng. Chưa có compile iOS ở môi trường tạo mã này nên không coi source là đã build sạch.

## Cài và thử trên điện thoại

1. Giữ bản Timemark hiện tại, ghi lại số phiên bản và bundle ID thực tế.
2. Sau khi build thành công, chép `.deb` qua Filza/SSH và cài bằng Sileo cùng dependency rootless.
3. Respring, tắt hẳn Timemark rồi mở VCAM iOS. Daemon được `postinst` bootstrap.
4. Chọn Timemark trong danh sách app target, chọn 3 ảnh khác nhau có số 1, 2, 3, bật VCAM.
5. Trong Timemark, chụp 4 lần; kiểm tra ảnh sau xử lý/lưu thực tế phải lần lượt 1,2,3,1.
6. Chạm ảnh 2 trong VCAM, chụp tiếp; kiểm tra bắt đầu 2 rồi 3 rồi 1.
7. Thử ngang/dọc, xoay/lật/cắt, bật/tắt VCAM và đóng/mở app target.
8. Khi máy mất jailbreak sau reboot, jailbreak lại để daemon/tweak hoạt động.

Ảnh preview camera trực tiếp không được thay. App target có thể tự cắt, xoay, hoặc thêm nội dung sau khi nhận ảnh.

Log cần tìm trong Console/syslog hoặc công cụ xem log đang dùng trên máy:

```text
[VCAM_IOS] daemon ready
[VCAM_IOS] capture hook installed <bundle>
[VCAM_IOS] next bundle=... image=1/3
[VCAM_IOS] prepared photo bundle=...
[VCAM_IOS] substituted fileDataRepresentation bytes=...
```

`prepared photo` chỉ xác nhận đã gắn dữ liệu; `substituted fileDataRepresentation` xác nhận target đọc JPEG thay thế. Sau đó vẫn cần kiểm tra ảnh thực tế.

Nếu không thấy `next` thì kiểm tra daemon/RocketBootstrap, target, bật/tắt và đường capture.
Nếu thấy `prepared` nhưng vẫn ảnh thật thì target có thể đọc representation khác; gửi log và phiên bản Timemark.

## Kiểm tra ở môi trường tạo mã

Đã chạy unit test C cho chính `shared/VCSequence.h`: 15 assertion về rỗng, một ảnh, quay vòng, chọn điểm bắt đầu, cursor đã lưu.
Đã kiểm tra plist XML, control package, nguồn được khai báo trong Makefile, cú pháp shell scripts và tính cân bằng dấu của Objective-C.
**Chưa chạy compiler Objective-C với iOS SDK, chưa link framework, chưa kiểm thử UI hoặc hook trên máy.**

Chạy lại test C trên Mac/Linux:

```sh
cc -std=c11 -Wall -Wextra -Werror tests/sequence_test.c -o /tmp/vcam-sequence-test
/tmp/vcam-sequence-test
```

## Gỡ cài đặt

Tắt VCAM và gỡ package bằng Sileo. Script gỡ dừng daemon; force quit target để bỏ tweak đang nạp.
Kho ảnh đã chọn `/var/mobile/Library/VCAMIOS` được giữ lại khi gỡ package. Có thể xóa thủ công sau khi gỡ nếu muốn xóa toàn bộ dữ liệu.

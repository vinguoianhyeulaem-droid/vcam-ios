# VCAM iOS 0.2.0

Mã nguồn thử nghiệm cho Dopamine rootless iOS 15, arm64. Cần build lại bằng Theos. Không kèm deb mới vì môi trường soạn mã không có Theos, iOS SDK và clang. Chưa xác nhận chạy được trong Timemark.

## Thay đổi

Giữ giao diện chọn nhiều ảnh, sửa ảnh, chọn target và cơ chế tuần tự qua daemon. Giữ bản vá AppSupport tải lúc chạy và bản vá cài đặt 0.1.1 dùng command -v launchctl, ghi daemon.log.

Bổ sung đường AVCaptureStillImageOutput captureStillImageAsynchronouslyFromConnection:completionHandler:, callback AVCapturePhotoOutput kiểu sample buffer, hai hàm chuyển sample buffer thành JPEG. Sample thay thế chứa pixel buffer BGRA và attachment JPEG do VCAM sở hữu. Attachment theo sample nên app giữ sample để xử lý sau callback vẫn đọc đúng JPEG qua hai hàm đã hook. Khi không gắn attachment, hàm chuyển JPEG gọi nguyên bản.

Ảnh chụp kiểu mới bổ sung pixelBuffer, previewPixelBuffer, previewCGImageRepresentation và fileDataRepresentationWithCustomizer:. Mỗi photo giữ bộ nhớ pixel của nó, mỗi yêu cầu chụp chỉ gọi next một lần. Proxy chỉ quảng bá callback xử lý ảnh mà delegate thật hỗ trợ, tránh gọi callback mới vào app chỉ có callback cũ.

## Căn cứ đối chiếu

Đã tải gói FakePictureRootless1.8.7.deb từ https://deb.hotbrainapp.com/ và xác minh SHA256 e10b68538fe4ad26ccb6bb1d3d673570e0a726edc034b4c7707310798c2c2986 theo Packages.bz2. Chỉ kiểm tra tĩnh các chuỗi selector và ký hiệu import. Thấy AVCaptureStillImageOutput, captureStillImageAsynchronouslyFromConnection:completionHandler:, JPEGPhotoDataRepresentationForJPEGSampleBuffer:previewPhotoSampleBuffer:, jpegStillImageNSDataRepresentation:, fileDataRepresentation và các hàm tạo CMSampleBuffer/CVPixelBuffer.

Đó là dấu vết API, không chứng minh thứ tự hook, logic đầy đủ hay nguyên nhân Timemark chưa nhận ảnh. Bản này là mã VCAM tự triển khai để bổ sung các đường tương ứng, không chứa mã nhị phân, tài nguyên, mã nguồn phục hồi hay phần bản quyền của FakePicture. Không xét bản 1.9.2.8.

## Build và cài

Chép nội dung thư mục mã nguồn này vào gốc repo đang build của em. Giữ nguyên .github và ci-libs của repo hiện có. Không đặt cả thư mục này lồng thêm một cấp dưới repo. Không cần sửa workflow đang chạy được.

Với Theos và dependency rootless đã chuẩn bị, chạy make clean rồi make package FINALPACKAGE=1. Kết quả trong packages/*.deb. Cần librocketbootstrap và substrate đúng SDK/rootless như bản trước. Không liên kết AppSupport tại build time.

Cài gói com.example.vcamios 0.2.0 bằng Sileo trên Dopamine rootless thường, respring, đóng hẳn Timemark rồi mở lại. Khi kiểm thử VCAM, tắt FakePicture trong target để hai tweak không cùng sửa camera. Bật VCAM, chọn ảnh khác dễ phân biệt, chọn Timemark com.oceangalaxy.camera và chụp thử. Kiểm tra ảnh kết quả rồi thử liên tiếp ba ảnh để kiểm tra thứ tự.

## Giới hạn và kiểm tra lỗi

Không thay camera preview trực tiếp, AVCaptureVideoDataOutput, video, RAW, native/HardwareBuffer, Live Photo hay mọi phương thức tùy biến riêng của target. BGRA không phải YUV, không cam kết giữ nguyên pixel format, kích thước, resolvedSettings, thumbnail format và mọi metadata mà target đã yêu cầu. Ảnh file trả về là JPEG chuẩn hóa từ ảnh đã chọn; customizer không được áp dụng cho JPEG thay thế. Target có thể tiếp tục tự cắt, xoay và đóng dấu.

Nếu chọn JPEG rồi cần TIFF/HEIF đặc thù, hay target chỉ lấy frame video, bản này chưa bao phủ. Việc hook thêm đường chụp chưa bảo đảm Timemark dùng những đường đó. Khi IPC/đọc ảnh thất bại, giữ ảnh camera gốc. Cursor được tăng khi daemon cấp ảnh, chưa có xác nhận target đã lưu thành công.

Daemon ghi /var/mobile/Library/VCAMIOS/daemon.log. Log tiến trình target qua console có tiền tố [VCAM_IOS], các mốc v0.2.0 modern + legacy capture hooks installed, prepared photo, substituted legacy photo sample, substituted still image sample. Log daemon không chứa log của target. Có UI không chứng minh daemon và hook đang hoạt động.

Đã kiểm tra helper thứ tự ảnh bằng C, cú pháp shell và plist. Chưa compile Objective-C với SDK iOS và chưa thử trên thiết bị. Nếu build lỗi, gửi toàn bộ lỗi đầu tiên trong log GitHub Actions.

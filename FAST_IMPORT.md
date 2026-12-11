# VCAM iOS 0.2.1 — nhập ảnh từ file, giao diện tải riêng

## Bản nền và áp dụng

Bản nền duy nhất là vcam-ios.zip em gửi ngày 10/12/2026, package 0.2.0. Bản sửa là 0.2.1. ZIP trả lại chứa toàn bộ source trong thư mục vcam-ios. Chép nội dung thư mục này vào gốc repo hiện có, giữ .github và ci-libs của em. Không chỉ thay VCController.m: app và daemon cùng biên dịch VCStore.m nên cần lấy đủ các file trong gói và build lại cả aggregate package.

Các file logic thay đổi là app/VCController.m, shared/VCStore.h và shared/VCStore.m. Có header mới shared/VCImageIO.h. app/Makefile và daemon/Makefile thêm framework CoreGraphics/ImageIO cần cho phần tạo JPEG dùng chung. control, app/Resources/Info.plist và tiêu đề app tăng lên 0.2.1. Ba script layout/DEBIAN chỉ chuẩn hóa CRLF thành LF và đặt quyền thực thi, không đổi nội dung lệnh. daemon/main.m, toàn bộ tweak và VCCropController giữ nguyên byte từ bản nền.

## Từng điểm chậm trong bản nền

Trong picker:didFinishPicking:, loadDataRepresentationForTypeIdentifier đưa toàn bộ dữ liệu nén của mỗi ảnh vào NSData, sau đó giữ các NSData chờ trên self.worker. Nhiều ảnh lớn làm tăng RAM ngay cả khi chỉ hai tác vụ đang cần pixels. config chưa chỉ định preferredAssetRepresentationMode, nên Photos còn được phép chuyển sang representation khác trước khi trả dữ liệu.

normalizedData: gọi ImageIO thumbnail 1600 rồi UIImageJPEGRepresentation với chất lượng 0.9 cho mọi ảnh. Nó đã downsample trước, không phải luôn giải mã full-resolution, nhưng vẫn bắt buộc tạo pixels 1600 và nén tất cả JPEG trước khi kết thúc nhập. self.worker là DISPATCH_QUEUE_SERIAL nên các lượt thu nhỏ/nén ghi nối đuôi nhau. Không nên đổi thành concurrent không giới hạn vì iPhone SE thiếu bộ nhớ cho hàng chục bộ giải mã cùng lúc.

refresh chạy trên main, đọc dataForID và tạo UIImage cho ảnh đang chọn, rồi lại đọc tất cả ảnh cho từng nút thumbnail. UIImage imageWithData còn có thể trì hoãn decode đến lúc vẽ. Ảnh 1600 không cần thiết cho một nút rộng 88 point. refresh còn xóa/dựng lại cả dải nút dù chỉ đổi công tắc. Lúc bắt đầu nhập, refresh đọc lại cả bộ ảnh cũ; lúc xong lại làm tiếp lượt nữa.

rotate, mirror và current đọc/vẽ ảnh trên main trong bản nền. VCStore.update cũng quét toàn bộ JPG trong thư mục mỗi lần đổi cấu hình. Khi thêm luồng nhập song song mà giữ cách quét đó, một transaction khác còn có nguy cơ xóa file mới chưa đưa vào state.

## Luồng mới

PHPicker dùng PHPickerConfigurationAssetRepresentationModeCurrent. Hai yêu cầu loadFileRepresentationForTypeIdentifier chạy đồng thời trên hàng đợi nhập riêng. Callback copy file vào staging riêng trước khi callback kết thúc, vì URL tạm của NSItemProvider hết hiệu lực sau đó. Chỉ kiểm tra kích thước file và metadata ImageIO, không decode pixels và không nén JPEG trong bước nhập.

Mảng slots ghi theo index của results, được bảo vệ bằng @synchronized. Khi mọi yêu cầu hoàn tất, bỏ các slot lỗi nhưng giữ thứ tự những ảnh thành công. commitImportedFiles:append: chuyển file staging thành UUID.source rồi cập nhật state một lần dưới khóa. Mỗi file vẫn giữ giới hạn đầu vào 64 MiB như trước. Batch không có ảnh thành công giữ nguyên lựa chọn trước đó. Promotion/plist thất bại rollback những file đã chuyển và giữ state cũ.

Hoàn tất nhập mới gọi refresh một lần. Các thay đổi busy chỉ cập nhật trạng thái control, không đọc lại ảnh. refresh đọc state ở nền rồi render trên main. Danh sách nút chỉ dựng lại khi IDs/thứ tự thay đổi. Thumbnail 256 px chỉ được tải cho vùng đang thấy và vùng lân cận; nút ngoài vùng thả UIImage. Preview active tối đa 1000 px được ưu tiên trước. ImageIO đọc trực tiếp từ URL và giải mã trước ở nền, có transform EXIF. NSCache có cost limit 20 MiB; đây là giới hạn của cache, không phải giới hạn tổng RSS của app. Preview và các tác vụ đang chạy vẫn cần bộ nhớ riêng.

Mỗi refresh có generation để callback cũ không ghi lên giao diện mới. Mỗi lần chỉnh ảnh thành công tăng revision của cache key. Các tác vụ decode, vẽ xoay/lật, nén và ghi ảnh chỉnh sửa ở nền. Màn hình crop nhận ảnh chuẩn hóa tối đa 1600 px như trước.

## Giữ giao thức daemon/tweak

IDs, images, start, cursors, targets, enabled và multiple vẫn theo schema cũ. nextForBundle: và các khóa reply jpeg/index/count không thay đổi. dataForID: vẫn trả NSData JPEG tối đa 1600 px, 8 MiB; ảnh EXIF được chuyển upright, không chuyển metadata gốc sang target. Ảnh JPEG-only từ bản cũ tiếp tục đọc được, không cần di trú.

Điểm khác bên trong là JPEG được tạo sau khi nhập: app chỉ chuẩn bị trước tối đa hai ảnh đầu của chuỗi ở hàng đợi utility, tối đa hai ảnh đồng thời. Không nén lại cả bộ vừa nhập. Các ảnh còn lại chỉ tạo JPEG khi được dùng. Khi daemon cần ảnh chưa chuẩn bị, dataForID: tự tạo JPEG và cache trên đĩa. Khóa flock riêng từng ID dùng chung giữa app/daemon tránh tạo trùng hay warm ảnh gốc ghi đè ảnh đã chỉnh. saveImage ghi JPEG thành công rồi mới bỏ source của ID đó. Xóa/thay danh sách dọn cả .source và .jpg của những ID thực sự bị loại, không quét/xóa những file chưa commit của batch khác. File khóa nhỏ được giữ lại để không tạo hai khóa độc lập cho cùng một ID.

## Giới hạn cần biết

Không khẳng định nhanh ngang FakePicture khi chưa đo trên cùng máy và cùng ảnh. Ảnh chỉ có trên iCloud vẫn phải tải từ mạng. Copy file, đọc metadata và provider cung cấp file vẫn tốn thời gian. Lưu 100 ảnh không thể bảo đảm tức thì.

Giai đoạn nhập không chờ JPEG, nên target chụp ngay trước khi cache nền xong sẽ chịu thời gian tạo JPEG đầu tiên. Mỗi ảnh chưa cache chịu chi phí chuẩn bị ở lần dùng đầu tiên; những lần sau đọc cache. Bản này tối ưu thời gian nhập và đáp ứng UI, không xóa chi phí decode/nén khỏi toàn hệ thống. Log import và JPEG prepare được tách để không báo nhầm chi phí bị dời sang nền là đã biến mất.

Thông báo Lưu N ảnh nghĩa là N file nguồn đã commit. File có metadata đọc được nhưng pixels bị hỏng vẫn có thể thất bại khi tạo thumbnail/JPEG sau đó; daemon giữ lỗi image-missing, không tự chuyển qua ảnh khác. Ảnh có định dạng mà ImageIO không decode được cần chọn lại từ Photos.

Giữ source cùng derivative cần thêm dung lượng lưu trữ. Source được dọn khi xóa/thay ảnh hoặc chỉnh sửa ảnh thành công. Không thay hook camera, không thêm hook CoreVideo/CoreMedia C, không giải quyết riêng độ tương thích Timemark trong bản tối ưu nhập này.

## Kiểm thử và đo

Trong Linux đã chạy sequence_test.c thật với -Wall -Wextra -Werror, qua 15 assertions. Đã kiểm tra sh -n các script, XML plist, cân bằng delimiter Objective-C, file/link framework và ZIP. Chưa có clang, xcrun, iOS SDK hay máy iPhone tại môi trường này, nên chưa compile/đo FPS, RAM và độ trễ thực tế. Kiểm tra tĩnh không thay cho build iOS.

Có tests/store_image_test.m biên dịch chính shared/VCStore.m bằng Foundation, ImageIO và CoreGraphics trên macOS. Chạy từ gốc repo:

```sh
sh tests/run-store-tests.sh
```

Bộ kiểm thử đó kiểm tra import chưa sinh JPEG, bản gốc giữ nguyên bytes, thứ tự, append/replace, EXIF, thumbnail nhỏ, nhiều reader tạo JPEG chung, giới hạn/giao thức JPEG, target/bật tắt/cursor, rollback, sửa ảnh, JPEG cũ và dọn file. Bộ native này đã viết nhưng chưa chạy ở Linux. Nó không giả lập PHPicker hay UI. Có thể thêm lệnh trên thành một bước của GitHub Actions macOS đang dùng, trước make package.

Build package như workflow hiện tại. Sau cài, thử một JPEG, một HEIC dọc có EXIF, nhiều ảnh chọn khác thứ tự album, thêm vào cuối, thay toàn bộ, hủy picker, xoay/lật/cắt, chọn ảnh bắt đầu, xóa ảnh trong lúc cache nền đang chạy. Ảnh iCloud kiểm tra riêng với ảnh đã nằm trên máy. Mở lại app và chụp qua target khi JPEG chưa cache và đã cache.

Log [VCAM_IOS] import files=... saved=... seconds=... (no JPEG conversion) đo từ khi picker trả results đến khi commit file. Log JPEG prepare ready=... seconds=... đo bước chuẩn bị riêng. Đây là log tiến trình app, không phải daemon.log.

## Tài liệu API

https://developer.apple.com/documentation/foundation/nsitemprovider/loadfilerepresentation(fortypeidentifier:completionhandler:)

https://developer.apple.com/documentation/photosui/phpickerconfiguration-c.class/preferredassetrepresentationmode

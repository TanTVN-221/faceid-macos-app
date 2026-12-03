# Bảo vệ cửa sổ Brave trên Mac

## Trải nghiệm sử dụng

Người dùng đã chọn macOS và xác thực bằng Touch ID hoặc mật khẩu. Mật khẩu trong thiết kế này là mật khẩu đăng nhập của tài khoản Mac hiện tại. Đề xuất cho bản đầu là một tiện ích trên thanh menu dành cho macOS 13 trở lên, dùng trên máy cá nhân để hạn chế người khác nhìn hoặc sử dụng Brave khi mượn máy.

1. Lần đầu, chủ máy bật bảo vệ Brave và bật tùy chọn mở tiện ích khi đăng nhập. Tiện ích hiển thị trạng thái đăng ký thực tế, kể cả khi còn chờ người dùng bật trong Cài đặt hệ thống.
2. Mỗi lần tiện ích khởi động, quyền mở Brave bắt đầu ở trạng thái khóa. Tiện ích kiểm tra cả Brave đang chạy sẵn. Chỉ hiện hộp thoại khi người dùng muốn vào Brave. Có thể chủ động chọn **Mở Brave** trên thanh menu để xác thực trước khi khởi chạy.
3. Nếu Brave được mở hoặc hiện lại từ Dock, Spotlight hay một liên kết khi đang khóa, tiện ích yêu cầu ẩn Brave, rồi mời xác thực. Sau khi thành công, hiện lại Brave và giữ nguyên tab. Nếu người dùng hủy hoặc xác thực lỗi, giữ trạng thái khóa và cho phép thử lại.
4. Quyền mở có hiệu lực cho phiên Brave hiện tại. Chuyển sang ứng dụng khác rồi quay lại vẫn dùng được. Thoát hẳn Brave, khóa màn hình, đổi người dùng, cho máy ngủ hoặc chọn **Khóa Brave ngay** đều thu hồi quyền. Khi chủ máy rời bàn mà máy vẫn mở, nút khóa ngay là cách chủ động bảo vệ.
5. Yêu cầu xác thực mới khi tắt bảo vệ hoặc thoát tiện ích từ menu. Tiện ích chạy trong phiên người dùng nên người có quyền điều khiển phiên vẫn có thể buộc thoát tiện ích. Chế độ ẩn chỉ tác động lên cửa sổ, còn dữ liệu hồ sơ Brave trên đĩa vẫn dùng cơ chế bảo vệ của hệ điều hành.

## Các hướng đã cân nhắc

Touch ID và mật khẩu Mac là lựa chọn của người dùng. macOS hiển thị hộp thoại xác thực và trả kết quả cho tiện ích. Thiết kế không cần camera, iPhone hoặc kho mật khẩu riêng. Với chính sách xác thực chủ tài khoản, macOS cũng có thể chấp nhận Apple Watch nếu chủ máy đã bật tính năng đó. Hướng dẫn thiết lập giải thích tùy chọn **Touch ID & Password → Apple Watch** cho người muốn giới hạn đúng hai cách đã chọn. [LocalAuthentication](https://developer.apple.com/documentation/localauthentication/lapolicy/deviceownerauthentication) · [Cài đặt Apple Watch trên Mac](https://support.apple.com/en-ie/guide/mac-help/mchl4f800a42/mac)

Chế độ ẩn là đề xuất cho bản đầu. Brave có thể xuất hiện thoáng qua trước khi tiện ích nhận thông báo hoặc trong lúc macOS khôi phục phiên. Lệnh ẩn cũng có thể thất bại. Nếu thử nghiệm cho thấy mức lộ không chấp nhận được thì dừng phát hành chế độ này. Với yêu cầu từ chối khởi chạy ở cấp hệ điều hành, cần một thiết kế Endpoint Security riêng và quyền do Apple cấp. Cơ chế chặn khởi chạy còn phải xử lý trường hợp Brave đang chạy sẵn. [AppKit](https://developer.apple.com/documentation/appkit/nsrunningapplication) · [Endpoint Security](https://developer.apple.com/system-extensions/)

## Các mốc triển khai

Ngưỡng nghiệm thu đề xuất cho mốc 1 là khung cửa sổ có thể xuất hiện thoáng qua, nhưng nếu đọc được tiêu đề tab, địa chỉ trang hoặc nội dung trước khi xác thực thì phép thử thất bại. Đây là quyết định cần chủ máy xác nhận. Dùng trang thử với chuỗi dễ nhận biết và xem lại bản ghi màn hình theo từng khung hình cho từng đường mở. Kết quả trên máy thử chỉ mô tả các trường hợp đã đo.

| Mốc | Cách làm | Điều kiện hoàn thành |
|---|---|---|
| 1. Thử cơ chế ẩn | Dùng Swift và AppKit để theo dõi tiến trình Brave Stable theo bundle identifier, qua các sự kiện khởi chạy, kích hoạt và hiện lại. Kiểm tra cả các tiến trình có sẵn khi bắt đầu. | Thử trực tiếp Dock, Spotlight, liên kết ngoài, nhiều cửa sổ, nhiều màn hình và toàn màn hình. Ghi nhận thời gian lộ nội dung và trường hợp không ẩn được. Khi ẩn thất bại phải báo rõ cho người dùng. |
| 2. Xác thực | Gọi LocalAuthentication bằng một ngữ cảnh mới cho mỗi lần mở khóa. Gộp các sự kiện trùng vào cùng một yêu cầu. Gắn kết quả với đúng phiên, ứng dụng và lần yêu cầu. | Touch ID và mật khẩu đều mở được. Hủy, lỗi, ngắt giữa chừng hoặc xác thực trả về sau khi đã khóa lại đều không cấp quyền. Máy thiếu Touch ID vẫn dùng được mật khẩu. |
| 3. Khởi động và khóa lại | Đăng ký mục đăng nhập bằng SMAppService. Chỉ lưu cấu hình bảo vệ. Giữ quyền đã mở trong bộ nhớ. Thu hồi quyền khi kết thúc phiên và ẩn Brave nếu còn chạy. | Thử đăng nhập có khôi phục cửa sổ, khóa màn hình không ngủ máy, ngủ rồi đánh thức, đổi người dùng và khởi động lại tiện ích. Mỗi lần phải yêu cầu xác thực mới trước khi cho hiện Brave qua tiện ích. |
| 4. Mở rộng | Lưu danh sách ứng dụng theo bundle identifier. Mỗi ứng dụng có trạng thái khóa riêng, dùng chung phần xác thực, theo dõi và ẩn cửa sổ. | Bản đầu chỉ bật Brave Stable. Dùng ứng dụng thứ hai trong kiểm thử để xác nhận mở khóa Brave không cấp quyền cho ứng dụng khác. |

Công cụ đề xuất là SwiftUI cho menu và cài đặt, AppKit cho sự kiện ứng dụng, LocalAuthentication cho xác thực và ServiceManagement cho mục đăng nhập. Người triển khai quyết định cách tổ chức mã. Việc xác định chính xác thời điểm khóa màn hình trên các phiên bản macOS hỗ trợ cần được kiểm tra bằng máy thật, kể cả khi màn hình khóa mà máy vẫn thức. [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)

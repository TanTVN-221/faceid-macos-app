# Kế hoạch triển khai Brave Guard
Thiết kế đã duyệt ở [bản macOS](../specs/2026-12-03-brave-macos-design.md). Dùng Swift, AppKit, LocalAuthentication và ServiceManagement trên macOS 13 trở lên.
- [x] Viết kiểm thử cho quyền theo ứng dụng, vòng đời yêu cầu và các lần khóa lại. Triển khai mô hình quyền trong bộ nhớ.
- [x] Theo dõi Brave Stable, ẩn các tiến trình đang chạy khi khóa và xác thực qua hộp thoại hệ thống. Bảo vệ cả thao tác tắt và thoát.
- [x] Đóng gói tiện ích thanh menu có trạng thái đăng nhập, hướng dẫn sử dụng và trang nghiệm thu với dấu hiệu riêng cho tiêu đề, URL và nội dung.
- [ ] Chạy kiểm thử, kiểm tra chữ ký và thử các đường mở trong điều kiện có quyền truy cập màn hình. Chỉ công nhận đạt mức riêng tư khi quan sát đủ từng khung hình.

Nghiệm thu hình ảnh đã dừng ở ca hiện lại cửa sổ. Hai khung hình còn đọc được chữ sau khi cải tiến lớp che. Xem [kết quả đo](../../../README.md).

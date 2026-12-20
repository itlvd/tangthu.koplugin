# Changelog

Mỗi bản phát hành có một mục `## v<phiên bản>`; GitHub Actions dùng mục đó làm ghi chú release.

## v1.2.4

- Keep pending reading positions when closing a book during suspend. Defer new uploads until the device wakes.
- Use cached statistics on the sleep screen and skip settings writes when book details stay the same. Open statistics to refresh totals.
- Only import credentials from HTTPS OPDS catalogs at read.io.vn or custom catalogs named Tàng Thư or Tang Thu. Authenticated requests no longer follow redirects. Use the final site URL for manual sign-in.

## v1.2.3

- Translated the entire plugin UI into English: menus, dialogs, sync status notifications, quick sync gestures, reading statistics/insights tabs, sleep screen card, and all 45 achievements.
- Updated number, duration, hour, and date formatting to English conventions.

## v1.2.2

- Đặt **Đồng bộ Tàng Thư** và menu **Tàng Thư** lên đầu tab Công cụ (cả khi đọc sách lẫn ngoài thư viện; tôn trọng file `*_menu_order.lua` nếu người dùng đã tự sắp xếp).
- Bấm **Đồng bộ Tàng Thư** ở cấp ngoài để đồng bộ ngay mà không cần mở submenu; sắp xếp lại submenu đưa các thao tác đồng bộ và thống kê lên trên.
- Thêm mục chọn nhanh **Cử chỉ đồng bộ Tàng Thư** ở cả *Cài đặt › Chạm và cử chỉ* và *Công cụ › Tàng Thư* (ghi trực tiếp vào Trình quản lý cử chỉ gốc của KOReader, hỏi xác nhận khi trùng cử chỉ), đồng thời mở rộng action `Tàng Thư: đồng bộ ngay` cho cả thư viện và khi đọc sách.

## v1.2.1

- Đồng bộ chạy nền, có thông báo nhỏ giữa màn hình. Mặc định đồng bộ bằng tay.
- Có thể bật tự lấy khi mở sách hoặc khi thức máy đã có Wi-Fi, và tự gửi khi đóng sách. Nếu đã lật trang trong lúc lấy vị trí mới, plugin hỏi trước khi nhảy.
- Gộp vị trí đọc, highlight, ghi chú và thống kê vào một yêu cầu qua địa chỉ Tàng Thư đang dùng.

## v1.2.0

Thống kê đọc ngay trên máy đọc và trên web Tàng Thư (menu Công cụ › Tàng Thư › Thống kê đọc):

- Tổng quan 7 ngày qua, chuỗi ngày và chuỗi tuần đọc liên tiếp, năm và 12 tháng, lịch đọc, thói quen (bản đồ nhiệt, giờ và thứ hay đọc), kỷ lục và các mốc giờ đọc.
- Sách đang đọc: % đã đọc, tốc độ, thời gian còn lại, ngày dự kiến đọc xong, chương này còn bao lâu.
- 45 thành tích và mục tiêu đọc năm (dùng chung với trang web).
- Dùng thống kê làm màn hình ngủ, có thể đặt trên ảnh bìa sách.
- Số liệu gộp từ mọi máy đọc và trang web của cùng tài khoản; dùng được cả ở trình quản lý file.

Cần bật Thống kê đọc có sẵn của KOReader. Cài qua App Store (tìm "tangthu") hoặc giải nén tangthu.koplugin.zip vào koreader/plugins/.

## v1.0.0

Bản đầu tiên: đồng bộ vị trí đọc giữa KOReader và Tàng Thư. Cài qua App Store (tìm "tangthu") hoặc giải nén tangthu.koplugin.zip vào koreader/plugins/.

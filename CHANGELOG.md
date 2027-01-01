# Changelog

Mỗi bản phát hành có một mục `## v<phiên bản>`; GitHub Actions dùng mục đó làm ghi chú release.

## v1.2.8

- The plugin now appears as KeepaPage in KOReader. It still recognizes existing Tàng Thư OPDS catalogs. Keep the folder name `tangthu.koplugin` when updating.
- Sync uses the time you read, including offline reading and deliberate jumps back. If the reading order is unclear, choose **Keep this device**, **Use other device** or **Decide later**. Open the book and tap **Sync KeepaPage** to return to a pending choice.
- Independent changes to notes, colors and highlight styles merge automatically. Compare conflicting notes and review deletions before replacing either copy. Your choice is checked against the latest version.
- Optionally upload after 10 seconds without a page turn or annotation edit. This is off by default and uses an existing network connection. Sleep and close cancel the timer.

The new conflict controls require an updated server. To install manually, extract `tangthu.koplugin.zip` into `koreader/plugins/` and restart KOReader.

## v1.2.7

- Fetch no longer uploads edits. Sync transfers changed highlights in bounded pages. Stale deletions and simultaneous note edits stay pending for review.
- Remember offline highlights and notes across close, sleep and sign-out. Reconnecting to the same account restores pending work.
- Restore reading positions on a new copy on the same device, defer unsafe jumps and avoid automatic confirmation dialogs.
- Reduce repeated Wi-Fi requests, skip unchanged statistics downloads and yield between groups of annotation updates. Install the updated API first.

## v1.2.6

- Highlights stay on the device when the book was edited and republished after you downloaded it, and land on the right text on both sides (needs the updated Tàng Thư server).
- Notes longer than 5,000 characters are no longer cut on the device. The website still shows the first 5,000.
- Sync the highlight style (lighten, underline, strikethrough, invert), and keep colors the website lacks, such as orange, on highlights made there.
- If the built-in Progress sync was syncing automatically with Tàng Thư, auto-fetch and auto-upload are now switched on when this plugin takes over. You can turn them off in the Tàng Thư menu.
- Say so when the latest position is in a chapter your download does not have, also when the server already knows it.

## v1.2.5

- Keep every reading position that was not uploaded yet, also with manual sync: read, close the book, then sync later from the book or the library and it is sent. Before, only pages turned since opening the book counted.
- Send how long ago a position was read, so an offline or delayed upload no longer replaces newer reading on the web or another device (needs the updated Tàng Thư server).
- Ask before jumping when you read both here and elsewhere, and offer the web position that a sync just replaced.
- With auto-upload on, locking the device with a book open saves the position and sends it after waking or when Wi-Fi returns.
- No longer jump to page 1 when the synced chapter is missing from an older download. The plugin says so and suggests downloading the book again.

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

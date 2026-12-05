# Tàng Thư – KOReader plugin

Đồng bộ vị trí đọc giữa [KOReader](https://koreader.rocks), trang web Tàng Thư và các máy đọc khác.

- Không cần cài đặt gì thêm nếu KOReader đã có danh mục OPDS Tàng Thư: plugin tự dùng tài khoản đó.
- Mặc định đồng bộ bằng tay: nút **Đồng bộ Tàng Thư** và menu **Tàng Thư** được đặt ngay đầu tab Công cụ (1 lần bấm đồng bộ luôn), hoặc chọn nhanh cử chỉ đồng bộ (chạm đúp/giữ góc màn hình) trong **Cài đặt › Chạm và cử chỉ › Cử chỉ đồng bộ Tàng Thư** hay **Tàng Thư › Cử chỉ đồng bộ nhanh**. Việc gọi mạng chạy nền và có thông báo nhỏ giữa màn hình. Có thể bật riêng tự lấy về khi mở sách hoặc khi thức máy đã có kết nối, và tự gửi khi đóng sách. Lật trang và ngủ máy không gọi mạng. Vị trí được giữ lại nếu mất kết nối.
- Mỗi lần nhảy trang đều báo vị trí lấy từ đâu (chương, web hay máy nào) và có thể quay lại chỗ cũ. Nếu bạn đã lật trang trong lúc chờ kết quả, plugin hỏi trước khi nhảy.
- Đồng bộ highlight và ghi chú hai chiều với trang web (KOReader 2024.04 trở lên, sách tải từ Tàng Thư).
- **Thống kê đọc** ngay trên máy đọc và trên web, kể cả làm **màn hình ngủ** (xem bên dưới).
- Khi đã đăng nhập, plugin tạm tắt "Progress sync" có sẵn (chỉ trong bộ nhớ) nếu nó trỏ cùng máy chủ Tàng Thư. Gỡ plugin thì Progress sync hoạt động lại như cũ.

## Cài đặt

### Cách 1: qua App Store (khuyên dùng)

1. Cài [App Store cho KOReader](https://github.com/omer-faruq/appstore.koplugin) nếu chưa có: chép thư mục `appstore.koplugin` vào `koreader/plugins/` rồi khởi động lại KOReader.
2. Mở **Tools (biểu tượng cờ lê) › App Store**, tìm **tangthu** rồi bấm **Install**.
   - Nếu không thấy trong kết quả tìm kiếm, chọn **Install plugin from URL** và nhập `itlvd/tangthu.koplugin`.
3. Khởi động lại KOReader.

Về sau App Store sẽ báo khi có bản mới.

### Cách 2: cài thủ công

1. Tải `tangthu.koplugin.zip` ở trang [Releases](https://github.com/itlvd/tangthu.koplugin/releases/latest).
2. Giải nén vào thư mục `plugins` của KOReader, giữ nguyên thư mục `tangthu.koplugin`:

   | Máy | Thư mục |
   |---|---|
   | Kindle | `/mnt/us/koreader/plugins/` |
   | Kobo | `/mnt/onboard/.adds/koreader/plugins/` |
   | PocketBook | `/mnt/ext1/applications/koreader/plugins/` |
   | Android | `koreader/plugins/` trong bộ nhớ trong |

3. Khởi động lại KOReader.

## Sử dụng

Nếu KOReader đã có danh mục OPDS Tàng Thư (có tên đăng nhập và mật khẩu), plugin tự đăng nhập ở lần mở sách đầu tiên.

Nếu chưa, bấm **Công cụ › Đồng bộ Tàng Thư** (hoặc vào **Công cụ › Tàng Thư › Đăng nhập Tàng Thư…**) và nhập địa chỉ trang, tên đăng nhập, mật khẩu OPDS (xem trong Cài đặt cá nhân trên web).

Để đồng bộ chỉ bằng một thao tác mà không cần mở menu, chọn cử chỉ nhanh trong **Cài đặt › Chạm và cử chỉ › Cử chỉ đồng bộ Tàng Thư** (hoặc **Công cụ › Tàng Thư › Cử chỉ đồng bộ nhanh**). Các thao tác *Tàng Thư: đồng bộ ngay* (dùng được ở cả thư viện lẫn khi đọc sách), *Gửi vị trí của máy này*, *Lấy vị trí mới nhất* cũng gán được tự do trong Trình quản lý cử chỉ (Gesture manager).

## Thống kê đọc

Menu **Công cụ › Tàng Thư › Thống kê đọc** (có cả khi đang đọc sách lẫn ở trình quản lý file). Số liệu lấy từ **Thống kê đọc có sẵn của KOReader** (Công cụ › Thống kê đọc phải đang bật), gộp với các máy đọc khác và thời gian đọc trên web Tàng Thư của cùng tài khoản. Trang web có cùng các số liệu này ở menu tài khoản › **Thống kê đọc**.

Cửa sổ thống kê có các thẻ (vuốt trái/phải để chuyển, vuốt xuống để đóng):

- **Tổng quan**: 7 ngày qua (biểu đồ, chạm để đổi thời gian ↔ số trang, so với 7 ngày trước), chuỗi ngày và chuỗi tuần đọc liên tiếp, năm nay, mục tiêu năm, thành tích, tổng cộng.
- **Năm**: giờ đọc, số ngày đọc, số trang, sách đọc xong; biểu đồ 12 tháng (chạm một cột để xem sách đọc trong tháng); danh sách sách đã đọc và đã đọc xong.
- **Lịch**: lịch tháng tô theo thời gian đọc mỗi ngày, khung đậm là chuỗi dài nhất; chuỗi hiện tại và dài nhất.
- **Thói quen**: bản đồ nhiệt các tuần gần đây, giờ trong ngày và thứ trong tuần hay đọc nhất.
- **Kỷ lục**: ngày đọc lâu nhất, nhiều trang nhất, chuỗi dài nhất, các mốc giờ đọc (1, 5, 10, 25, 50, 100… giờ).
- **Sách**: sách đang đọc (hoặc đọc gần nhất): % đã đọc, tốc độ (trang/giờ), thời gian còn lại, ngày dự kiến đọc xong, chương này còn bao lâu, 14 ngày qua.
- **Thành tích**: 45 thành tích (sách đọc xong, giờ đọc, số trang, chuỗi ngày, cú đêm, dậy sớm…), có ngày đạt và tiến độ của cái chưa đạt. Thành tích mới được báo khi đóng sách.
- **Mục tiêu năm**: số cuốn muốn đọc xong trong năm, dùng chung với trang web.

Một cuốn được tính là **đọc xong** khi đọc tới 99 % hoặc khi đặt trạng thái sách là *Đã đọc xong* trong KOReader.

### Màn hình ngủ

**Thống kê đọc › Màn hình ngủ › Dùng thống kê đọc làm màn hình ngủ**. Tắt mục này thì màn hình ngủ trước đó được dùng lại.

- **Nội dung**: tổng quan, sách đang đọc, lịch đọc, thói quen, kỷ lục, hoặc ngẫu nhiên mỗi lần.
- **Nền**: nền trắng (theo chế độ đêm), hoặc **ảnh bìa sách kèm thẻ thống kê** (% đã đọc, ngày dự kiến xong, hôm nay, 7 ngày, chuỗi, mục tiêu năm).
- **Xem thử** để xem ngay mà không cần tắt máy.

Thông điệp màn hình ngủ và cử chỉ mở khoá của KOReader vẫn hoạt động như bình thường. Nếu gỡ plugin khi đang dùng nó làm màn hình ngủ, hãy chọn lại màn hình ngủ khác trong Cài đặt › Màn hình › Màn hình ngủ.

### Đồng bộ thống kê

Khi bật tự động đồng bộ, thống kê chạy nền tối đa mỗi giờ lúc về thư viện sau khi đóng sách hoặc khi mở màn hình thống kê. Chọn **Đồng bộ thống kê ngay** để gửi và lấy dữ liệu bất kỳ lúc nào. Plugin dùng địa chỉ trang Tàng Thư đã cấu hình và gộp các dữ liệu cần đồng bộ vào một request nếu máy chủ hỗ trợ.

Các thao tác *Thống kê đọc*, *Thống kê sách đang đọc* và *Thành tích đọc* cũng gán được vào cử chỉ.

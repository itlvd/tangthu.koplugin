# Tàng Thư – KOReader plugin

Đồng bộ vị trí đọc giữa [KOReader](https://koreader.rocks), trang web Tàng Thư và các máy đọc khác.

- Không cần cài đặt gì thêm nếu KOReader đã có danh mục OPDS Tàng Thư: plugin tự dùng tài khoản đó.
- Tự đồng bộ khi mở/đóng sách, khi ngừng lật trang, khi máy ngủ/thức và khi có Wi-Fi trở lại. Lúc mất mạng thì vị trí được xếp hàng đợi gửi sau.
- Mỗi lần nhảy trang đều báo vị trí lấy từ đâu (chương, web hay máy nào) và có thể quay lại chỗ cũ.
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

Nếu chưa, mở một cuốn sách rồi vào menu **Tàng Thư – đồng bộ vị trí đọc › Đăng nhập Tàng Thư…** và nhập địa chỉ trang, tên đăng nhập, mật khẩu OPDS (xem trong Cài đặt cá nhân trên web).

Các thao tác *Đồng bộ ngay*, *Gửi vị trí của máy này*, *Lấy vị trí mới nhất* cũng gán được vào cử chỉ (Gesture manager).

# SmartParking iOS (Native SwiftUI — Unsigned IPA via Codemagic)

Thư mục này **độc lập hoàn toàn** với `apk/`, `pc/`, `sv/`, `web/`. Không dùng thư viện ngoài (0 CocoaPods / 0 SwiftPM), biên dịch trực tiếp bằng Apple SDK trên Codemagic trong ~1–2 phút.

## Tính năng chính
- **Giao diện kiểu Shopee** tối giản, nút tròn cam **`Cổng xe`** nổi bật ở giữa thanh điều hướng 5 tab (`Tra cứu` · `Quản trị` · `Cổng xe` · `Bộ nhớ` · `Log lỗi`).
- **Camera gốc AVFoundation**: quét QR thẻ xe offline (không cần mạng), hỗ trợ ống kính góc rộng `0.5x` / `1x` / `Triple`, thanh tiêu cự `0.5x–3.0x` lưu theo từng người dùng, tự ẩn thanh công cụ khi chụp ảnh.
- **Chế độ Độc lập (ưu tiên SV Relay + dự phòng trực tiếp MySQL/FTPS)**: tương thích 100% mã hóa ảnh `AES-256-GCM` (`SPENC1`) với PC/SV/APK, tự đóng dấu watermark (biển số, mã thẻ, giờ VN UTC+7, người trực, GPS).
- **Chế độ Máy con LAN**: quét QR kết nối vào Máy chủ PC/Android cùng mạng WiFi, hàng đợi offline tự gửi khi có mạng lại.
- **Lưu trữ SQLite offline** (`parking_ios.db`), **Kiểm kê thẻ**, **Quản trị trạm / gỡ kẹt / bảng giá**, **Tra cứu & phóng to/xoay 90° ảnh**, **Bộ đàm PTT IMA-ADPCM 8kHz**, **Log lỗi trên RAM tự xóa sau 15 phút**.

## Cách đẩy lên GitHub & Build `.ipa` bằng Codemagic

### Bước 1: Tạo repo GitHub riêng cho thư mục `ios/`
Mở PowerShell ngay trong thư mục `c:\Users\Administrator\Desktop\Giuxe\ios`:
```powershell
cd c:\Users\Administrator\Desktop\Giuxe\ios
git init
git add .
git commit -m "Initial SmartParking iOS SwiftUI app"
git branch -M main
git remote add origin https://github.com/<TEN_GITHUB_CUA_BAN>/<TEN_REPO>.git
git push -u origin main
```
*(Nếu bạn push nguyên cả thư mục `Giuxe`, trên Codemagic hãy bật **Project root** = `ios` hoặc copy `ios/codemagic.yaml` ra root.)*

### Bước 2: Liên kết Codemagic
1. Đăng nhập https://codemagic.io bằng tài khoản GitHub.
2. Bấm **Add application** → chọn repo GitHub vừa tạo.
3. Codemagic sẽ tự nhận diện file `codemagic.yaml` và workflow **`SmartParking iOS (Unsigned IPA)`**.
4. Bấm **Start new build** (không cần tải chứng chỉ Apple Developer \$99).
5. Chờ build xong (~2–3 phút), tải file **`SmartParking_iOS_v1.0.0_unsigned.ipa`** trong mục **Artifacts**.

### Bước 3: Cài `.ipa` lên iPhone
- **Sideloadly** / **AltStore** (miễn phí bằng Apple ID, gia hạn 7 ngày/lần), hoặc
- **TrollStore** / **ESign** (chứng chỉ cá nhân/p12 nếu có).

## Lưu ý
- iOS **không hỗ trợ** BLE Mesh chạy nền khi tắt màn hình như Android.
- Khi cần thay đổi phiên bản hoặc server SV mặc định, chỉnh `MARKETING_VERSION` trong `project.yml` và `svRelayUrl` trong `SmartParking/Core/Models.swift` (hoặc đổi ngay trong tab **Bộ nhớ** của app).
- **Bundle ID**: `com.tbgroup.smartparking.ios` (khác biệt với Android để quản lý rõ ràng).
- Để tương thích cổng kiểm tra phiên bản trên `api.php`, app gửi header `X-App-Platform: apk` / `client_ver: 3.9.14`.

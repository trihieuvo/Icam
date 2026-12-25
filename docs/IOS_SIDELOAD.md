# Hướng dẫn cài bản IPA lên iPhone từ Linux

CI trên GitHub Actions tạo ra file `Icam-<version>-ios-unsigned.ipa` (không ký chứng chỉ Apple Developer trả phí) để bạn có thể tự cài lên iPhone bằng tài khoản Apple miễn phí.

## Cách tải IPA

1. Vào tab **Actions** trên repo GitHub `Icam`.
2. Chọn workflow **iOS** và tải artifact `Icam-<version>-ios-unsigned.ipa`.

## Cách cài lên iPhone

- **SideStore** (khuyên dùng nếu muốn tự gia hạn 7 ngày trực tiếp trên iPhone qua Wi-Fi).
- **Sideloader** hoặc công cụ ký trên Linux/Windows hỗ trợ cài file `.ipa` bằng Apple ID miễn phí.

## Lưu ý với tài khoản Apple miễn phí

- Chứng chỉ miễn phí hết hạn sau **7 ngày** (cần ký lại hoặc để SideStore tự gia hạn).
- Giới hạn tối đa **3 ứng dụng sideload** hoạt động cùng lúc trên một máy.
- Lần đầu cài xong, vào **Cài đặt -> Cài đặt chung -> Quản lý VPN & Thiết bị** trên iPhone để tin cậy tài khoản của bạn.

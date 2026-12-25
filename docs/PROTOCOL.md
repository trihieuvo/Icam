# Đặc tả giao thức khung Icam (v1)

Giao thức dùng chung giữa ứng dụng iOS (`trihieuvo/Icam`) và máy chủ máy tính (`trihieuvo/Icam-server`) cho cả kết nối USB (`usbmuxd`) lẫn Wi-Fi LAN trên nền TCP cổng **`54321`** (Bonjour `_icam._tcp`).

## 1. Cấu trúc khung gói tin (Frame)

Mỗi gói tin gồm một phần đầu cố định **24 byte** theo thứ tự byte **big-endian** (network byte order), theo sau là phần dữ liệu `payload` dài đúng `payload_len` byte.

| Offset | Kích thước | Kiểu | Trường | Mô tả |
|---:|---:|---|---|---|
| 0 | 4 | `[u8; 4]` | `magic` | Hằng số ASCII `ICAM` (`0x49 0x43 0x41 0x4D`) |
| 4 | 1 | `u8` | `version` | Phiên bản giao thức, hiện tại là `1` |
| 5 | 1 | `u8` | `kind` | Loại luồng: `1` = Video, `2` = Audio, `3` = Control, `4` = Heartbeat |
| 6 | 1 | `u8` | `codec` | Mã định dạng dữ liệu bên trong payload |
| 7 | 1 | `u8` | `flags` | Cờ bit (`0x01` = Keyframe, `0x02` = Config/SPS-PPS, `0x04` = End of Stream) |
| 8 | 4 | `u32` | `sequence` | Số thứ tự tăng dần để phát hiện gói nhảy hoặc mất |
| 12 | 8 | `u64` | `pts_us` | Mốc thời gian tính bằng micro-giây từ chung đồng hồ nguồn |
| 20 | 4 | `u32` | `payload_len` | Độ dài phần payload theo byte (giới hạn tối đa 16 MiB) |
| 24 | `N` | `[u8; N]` | `payload` | Dữ liệu thực tế |

## 2. Bảng mã `codec`

| Giá trị | Tên | Áp dụng cho `kind` | Ghi chú |
|---:|---|---|---|
| `0` | `None` | Heartbeat | Payload rỗng |
| `1` | `H264AnnexB` | Video | NAL units phân tách bằng start code `00 00 00 01` |
| `2` | `HevcAnnexB` | Video | Dự phòng cho HEVC/H.265 |
| `16` | `PcmS16Le` | Audio | 48kHz, 16-bit signed little-endian, mono |
| `17` | `Opus` | Audio | Khung nén Opus 20ms |
| `32` | `JsonUtf8` | Control | Thông điệp điều khiển JSON UTF-8 |

## 3. Thông điệp điều khiển JSON (`kind = 3`, `codec = 32`)

Mọi gói `Control` chứa một object JSON UTF-8 có trường `"type"` và (tuỳ loại) `"payload"`:

| `type` | Hướng | `payload` |
|---|---|---|
| `hello` | iOS → PC | `device_name`, `protocol_version`, `app_version`, `available_lenses`, `active_lens`, `preset`, `bitrate_bps`, `audio_enabled`, `audio_mode`, `audio_sample_rate`, `audio_channels`, `orientation` |
| `set_camera` | PC → iOS | Tuỳ chọn: `lens` (`ultra_wide` / `wide` / `telephoto` / `front`), `focus_exposure_locked`, `mirror_front`, `orientation` (`landscape_right` / `landscape_left` / `portrait`) |
| `set_video` | PC → iOS | Tuỳ chọn: `preset` (`720p30` / `1080p30` / `1080p60`), `bitrate_bps` |
| `set_audio` | PC → iOS | Tuỳ chọn: `enabled`, `mode` (`raw` / `voice_chat`) |
| `set_dim_screen` | PC → iOS | `enabled` (`bool`) |
| `request_keyframe` | PC → iOS | Không có trường `payload` |
| `status` | iOS → PC | `active_lens`, `preset`, `fps`, `bitrate_bps`, `audio_enabled`, `audio_mode`, `dim_screen`, `focus_exposure_locked`, `orientation`, `dropped_frames`, tuỳ chọn: `battery_percent` (`0..100`), `thermal_state` (`nominal` / `fair` / `serious` / `critical`) |

## 4. Vector kiểm thử chuẩn (Cross-language Test Vector)

Cả Rust (`trihieuvo/Icam-server`) và Swift (`ios/Icam/Protocol`) đều kiểm tra trên cùng header mẫu sau:

- `magic`: `"ICAM"`
- `version`: `1`
- `kind`: `Video` (`1`)
- `codec`: `H264AnnexB` (`1`)
- `flags`: `KEYFRAME | CONFIG` (`0x03`)
- `sequence`: `42` (`0x0000002A`)
- `pts_us`: `1_000_000` (`0x00000000000F4240`)
- `payload_len`: `1024` (`0x00000400`)

Chuỗi 24 byte hex tương ứng:

```text
49 43 41 4D 01 01 01 03 00 00 00 2A 00 00 00 00 00 0F 42 40 00 00 04 00
```

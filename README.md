<div align="center">
  <img src="resources/logo.png" width="90" alt="LEM Plus">
  <h1>LEM Plus</h1>
  <p>Bản mod Messenger cho iPhone của iOSVN: chống thu hồi, riêng tư, Liquid Glass.</p>
</div>

Phát triển từ (fork) [Messenger Plus](https://github.com/shajon-dev/Messenger-Plus) của S. SHAJON, giấy phép GPLv3. Phần dưới của iOSVN được viết thêm lên trên bản đó.

## Mới nhất: 1.4.7

- **Nhật ký không còn thông tin riêng:** bỏ tên người, số cuộc trò chuyện, link và nội dung tin nhắn trước khi ghi. Đừng đăng công khai tệp nhật ký xuất từ bản cũ hơn.
- **Chống thu hồi tin nhắn** dùng cách của 1.4.6: chỉ sửa đúng chỗ Messenger đổi tin thành "đã thu hồi".

## Tính năng

**Tin nhắn**
- Chống thu hồi tin nhắn.
- Xem ảnh một lần nhiều lần, nhấn giữ để lưu ảnh đang xem, tự lưu tin thoại đang phát.
- Gửi ảnh và video HD.
- Tự động trả lời, báo khi người quan trọng thay đổi.

**Riêng tư**
- Ẩn đã xem, ẩn dòng đang nhập, ẩn thông báo chụp màn hình.
- Xem tin không để lại dấu.
- Khoá Face ID từng cuộc trò chuyện, che nội dung trong đa nhiệm, ẩn xem trước thông báo.

**Giao diện**
- Liquid Glass cho tên, nút gọi, thông báo và thanh dưới (cần iOS 26 trở lên).
- Ảnh nền riêng cho từng cuộc trò chuyện, viền kính, ảnh đại diện bo vuông, đổi icon app.
- Chữ đậm, nghiêng, gạch chân, cầu vồng, neon, font tròn.

**Dọn gọn**
- Ẩn Meta AI, "Also from Meta", hàng tin, bong bóng ghi chú, gợi ý kết bạn, tab Mọi người và Thông báo.

**Khác**
- Mở link ngoài Messenger, xoay ngang, một công tắc tạm tắt toàn bộ LEM.

Mở cài đặt: nhấn giữ chữ **Messenger** phía trên danh sách chat, hoặc chạm hàng của mod trong menu.

## Cài đặt

- **Jailbreak:** tệp `.deb` đúng loại (`rootless`, `rootfull`, `roothide`) ở [Releases](https://github.com/iOSVNNews/LEM-Plus/releases).
- **TrollStore:** gói TrollFools ở Releases, tiêm vào Messenger bạn đã cài.
- **Ký tay (Feather, Ksign, AltStore...):** tự build với IPA Messenger đã giải mã của bạn.

Repo này không phát hành tệp `.ipa`, vì trong đó có mã của Messenger. Xem [chính sách phát hành](.github/RELEASE-POLICY.md).

## Build

Trên Linux/macOS có [Theos](https://theos.dev):

```
python3 build.py --rootless
```

Hướng dẫn đầy đủ bằng tiếng Anh của bản gốc: [docs/README-Messenger-Plus.md](docs/README-Messenger-Plus.md).

## Giấy phép

GPLv3. Xem [giấy phép](LICENSE), [ghi công](THIRD_PARTY_NOTICES.md) và [bảo mật](SECURITY.md).

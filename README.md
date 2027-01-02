# beary

## 下载

- **iOS 安装包**：[GitHub Releases](https://github.com/coolcoolteddy/beary-ios/releases)
- **产品页**：[teddyhn.com/app](https://teddyhn.com/app)

## 技术栈

- iOS 端：Swift + UIKit，原生开发
- 数据：本地优先，日记与媒体保存在设备上，经你选择的 iCloud 或局域网在自己的设备间同步，不经 Beary 服务器常规同步。符合条件的 TestFlight 另有直连用户自选 HTTPS WebDAV 服务的试用；个人设置、头像与昵称不随日记同步。
- 后端：Cloudflare Workers + D1，服务历史账号兼容、会员核验、公告及明确授权的在线功能。新本机用户写日记无需 Beary 登录；免登录 MCP 首次配对客户端入口不代表后台已接通。详见 [本地与联网边界](docs/local-first.md)。

## 相关链接

- 主站：https://teddyhn.com
- 产品页与下载：https://teddyhn.com/app
- 交流群：https://t.me/Bearycommunity
- 反馈：hi@teddyhn.com

## 开发者

```sh
git clone https://github.com/coolcoolteddy/beary-ios
```

用 Xcode 打开 `ios/App/App.xcodeproj`，选模拟器或真机，点 ▶ 运行。

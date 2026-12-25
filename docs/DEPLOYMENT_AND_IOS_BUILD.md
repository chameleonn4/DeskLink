# DeskLink 部署、跨外网组网与 iOS / iPadOS 原生构建指南

---

## 1. 两种跨外网连接方案（可同时使用）

### 方案 A：免公网服务器（Tailscale / EasyTier 异地组网直连 —— 零成本首选）
1. 在 **Windows 台式机（被控端）**、**Windows 笔记本**、**iPad Air**、**iPhone** 上安装 [Tailscale](https://tailscale.com)（或开源 [EasyTier](https://github.com/EasyTier/EasyTier)）并登录同一账号。
2. 在台式机上启动 `desklink-host.exe`，控制台会打印类似 Tailscale 虚拟局域网地址：
   ```text
   ws://100.xx.xx.xx:19820/ws
   ```
3. 在笔记本 / iPad / iPhone 的 DeskLink 客户端中添加设备：
   - **连接模式**：直连模式（Direct）
   - **主机地址**：`ws://100.xx.xx.xx:19820/ws`（同 Wi-Fi 下也可填局域网 IP `ws://192.168.x.x:19820/ws`）
   - **访问密码**：填入 Host 控制台显示的密码（如 `DL-xxxxxx`）
4. 点击「连接」，即可低延迟直连控制！

### 方案 B：公网云服务器自建信令 + TURN 中继（无需安装第三方 VPN App）
如果你有一台公网 VPS（最低配 1C1G 即可）：
1. 将仓库中的 `signaling-server/` 目录上传到 VPS。
2. 如需应对公司/校园严格对称 NAT 防火墙，编辑 `signaling-server/docker-compose.yml` 取消 `coturn` 注释并填入 VPS 公网 IP 与强密码，放行端口 `19821/tcp`、`3478/udp`、`3478/tcp`、`49152-49300/udp`。
3. 运行一键启动：
   ```bash
   cd signaling-server
   docker compose up -d
   ```
4. 在 Windows 台式机启动 Host 时附加 `--relay-url` 参数（或在 `config.local.json` 中配置 `relay_signaling_url`）：
   ```powershell
   desklink-host.exe --relay-url ws://YOUR_VPS_IP:19821/ws
   ```
5. 客户端选择「公网信令模式」，填入 `ws://YOUR_VPS_IP:19821/ws`、设备 ID 与访问密码，WebRTC 会优先自动 P2P 打洞直连（不消耗服务器流量），仅在极端网络下自动回退 TURN 中继。

---

## 2. Windows 笔记本原生客户端运行与打包

在安装有 Flutter SDK 的 Windows 机器上：
```powershell
cd client-flutter
flutter pub get
flutter run -d windows
# 编译独立 Release 可执行目录
flutter build windows --release
```
生成的可执行文件位于 `client-flutter\build\windows\x64\runner\Release\`，可直接拷贝至你的 Windows 笔记本运行。

---

## 3. iPad Air / iPhone 原生 App 构建与安装指南

由于苹果生态限制，编译 iOS / iPadOS 原生 `.ipa` 需要在 macOS + Xcode 环境下完成（本项目 `client-flutter/` 已完整配置好 iOS/iPadOS 原生权限与外接键鼠支持）：

### 方式一：本地 Mac + Xcode（推荐）
1. 将本仓库同步到 Mac（`git clone` 或局域网拷贝）。
2. 安装 Flutter 与 CocoaPods 后执行：
   ```bash
   cd client-flutter
   flutter pub get
   cd ios && pod install && cd ..
   open ios/Runner.xcworkspace
   ```
3. 在 Xcode 中选中 `Runner` -> `Signing & Capabilities`：
   - 勾选 **Automatically manage signing**，选择你的个人 Apple ID Team（免费账号可用，或使用付费开发者账号免 7 天重签）。
   - 用数据线连接 iPad Air 或 iPhone，点击运行即可直接安装全原生 App。

### 方式二：无 Mac 时使用 GitHub Actions 云端自动构建未签名 IPA
- 可在 GitHub 私有仓库配置 `macos-latest` workflow 运行 `flutter build ios --release --no-codesign`，打包为 `.ipa` 后使用 **SideStore / AltStore / 个人自签工具** 安装到 iPad Air 和 iPhone。

---

## 4. iPad / iPhone 使用技巧
- **外接妙控键盘 / 蓝牙鼠标**：连接即用，客户端内置「Apple 键盘智能映射」开关，开启后 `Command + C/V/Z/A/S` 自动映射为 Windows 的 `Ctrl + C/V/Z/A/S`。
- **触控双模式**：顶部 Clear Glass 胶囊栏可随时一键切换「触控板模式（单指推光标、轻点左键、双指轻点右键、双指滚轮）」与「直触模式（指哪点哪 + 双指捏合放大）」。

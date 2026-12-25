<div align="center">

# DeskLink

**免费开源、零订阅费、2K 120Hz 全原生跨平台个人远程控制系统**

Windows 台式机（被控端） · Windows 笔记本 / iPad Air / iPhone（全原生控制端）

<p>
  <a href="https://github.com/chameleonn4/DeskLink/releases/latest/download/DeskLink-v1.0.0-Windows-x64.zip">
    <img src="https://img.shields.io/badge/%E2%AC%87%EF%B8%8F_%E4%B8%8B%E8%BD%BD_DeskLink_Windows_%E4%B8%80%E9%94%AE%E5%AE%89%E8%A3%85%E5%8C%85-v1.0.0-C96442?style=for-the-badge" alt="下载 DeskLink Windows 一键安装包" />
  </a>
  &nbsp;
  <a href="https://github.com/chameleonn4/DeskLink/releases/latest">
    <img src="https://img.shields.io/badge/%E6%9F%A5%E7%9C%8B%E5%85%A8%E9%83%A8%E5%8F%91%E5%B8%83%E7%89%88%E6%9C%AC-Releases-1C1917?style=for-the-badge" alt="GitHub Releases" />
  </a>
</p>

</div>

---

## 新笔记本 / 新电脑 30 秒开箱即用（自动配齐所有环境）

无需手动安装 Rust、Flutter、FFmpeg 或手动配置防火墙，以下两种方式任选其一，装完**输入同账号密码就能直接连台式机**：

### 方式一：点击上方按钮下载安装包（最省心）
1. 点击顶部橙色按钮下载 **`DeskLink-v1.0.0-Windows-x64.zip`**（已内置客户端、被控服务与硬件编码引擎）。
2. 解压后双击运行 **`一键安装与环境配置.bat`**。
3. 安装脚本会自动为你完成全部环境配置：
   - 安装 DeskLink 到 `%LOCALAPPDATA%\DeskLink` 并创建桌面快捷方式
   - 自动检测并补齐 **Visual C++ 运行库**
   - 自动检测并安装 **Tailscale**（跨 Wi-Fi / 5G 零服务器点对点组网）
   - 自动添加 **Windows 防火墙放行规则**（确保校园网/外网 WebRTC 一次连上）
   - 安装完成后自动打开 DeskLink

### 方式二：PowerShell 一行命令全自动下载安装
在笔记本上打开 PowerShell，直接粘贴运行：

```powershell
irm https://raw.githubusercontent.com/chameleonn4/DeskLink/main/scripts/install-online.ps1 | iex
```

---

## 首次使用 3 步直连台式机

1. **登录 Tailscale（跨不同 Wi-Fi / 5G 时）**：在台式机与笔记本的右下角托盘分别登录你的同一个 Tailscale 账号（同一 Wi-Fi 局域网下可跳过此步）。
2. **登录同一个 DeskLink 账号**：在笔记本直接点「登录账号」，输入你在台式机注册时的**同一个账号和密码**（无需重新注册），登录后立即持久化记忆。
3. **点击「进入桌面」**：
   - **同 Wi-Fi 下**：自动通过局域网 UDP 发现台式机，免密一键直连；
   - **不同 Wi-Fi / 手机 5G 下**：点「跨网组网」粘贴一次台式机的 Tailscale IP（如 `100.x.x.x`，无需密码），之后每次打开软件自动亮绿上线，点「进入桌面」即可享受 2K 120Hz 低延迟画面。

---

## 核心特性

- **2K 120Hz GPU 零拷贝超低延迟**：Windows 被控端采用 `DXGI Desktop Duplication` 直通 `NVIDIA NVENC` 硬件编码（2560×1440 @ 120fps，24 Mbps），WebRTC 端到端加密点对点直连。
- **100% 去中心化、零云端流量负担**：支持局域网自动发现 + Tailscale / EasyTier 跨网免密自动探活，所有音视频流直接走你自己的设备 P2P 直连；实验室同学各自登录自己的账号，互不经过他人电脑或服务器。
- **完整外设与多端操控体验**：
  - 支持 Windows 鼠标/滚轮/侧键、全键盘 ScanCode、中文文本直输；
  - iPad 外接妙控键盘与妙控板（含双指平滑滚动、`Cmd → Ctrl` 智能映射）与手指触屏（虚拟触控板 / 直触）同时生效。
- **生产力套件**：
  - **WASAPI + Opus 48kHz 立体声**远端实时声音同步与一键静音；
  - **双向剪贴板自动同步**与独立 **DataChannel 文件浏览器/传输**；
  - **真实显示器 EDID 识别**（自动读取如 `IG27QK`、硬件型号 ID 与实时分辨率/刷新率）与屏幕比例自适应（退出自动恢复）；
  - **自定义隐私屏保**（默认关闭，支持内置预设与本地上传图片，`WDA_EXCLUDEFROMCAPTURE` 让远端透视物理屏保，退出远控无条件自动恢复）；
  - **Windows 原生系统托盘**（默认关闭主窗口最小化至托盘，右键托盘彻底退出）与可选开机自启。
- **双主题高质感 UI**：严格遵循 Apple HIG 与 Liquid Glass 视觉层级，全界面采用五层级物理按压手感拟物按键，内置 **奶油白（焦黑 + 暖橙点缀）**、**藏青亮粉（纯白 + 亮粉点缀）** 与 **跟随系统** 三种主题配色。

---

## 项目结构

| 目录 | 说明 |
| :--- | :--- |
| [`host-windows/`](host-windows/) | Rust 编写的 Windows 被控端核心（DXGI + NVENC + WebRTC + WASAPI + SendInput + 隐私屏保 + 异地组网探活） |
| [`client-flutter/`](client-flutter/) | Flutter 全原生跨平台客户端（单套代码编译 Windows / iPadOS / iOS 原生应用） |
| [`signaling-server/`](signaling-server/) | 可选轻量级自建公网账号信令服与 `coturn` TURN 部署模板 |
| [`protocol/`](protocol/) | 三端共享的信令与 WebRTC DataChannel 协议规范 |
| [`scripts/`](scripts/) | 一键编译、打包与自动装环境脚本 |
| [`docs/`](docs/) | 跨网部署与 [iOS / iPadOS 打包安装指南](docs/DEPLOYMENT_AND_IOS_BUILD.md) |

---

## 开发者本地编译

```powershell
# 1. 编译 Windows 被控端 (Rust)
cd host-windows
cargo build --release

# 2. 编译 Windows 客户端 (Flutter)
powershell -ExecutionPolicy Bypass -File .\scripts\build-client-windows.ps1 -Mode release

# 3. 打包 Windows 一体化安装包
powershell -ExecutionPolicy Bypass -File .\scripts\package-release-windows.ps1 -Version v1.0.0
```

iPad Air / iPhone 原生安装步骤请查阅 [docs/DEPLOYMENT_AND_IOS_BUILD.md](docs/DEPLOYMENT_AND_IOS_BUILD.md)。

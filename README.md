<div align="center">

# DeskLink

**免费开源、零订阅费、2K 120Hz 全原生跨平台个人远程控制系统**

Windows 台式机（被控端） · Windows 笔记本 / iPad Air / iPhone（全原生控制端）

<p>
  <a href="https://github.com/chameleonn4/DeskLink/releases/latest/download/DeskLink-v1.2.17-Windows-x64-Setup.exe">
    <img src="https://img.shields.io/badge/%E2%AC%87%EF%B8%8F_%E4%B8%8B%E8%BD%BD_DeskLink_Windows_%E5%AE%89%E8%A3%85%E5%90%91%E5%AF%BC-v1.2.17-C96442?style=for-the-badge" alt="下载 DeskLink Windows 图形安装向导" />
  </a>
  &nbsp;
  <a href="https://github.com/chameleonn4/DeskLink/releases/latest">
    <img src="https://img.shields.io/badge/%E6%9F%A5%E7%9C%8B%E7%BB%BF%E8%89%B2%E4%BE%BF%E6%90%BA%E7%89%88_%2F_%E5%85%A8%E9%83%A8%E7%89%88%E6%9C%AC-Releases-1C1917?style=for-the-badge" alt="GitHub Releases" />
  </a>
  &nbsp;
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-Apache_2.0-2E9E5B?style=for-the-badge" alt="Apache 2.0 License" />
  </a>
</p>

</div>

---

## 新笔记本 / 新电脑 30 秒开箱即用（图形安装向导 + 一键彻底卸载）

无需手动安装 Rust、Flutter、FFmpeg 或配置防火墙，下载安装包一路「下一步」即可自动配齐全部环境：

### 方式一：下载标准 Windows 图形安装向导（推荐）
1. 点击上方橙色按钮下载 **`DeskLink-v1.2.17-Windows-x64-Setup.exe`**。
2. 双击运行简体中文安装向导：
   - **自由选择安装路径**（默认 `C:\Program Files\DeskLink`，可点「浏览...」装到 `D:\DeskLink` 或任意盘符）
   - **自动检测补齐 Visual C++ 运行库**
   - **自动检测并安装 Tailscale**（跨 Wi-Fi / 5G 零服务器免填 IP 直连）
   - **自动放行 Windows 防火墙**（确保校园网/外网 WebRTC 一次连上）
   - **支持应用内智能增量自动更新**：启动自动检测 GitHub 新版本并在右上角推送，自动比对本地文件 SHA-256 仅下载变更模块（日常升级仅约 2~6 MB，节省 85%~95% 流量），免卸载覆盖升级并自动重启。
   - **自带一键彻底卸载程序**：安装目录内置 `unins000.exe` 与 `Uninstall DeskLink` 入口（同时注册开始菜单与 Windows「应用与功能」卸载项），卸载时自动停止后台服务、清除防火墙规则与开机自启，并可选彻底清空 `%APPDATA%\DeskLink` 缓存不留残留。

### 方式二：PowerShell 一行命令自动拉取安装向导
```powershell
irm https://raw.githubusercontent.com/chameleonn4/DeskLink/main/scripts/install-online.ps1 | iex
```

---

## 首次使用：免填 IP 自动发现台式机

> **重要提示（跨网必看）**：Tailscale **无需单独注册新账号**，安装完成后点击右下角托盘里的 Tailscale → **Log in** → 推荐统一选择 **Sign in with GitHub** 一键授权登录即可（务必保证台式机、笔记本、iPad、iPhone 上的 Tailscale 都用**同一个 GitHub 账号**登录，只需授权一次，之后关机重启永久后台免登）。

1. **Tailscale 用 GitHub 登录（跨不同 Wi-Fi / 5G 时，仅需一次）**：在台式机与笔记本右下角托盘点开 Tailscale，选择 **Sign in with GitHub** 登录你的同一个 GitHub 账号（同一 Wi-Fi 局域网下可跳过此步）。
2. **登录同一个 DeskLink 账号**：在笔记本点「登录账号」，输入你在台式机注册时的**同一个账号和密码**（无需重新注册，登录状态永久记忆）。
3. **直接点击「进入桌面 →」**：
   - DeskLink 会同时通过 **局域网 UDP** 与 **`tailscale status` 自动发现**你名下所有在线电脑，**无需手动查和填 `100.x.x.x` IP**；
   - 打开软件第一眼直达设备大封面操作台，点击「进入桌面 →」即可享受 2K 120Hz 端到端加密点对点直连。

---

## 核心特性

- **2K 120Hz GPU 零拷贝超低延迟**：Windows 被控端采用 `DXGI Desktop Duplication` 直通 `NVIDIA NVENC` 硬件编码（2560×1440 @ 120fps，24 Mbps），WebRTC 端到端加密点对点直连。
- **100% 去中心化、零云端流量负担**：局域网自动发现 + Tailscale 自动免填 IP 跨网探活，所有音视频流 100% 走你自己的设备点对点直连；实验室同学各自登录自己的账号，互不经过他人电脑或服务器。
- **完整外设与多端操控体验**：
  - 支持 Windows 鼠标/滚轮/侧键、全键盘 ScanCode、中文文本直输；
  - iPad 外接妙控键盘与妙控板（含双指平滑滚动、`Cmd → Ctrl` 智能映射）与手指触屏（虚拟触控板 / 直触）同时生效。
- **生产力套件**：
  - **WASAPI + Opus 48kHz 立体声**远端实时声音同步与一键静音；
  - **双向剪贴板自动同步**与独立 **DataChannel 文件浏览器/传输**；
  - **真实显示器 EDID 识别**（自动读取如 `IG27QK`、硬件型号 ID 与实时分辨率/刷新率）与屏幕比例自适应（退出自动恢复）；
  - **自定义隐私屏保**（默认关闭，支持内置预设与本地上传图片，`WDA_EXCLUDEFROMCAPTURE` 让远端透视物理屏保，退出远控无条件自动恢复）；
  - **Windows 原生系统托盘**（默认关闭主窗口最小化至托盘，右键托盘彻底退出）与可选开机自启。
- **双主题高质感 UI**：全界面采用五层级物理按压手感拟物按键，内置 **奶油白（焦黑 + 暖橙点缀）**、**藏青亮粉（纯白 + 亮粉点缀）** 与 **跟随系统** 三种纯文字物理按键配色切换。

---

## 项目结构

| 目录 | 说明 |
| :--- | :--- |
| [`host-windows/`](host-windows/) | Rust 编写的 Windows 被控端核心（DXGI + NVENC + WebRTC + WASAPI + SendInput + 隐私屏保 + 跨网探活） |
| [`client-flutter/`](client-flutter/) | Flutter 全原生跨平台客户端（单套代码编译 Windows / iPadOS / iOS 原生应用） |
| [`installer/`](installer/) | Inno Setup 6 Windows 简体中文图形安装向导与彻底卸载配置 |
| [`signaling-server/`](signaling-server/) | 可选轻量级自建公网账号信令服与 `coturn` TURN 部署模板 |
| [`protocol/`](protocol/) | 三端共享的信令与 WebRTC DataChannel 协议规范 |
| [`scripts/`](scripts/) | 一键编译、打包、自动环境配置与彻底卸载脚本 |
| [`docs/`](docs/) | 跨网部署与 [iOS / iPadOS 打包安装指南](docs/DEPLOYMENT_AND_IOS_BUILD.md) |

---

## 开发者本地编译与打包

```powershell
# 1. 编译 Windows 被控端 (Rust)
cd host-windows
cargo build --release

# 2. 编译 Windows 客户端 (Flutter)
powershell -ExecutionPolicy Bypass -File .\scripts\build-client-windows.ps1 -Mode release

# 3. 编译图形安装向导 Setup.exe 与绿色便携包
powershell -ExecutionPolicy Bypass -File .\scripts\package-release-windows.ps1 -Version v1.2.17
```

iPad Air / iPhone 原生安装步骤请查阅 [docs/DEPLOYMENT_AND_IOS_BUILD.md](docs/DEPLOYMENT_AND_IOS_BUILD.md)。

---

## 开源协议

本项目基于 [Apache License 2.0](LICENSE) 开源发布。

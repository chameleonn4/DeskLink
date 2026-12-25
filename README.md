# DeskLink — 个人全原生跨平台远程控制系统

一套自主可控、零订阅费、面向 **Windows 台式机（被控端）** 与 **Windows 笔记本 / iPad Air / iPhone（全原生控制端）** 的低延迟高清远程控制项目。

## 架构概览

- **`host-windows/`**：Rust 编写的 Windows 被控端核心（DXGI Desktop Duplication 抓屏、NVIDIA NVENC 硬件编码、WASAPI 音频采集、Win32 `SendInput` 键鼠注入、多屏/虚拟显示器与隐私屏管理、内置局域网/组网直连信令 + WebRTC 媒体引擎）。
- **`client-flutter/`**：Flutter 全原生跨平台客户端（单套代码编译 Windows / iPadOS / iOS 原生应用，严格遵循 `.agents/skills/apple-design/` Apple HIG 与 Liquid Glass 视觉规范）。
- **`signaling-server/`**：轻量级公网信令服务与 `coturn` TURN 中继部署方案（用于公网 VPS P2P 打洞与中继兜底；局域网或 Tailscale/EasyTier 环境下亦支持直连 Host 内置信令，零外部依赖）。
- **`protocol/`**：Rust / Dart / Node.js 三端共享的信令与 WebRTC DataChannel 通信协议规范。
- **`.agents/skills/apple-design/`**：项目级 Apple HIG / Liquid Glass 设计规范技能包。

## 开发阶段路线

1. **阶段一（MVP 核心可用版）**：共享协议 + 信令服务 + Rust Windows 抓屏/硬编/WebRTC/键鼠注入 + Apple 风格 Flutter 全原生客户端（触控板/直触双模式、外接键鼠支持、快捷键栏）。
2. **阶段二（生产力补全）**：WASAPI + Opus 远程音频同步、双向剪贴板互通、独立通道文件传输、多显示器实时切换。
3. **阶段三（旗舰特性）**：集成开源虚拟显示器驱动（自适应 iPad/iPhone 无黑边分辨率）+ 真·隐私屏（熄灭物理屏、屏蔽本地输入、异常自动恢复守护）+ Windows 服务模式穿透 UAC/锁屏。
4. **阶段四（体验打磨）**：Wake-on-LAN 远程唤醒、高色度文字清晰度模式、多设备状态卡片与 iOS/iPadOS 打包指南。

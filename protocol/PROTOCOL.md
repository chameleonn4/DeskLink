# DeskLink 通信协议规范 v1.0

本文档定义 `host-windows`（Rust）、`client-flutter`（Dart）与 `signaling-server`（Node.js）三端共同遵守的信令协议、鉴权流程与 WebRTC DataChannel 数据格式。

---

## 1. 连接模式

DeskLink 支持两种完全兼容的信令接入方式，使用完全相同的 WebSocket JSON 协议：

1. **直连模式（Direct Mode）**：客户端直接连接被控端内置信令端点 `ws://<host-lan-or-tailscale-ip>:19820/ws`。适用于局域网或 Tailscale / EasyTier 异地组网，零公网服务器依赖。
2. **公网信令模式（Relay Signaling Mode）**：被控端与客户端均连接至自建 `signaling-server`（如 `wss://signal.example.com/ws`），通过 WebRTC ICE (STUN/TURN) 建立端到端 P2P 连接，极端对称 NAT 环境下自动回退 TURN 中继。

---

## 2. 信令协议（WebSocket JSON）

每条消息均为 UTF-8 JSON 对象，必须包含 `type` 字段。

### 2.1 设备注册（Host -> Signaling）
```json
{
  "type": "register_host",
  "deviceId": "desktop-main",
  "deviceName": "我的 Windows 台式机",
  "authSalt": "hex-16-bytes",
  "authVerifier": "sha256(authSalt + ':' + accessCode)",
  "capabilities": {
    "videoCodecs": ["h264", "hevc"],
    "audioCodecs": ["opus"],
    "maxFps": 120,
    "displays": [
      { "id": 0, "name": "主显示器", "width": 2560, "height": 1440, "primary": true }
    ]
  },
  "localAddresses": ["192.168.1.100", "100.64.0.12"]
}
```

### 2.2 注册回执（Signaling -> Host）
```json
{
  "type": "host_registered",
  "deviceId": "desktop-main",
  "iceServers": [
    { "urls": ["stun:stun.l.google.com:19302"] }
  ]
}
```

### 2.3 客户端发起连接鉴权（Client -> Signaling -> Host）
客户端先查询目标主机挑战信息（避免明文传输访问码）：
```json
{
  "type": "request_challenge",
  "targetDeviceId": "desktop-main",
  "clientName": "iPad Air",
  "clientPlatform": "ipados"
}
```

服务端/主机返回一次性随机数 `nonce` 与主机 `authSalt`：
```json
{
  "type": "challenge",
  "sessionId": "uuid-v4",
  "targetDeviceId": "desktop-main",
  "authSalt": "hex-16-bytes",
  "nonce": "hex-16-bytes",
  "deviceName": "我的 Windows 台式机",
  "capabilities": { "...": "..." },
  "iceServers": [
    { "urls": ["stun:stun.l.google.com:19302"] }
  ]
}
```

客户端计算证明 `proof = hmac_sha256(key = sha256(authSalt + ":" + accessCode), data = nonce)` 后发送会话请求：
```json
{
  "type": "connect_session",
  "sessionId": "uuid-v4",
  "targetDeviceId": "desktop-main",
  "proof": "hex-hmac-sha256",
  "preferences": {
    "preferredCodec": "h264",
    "targetFps": 120,
    "targetBitrateKbps": 24000,
    "qualityPreset": "ultra_2k_120",
    "displayId": 0
  }
}
```

鉴权成功后，服务端/主机向双方下发 `session_ready`：
```json
{
  "type": "session_ready",
  "sessionId": "uuid-v4",
  "role": "client",
  "iceServers": [
    { "urls": ["stun:stun.l.google.com:19302"] }
  ]
}
```

### 2.4 WebRTC SDP 与 ICE 交换（双向转发）
Host 主动创建 `offer`（或 Client 发起 `offer`，本协议规定 **Client 创建 DataChannels 后发送 `offer`，Host 回复 `answer`**，以兼容 `flutter_webrtc` 最佳初始化顺序）：
```json
{
  "type": "webrtc_offer",
  "sessionId": "uuid-v4",
  "sdp": "v=0\r\n..."
}
```
```json
{
  "type": "webrtc_answer",
  "sessionId": "uuid-v4",
  "sdp": "v=0\r\n..."
}
```
```json
{
  "type": "ice_candidate",
  "sessionId": "uuid-v4",
  "candidate": {
    "candidate": "candidate:...",
    "sdpMid": "0",
    "sdpMLineIndex": 0
  }
}
```

### 2.5 心跳与错误
```json
{ "type": "ping", "ts": 1735118000000 }
{ "type": "pong", "ts": 1735118000000 }
{ "type": "error", "code": "AUTH_FAILED", "message": "访问密码错误" }
```

---

## 3. WebRTC 媒体与多路 DataChannel 规范

建立 PeerConnection 后，固定创建三条独立职责的 DataChannel：

| Channel 名称 | 有序性 | 重传策略 | 用途 |
| :--- | :--- | :--- | :--- |
| `input-fast` | `ordered: false` | `maxRetransmits: 0` | 高频鼠标绝对/相对移动事件（零队头阻塞） |
| `control` | `ordered: true` | 可靠传输 | 鼠标按键、滚轮、键盘按键、组合键、画质/切屏/隐私屏指令、剪贴板文本、心跳统计 |
| `file-transfer` | `ordered: true` | 可靠传输 | 文件目录浏览、分片上传/下载（阶段二启用） |

### 3.1 `input-fast` 与 `control` 消息格式（JSON，阶段一清晰可调试，后续可平滑升级二进制）

#### 鼠标绝对移动（直触模式 / 桌面窗口坐标映射）
`x`、`y` 为 `[0.0, 1.0]` 归一化坐标，自动适配任意屏幕分辨率与缩放比例：
```json
{ "t": "mouse_abs", "x": 0.5231, "y": 0.4120 }
```

#### 鼠标相对移动（触控板模式 / 指针锁定模式）
```json
{ "t": "mouse_rel", "dx": 14, "dy": -6 }
```

#### 鼠标按键（`left` | `right` | `middle` | `x1` | `x2`）
```json
{ "t": "mouse_btn", "button": "left", "down": true }
```

#### 鼠标滚轮（`dx` 水平，`dy` 垂直，正值向上/向右）
```json
{ "t": "mouse_wheel", "dx": 0, "dy": -120 }
```

#### 键盘按键（统一使用 USB HID / DOM `code` 标准键码，避免不同语言布局错位）
```json
{
  "t": "key",
  "code": "KeyC",
  "down": true,
  "modifiers": { "ctrl": true, "shift": false, "alt": false, "meta": false }
}
```

#### 快捷组合键指令（移动端一键触发）
```json
{ "t": "shortcut", "keys": ["ControlLeft", "AltLeft", "Delete"] }
```

#### 文本直接输入（用于移动端中文/系统输入法提交）
```json
{ "t": "text_input", "text": "你好世界" }
```

#### 会话与画质控制（Client -> Host）
```json
{
  "t": "stream_config",
  "displayId": 0,
  "targetFps": 60,
  "targetBitrateKbps": 8000,
  "qualityPreset": "sharp_text"
}
```
```json
{ "t": "request_keyframe" }
```

#### 主机实时状态遥测（Host -> Client，每秒 1 次，用于 Clear Glass 性能 HUD）
```json
{
  "t": "host_stats",
  "fps": 120.0,
  "encodeMs": 2.4,
  "bitrateKbps": 23850,
  "encoder": "h264_nvenc_zerocopy",
  "width": 2560,
  "height": 1440,
  "displayId": 0,
  "audioActive": true
}
```

#### 远程音频开关控制（Client -> Host，`control` 通道）
```json
{ "t": "audio_config", "enabled": true }
```

#### 双向剪贴板文字互通（双向，`control` 通道）
```json
{ "t": "clipboard_sync", "text": "复制的文本内容", "seq": 42 }
```

#### 显示比例自适应与自定义设置（Client -> Host，`control` 通道，阶段三）
`mode` 支持 `"auto"`（默认按客户端视口比例自动匹配）、`"native"`（保持台式机原生）、`"16:9"`、`"16:10"`、`"4:3"`、`"21:9"`；退出远控时 Host 自动恢复原始分辨率：
```json
{
  "t": "display_aspect_config",
  "mode": "auto",
  "clientWidth": 2360,
  "clientHeight": 1640,
  "targetFps": 120
}
```

#### 隐私屏保配置与自定义图片上传（Client -> Host，`control` 通道，阶段三）
默认 `enabled: false`；无论是否开启，退出远控或断线时 Host 强制关闭隐私屏保并解除本地键鼠锁定。
`preset` 支持 `"aurora"`（极光磨砂）、`"midnight"`（静谧深空）、`"away"`（离开休眠卡片）、`"black"`（纯黑息屏）、`"custom"`（用户本地上传图片）：
```json
{
  "t": "privacy_config",
  "enabled": true,
  "preset": "aurora",
  "blockLocalInput": true
}
```
上传自定义隐私屏保图片（PNG/JPEG，Base64 编码，自动落盘并立即可用）：
```json
{
  "t": "privacy_wallpaper_upload",
  "name": "my_wallpaper.jpg",
  "data": "<base64-image-bytes>"
}
```
Host 实时回报当前隐私屏与显示比例状态：
```json
{
  "t": "phase3_state",
  "privacyEnabled": false,
  "privacyPreset": "aurora",
  "blockLocalInput": false,
  "hasCustomWallpaper": true,
  "aspectMode": "auto",
  "activeWidth": 2560,
  "activeHeight": 1440,
  "autostartMode": "disabled"
}
```

---

### 3.2 `file-transfer` 独立文件传输通道协议（阶段二）

所有文件操作均在独立的 `file-transfer` 可靠有序 DataChannel 上进行，默认 32KB 分片并带发送节奏控制，避免挤占 2K 120Hz 视频流带宽。

#### 浏览主机目录 / 磁盘根列表（Client -> Host -> Client）
当 `path` 为空字符串 `""` 时，返回 Windows 所有可用磁盘分区（`C:\`、`D:\` 等）：
```json
{ "t": "fs_list_req", "reqId": "1", "path": "D:\\" }
```
```json
{
  "t": "fs_list_res",
  "reqId": "1",
  "path": "D:\\",
  "parentPath": "",
  "entries": [
    { "name": "远程控制电脑项目", "path": "D:\\远程控制电脑项目", "isDir": true, "size": 0, "modifiedMs": 1735118000000 }
  ]
}
```

#### 从台式机下载文件（Client -> Host -> Client）
```json
{ "t": "fs_download_req", "transferId": "dl-1", "path": "D:\\test.pdf" }
```
Host 响应元信息后分片推送：
```json
{ "t": "fs_download_meta", "transferId": "dl-1", "name": "test.pdf", "size": 1048576 }
{ "t": "fs_chunk", "transferId": "dl-1", "offset": 0, "data": "<base64-32kb>" }
{ "t": "fs_transfer_done", "transferId": "dl-1", "ok": true }
```

#### 上传文件到台式机（Client -> Host -> Client）
```json
{ "t": "fs_upload_start", "transferId": "ul-1", "destDir": "D:\\Downloads", "name": "photo.jpg", "size": 524288 }
{ "t": "fs_chunk", "transferId": "ul-1", "offset": 0, "data": "<base64-32kb>" }
{ "t": "fs_upload_end", "transferId": "ul-1" }
```
Host 校验落盘后回复：
```json
{ "t": "fs_transfer_done", "transferId": "ul-1", "ok": true, "savedPath": "D:\\Downloads\\photo.jpg" }
```


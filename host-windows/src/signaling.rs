use crate::capture::StreamSettings;
use crate::config::{collect_local_ipv4s, collect_mesh_ipv4s, HostConfig};
use crate::display::enumerate_displays;
use crate::rtc::RtcSession;
use anyhow::Result;
use futures_util::{SinkExt, StreamExt};
use rand::RngCore;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::Arc;
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{mpsc, Mutex};
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::{accept_async, connect_async};
use tracing::{error, info, warn};
use uuid::Uuid;

/// 启动内置局域网/Tailscale 直连信令服务端（无需公网 VPS 即可直连）
pub async fn run_direct_signaling_server(config: Arc<HostConfig>) -> Result<()> {
    let listener = TcpListener::bind(&config.direct_listen_addr).await?;
    info!(
        "内置直连信令服务已监听 ws://{}/ws",
        config.direct_listen_addr
    );

    loop {
        let (stream, peer_addr) = listener.accept().await?;
        let cfg = Arc::clone(&config);
        tokio::spawn(async move {
            info!("直连客户端接入: {peer_addr}");
            if let Err(e) = handle_direct_client(stream, cfg).await {
                warn!("直连客户端 {peer_addr} 会话结束: {e}");
            }
        });
    }
}

async fn handle_direct_client(stream: TcpStream, config: Arc<HostConfig>) -> Result<()> {
    let ws_stream = accept_async(stream).await?;
    let (mut ws_write, mut ws_read) = ws_stream.split();
    let (out_tx, mut out_rx) = mpsc::unbounded_channel::<Value>();

    let writer_task = tokio::spawn(async move {
        while let Some(val) = out_rx.recv().await {
            if ws_write
                .send(Message::Text(val.to_string().into()))
                .await
                .is_err()
            {
                break;
            }
        }
    });

    // pending_nonces: sessionId -> nonce
    let mut pending_nonces: HashMap<String, String> = HashMap::new();
    let sessions: Arc<Mutex<HashMap<String, Arc<RtcSession>>>> =
        Arc::new(Mutex::new(HashMap::new()));

    while let Some(msg_res) = ws_read.next().await {
        let msg = match msg_res {
            Ok(m) => m,
            Err(_) => break,
        };
        if !msg.is_text() {
            continue;
        }
        let Ok(val) = serde_json::from_str::<Value>(msg.to_text().unwrap_or_default()) else {
            let _ = out_tx.send(json!({"type": "error", "code": "INVALID_JSON", "message": "无效 JSON"}));
            continue;
        };
        let msg_type = val.get("type").and_then(|v| v.as_str()).unwrap_or_default();

        match msg_type {
            "ping" => {
                let _ = out_tx.send(json!({"type": "pong", "ts": val.get("ts").cloned().unwrap_or(json!(0))}));
            }
            "probe_account_peer" => {
                // 供 Tailscale / EasyTier 跨网设备自动探测在线状态（严格校验同账号脱敏标签）
                let client_tag = val
                    .get("accountTag")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default()
                    .trim();
                let host_tag = config.account_tag().unwrap_or_default();
                let allowed = if !host_tag.is_empty() {
                    !client_tag.is_empty() && client_tag == host_tag
                } else {
                    true
                };
                if !allowed {
                    let _ = out_tx.send(json!({
                        "type": "peer_denied",
                        "reason": "ACCOUNT_MISMATCH"
                    }));
                    continue;
                }
                let displays = enumerate_displays();
                let first = displays.first();
                let direct_port: u16 = config
                    .direct_listen_addr
                    .rsplit(':')
                    .next()
                    .and_then(|p| p.parse().ok())
                    .unwrap_or(19820);
                let _ = out_tx.send(json!({
                    "type": "peer_info",
                    "deviceId": config.device_id,
                    "deviceName": config.device_name,
                    "category": "computer",
                    "platform": "windows",
                    "port": direct_port,
                    "width": first.map(|d| d.width).unwrap_or(2560),
                    "height": first.map(|d| d.height).unwrap_or(1440),
                    "maxFps": config.default_fps,
                    "monitorModel": first.map(|d| d.monitor_model.clone()).unwrap_or_default(),
                    "modelId": first.map(|d| d.model_id.clone()).unwrap_or_default(),
                    "meshIps": collect_mesh_ipv4s(),
                }));
            }
            "request_challenge" => {
                let session_id = Uuid::new_v4().to_string();
                let mut nonce_bytes = [0u8; 16];
                rand::thread_rng().fill_bytes(&mut nonce_bytes);
                let nonce = hex::encode(nonce_bytes);
                pending_nonces.insert(session_id.clone(), nonce.clone());

                let displays = enumerate_displays();
                let _ = out_tx.send(json!({
                    "type": "challenge",
                    "sessionId": session_id,
                    "targetDeviceId": config.device_id,
                    "authSalt": config.auth_salt,
                    "nonce": nonce,
                    "deviceName": config.device_name,
                    "capabilities": {
                        "videoCodecs": ["h264"],
                        "audioCodecs": ["opus"],
                        "maxFps": 120,
                        "displays": displays,
                    },
                    "iceServers": config.ice_servers,
                }));
            }
            "connect_session" => {
                let session_id = val
                    .get("sessionId")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default()
                    .to_string();
                let proof = val
                    .get("proof")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default();

                let Some(nonce) = pending_nonces.remove(&session_id) else {
                    let _ = out_tx.send(json!({
                        "type": "error",
                        "code": "INVALID_SESSION",
                        "message": "会话无效或已过期"
                    }));
                    continue;
                };

                if !config.verify_proof(&nonce, proof) {
                    let _ = out_tx.send(json!({
                        "type": "error",
                        "code": "AUTH_FAILED",
                        "message": "访问密码错误"
                    }));
                    continue;
                }

                let settings = parse_preferences(val.get("preferences"), &config);
                match RtcSession::create(
                    session_id.clone(),
                    config.ice_servers.clone(),
                    config.ffmpeg_path.clone(),
                    settings,
                    out_tx.clone(),
                )
                .await
                {
                    Ok(rtc_sess) => {
                        sessions.lock().await.insert(session_id.clone(), rtc_sess);
                        let _ = out_tx.send(json!({
                            "type": "session_ready",
                            "sessionId": session_id,
                            "role": "client",
                            "iceServers": config.ice_servers,
                        }));
                    }
                    Err(e) => {
                        error!("创建 WebRTC 会话失败: {e}");
                        let _ = out_tx.send(json!({
                            "type": "error",
                            "code": "RTC_INIT_FAILED",
                            "message": format!("创建 WebRTC 会话失败: {e}")
                        }));
                    }
                }
            }
            "webrtc_offer" => {
                let sid = val
                    .get("sessionId")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default();
                let sdp = val
                    .get("sdp")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default()
                    .to_string();
                if let Some(sess) = sessions.lock().await.get(sid).cloned() {
                    match sess.handle_offer(sdp).await {
                        Ok(answer_sdp) => {
                            let _ = out_tx.send(json!({
                                "type": "webrtc_answer",
                                "sessionId": sid,
                                "sdp": answer_sdp,
                            }));
                        }
                        Err(e) => {
                            error!("处理 WebRTC Offer 失败: {e}");
                        }
                    }
                }
            }
            "ice_candidate" => {
                let sid = val
                    .get("sessionId")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default();
                if let (Some(sess), Some(cand)) = (
                    sessions.lock().await.get(sid).cloned(),
                    val.get("candidate"),
                ) {
                    if let Err(e) = sess.add_ice_candidate(cand).await {
                        warn!("添加 ICE 候选失败: {e}");
                    }
                }
            }
            _ => {}
        }
    }

    // 仅清理尚未成功建连的半开 RTC 会话；已处于 Connected 状态的 WebRTC 会话由 ICE/DTLS 独立保活，
    // 防止信令 TCP 空闲超时或瞬断误杀正在进行的远控画面！
    for (_, sess) in sessions.lock().await.drain() {
        let state = sess.peer_connection.connection_state();
        if state
            != webrtc::peer_connection::peer_connection_state::RTCPeerConnectionState::Connected
        {
            sess.shutdown().await;
        }
    }
    writer_task.abort();
    Ok(())
}

/// 连接公网自建 signaling-server（支持跨外网 P2P 打洞与 TURN 中继）
pub async fn run_relay_signaling_client(config: Arc<HostConfig>, relay_url: String) {
    loop {
        info!("尝试连接公网信令服务器: {relay_url}");
        match connect_and_serve_relay(Arc::clone(&config), &relay_url).await {
            Ok(_) => warn!("与公网信令服务器断开连接，3 秒后重连..."),
            Err(e) => warn!("公网信令服务器连接异常 ({e})，3 秒后重连..."),
        }
        tokio::time::sleep(std::time::Duration::from_secs(3)).await;
    }
}

async fn connect_and_serve_relay(config: Arc<HostConfig>, relay_url: &str) -> Result<()> {
    let (ws_stream, _) = connect_async(relay_url).await?;
    let (mut ws_write, mut ws_read) = ws_stream.split();
    let (out_tx, mut out_rx) = mpsc::unbounded_channel::<Value>();

    let writer_task = tokio::spawn(async move {
        while let Some(val) = out_rx.recv().await {
            if ws_write
                .send(Message::Text(val.to_string().into()))
                .await
                .is_err()
            {
                break;
            }
        }
    });

    // 发送主机注册包（若已登录账号，自动附带 accountToken 归入同账号设备列表）
    let displays = enumerate_displays();
    let local_ips = collect_local_ipv4s();
    let direct_port: u16 = config
        .direct_listen_addr
        .rsplit(':')
        .next()
        .and_then(|p| p.parse().ok())
        .unwrap_or(19820);
    let _ = out_tx.send(json!({
        "type": "register_host",
        "deviceId": config.device_id,
        "deviceName": config.device_name,
        "platform": "windows",
        "authSalt": config.auth_salt,
        "authVerifier": config.auth_verifier_hex(),
        "accountToken": config.account_token,
        "directPort": direct_port,
        "capabilities": {
            "videoCodecs": ["h264"],
            "audioCodecs": ["opus"],
            "maxFps": 120,
            "displays": displays,
        },
        "localAddresses": local_ips,
    }));

    let sessions: Arc<Mutex<HashMap<String, Arc<RtcSession>>>> =
        Arc::new(Mutex::new(HashMap::new()));

    while let Some(msg_res) = ws_read.next().await {
        let msg = match msg_res {
            Ok(m) => m,
            Err(_) => break,
        };
        if !msg.is_text() {
            continue;
        }
        let Ok(val) = serde_json::from_str::<Value>(msg.to_text().unwrap_or_default()) else {
            continue;
        };
        let msg_type = val.get("type").and_then(|v| v.as_str()).unwrap_or_default();

        match msg_type {
            "host_registered" => {
                info!("已成功注册到公网信令服务器，设备 ID: {}", config.device_id);
            }
            "session_ready" => {
                let sid = val
                    .get("sessionId")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default()
                    .to_string();
                let client_name = val
                    .get("clientName")
                    .and_then(|v| v.as_str())
                    .unwrap_or("未知设备");
                info!("收到公网远控连接请求: session={sid} client={client_name}");

                let ice_servers = val
                    .get("iceServers")
                    .and_then(|v| serde_json::from_value(v.clone()).ok())
                    .unwrap_or_else(|| config.ice_servers.clone());

                let settings = parse_preferences(val.get("preferences"), &config);
                if let Ok(sess) = RtcSession::create(
                    sid.clone(),
                    ice_servers,
                    config.ffmpeg_path.clone(),
                    settings,
                    out_tx.clone(),
                )
                .await
                {
                    sessions.lock().await.insert(sid, sess);
                }
            }
            "webrtc_offer" => {
                let sid = val
                    .get("sessionId")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default();
                let sdp = val
                    .get("sdp")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default()
                    .to_string();
                if let Some(sess) = sessions.lock().await.get(sid).cloned() {
                    if let Ok(answer_sdp) = sess.handle_offer(sdp).await {
                        let _ = out_tx.send(json!({
                            "type": "webrtc_answer",
                            "sessionId": sid,
                            "sdp": answer_sdp,
                        }));
                    }
                }
            }
            "ice_candidate" => {
                let sid = val
                    .get("sessionId")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default();
                if let (Some(sess), Some(cand)) = (
                    sessions.lock().await.get(sid).cloned(),
                    val.get("candidate"),
                ) {
                    let _ = sess.add_ice_candidate(cand).await;
                }
            }
            "peer_disconnected" => {
                let sid = val
                    .get("sessionId")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default();
                if let Some(sess) = sessions.lock().await.remove(sid) {
                    sess.shutdown().await;
                }
            }
            _ => {}
        }
    }

    for (_, sess) in sessions.lock().await.drain() {
        sess.shutdown().await;
    }
    writer_task.abort();
    Ok(())
}

fn parse_preferences(prefs: Option<&Value>, config: &HostConfig) -> StreamSettings {
    let mut s = StreamSettings {
        display_id: 0,
        fps: config.default_fps,
        bitrate_kbps: config.default_bitrate_kbps,
        quality_preset: "ultra_2k_120".to_string(),
        draw_mouse: true,
        limit_bursts: false,
    };
    if let Some(p) = prefs {
        if let Some(d) = p.get("displayId").and_then(|v| v.as_u64()) {
            s.display_id = d as usize;
        }
        if let Some(fps) = p.get("targetFps").and_then(|v| v.as_u64()) {
            s.fps = (fps as u32).clamp(30, 240);
        }
        if let Some(br) = p.get("targetBitrateKbps").and_then(|v| v.as_u64()) {
            s.bitrate_kbps = (br as u32).clamp(2000, 60000);
        }
        if let Some(preset) = p.get("qualityPreset").and_then(|v| v.as_str()) {
            s.quality_preset = preset.to_string();
        }
        if let Some(dm) = p.get("drawMouse").and_then(|v| v.as_bool()) {
            s.draw_mouse = dm;
        }
    }
    s
}

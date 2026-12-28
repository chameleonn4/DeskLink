use crate::audio::spawn_audio_pipeline;
use crate::autostart::{configure_autostart, query_autostart_mode, AutoStartMode};
use crate::capture::{spawn_capture_pipeline, EncodedFrame, StreamSettings};
use crate::clipboard::{read_clipboard_text, text_hash, write_clipboard_text};
use crate::config::IceServerConfig;
use crate::display::{enumerate_displays, DisplayInfo};
use crate::display_control::{AspectMode, DisplayAspectManager};
use crate::file_transfer::FileTransferManager;
use crate::input::{
    detect_cursor_shape, handle_input_event, release_key_code, release_modifier_keys, InputEvent,
};
use crate::privacy::{PrivacyPreset, PrivacyShieldManager};
use crate::rate_control::{FeedbackWindow, RateController};
use crate::retransmit::{LinkRtt, RetransmitLimiter};
use anyhow::Result;
use base64::Engine;
use bytes::Bytes;
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::{mpsc, watch, Mutex};
use tokio::task::JoinHandle;
use tracing::{error, info, warn};
use webrtc::api::interceptor_registry::register_default_interceptors;
use webrtc::api::media_engine::{MediaEngine, MIME_TYPE_H264, MIME_TYPE_OPUS};
use webrtc::api::setting_engine::SettingEngine;
use webrtc::api::APIBuilder;
use webrtc::data_channel::data_channel_message::DataChannelMessage;
use webrtc::data_channel::RTCDataChannel;
use webrtc::ice_transport::ice_candidate::RTCIceCandidateInit;
use webrtc::ice_transport::ice_server::RTCIceServer;
use webrtc::interceptor::registry::Registry;
use webrtc::media::Sample;
use webrtc::peer_connection::configuration::RTCConfiguration;
use webrtc::peer_connection::peer_connection_state::RTCPeerConnectionState;
use webrtc::peer_connection::sdp::session_description::RTCSessionDescription;
use webrtc::peer_connection::RTCPeerConnection;
use webrtc::rtcp::payload_feedbacks::full_intra_request::FullIntraRequest;
use webrtc::rtcp::payload_feedbacks::picture_loss_indication::PictureLossIndication;
use webrtc::rtcp::receiver_report::ReceiverReport;
use webrtc::rtcp::transport_feedbacks::transport_layer_nack::TransportLayerNack;
use webrtc::rtp_transceiver::rtp_codec::RTCRtpCodecCapability;
use webrtc::rtp_transceiver::rtp_sender::RTCRtpSender;
use webrtc::track::track_local::track_local_static_sample::TrackLocalStaticSample;
use webrtc::track::track_local::TrackLocal;

/// 一条正在运行的采集编码管线及其 RTP 转发任务
struct CapturePipeline {
    stop_tx: watch::Sender<bool>,
    forward_task: JoinHandle<()>,
}

/// 控制端对视频流的 RTCP 反馈
enum VideoFeedback {
    KeyframeRequest,
    Nack(Vec<u16>),
    /// 累计丢包计数，以及往返时延（尚未收到过发送报告时为空）
    Report(LossReport, Option<Duration>),
}

/// 接收报告中的累计计数。不使用 fraction_lost：随 NACK/PLI 附带的报告只覆盖几个包，比例会严重失真
#[derive(Clone, Copy)]
struct LossReport {
    total_lost: i32,
    highest_seq: u32,
}

impl LossReport {
    fn new(raw_total_lost: u32, highest_seq: u32) -> Self {
        // RFC 3550：累计丢包数是 24 位有符号数（重传补回后可能减少）
        Self {
            total_lost: ((raw_total_lost << 8) as i32) >> 8,
            highest_seq,
        }
    }

    /// 自 start 以来应收到的包数与重传后仍丢失的比例
    fn since(&self, start: &LossReport) -> (u32, f64) {
        let expected = self.highest_seq.wrapping_sub(start.highest_seq);
        if expected == 0 {
            return (0, 0.0);
        }
        let lost = (self.total_lost - start.total_lost).max(0);
        (expected, (lost as f64 / expected as f64).min(1.0))
    }
}

/// NTP 时间戳的中间 32 位（单位 1/65536 秒），与 RTCP 报告中的 LSR 字段同格式
fn ntp_middle(now: SystemTime) -> u32 {
    const UNIX_TO_NTP_SECS: u64 = 2_208_988_800;
    let d = now.duration_since(UNIX_EPOCH).unwrap_or_default();
    let secs = d.as_secs() + UNIX_TO_NTP_SECS;
    ((secs << 16) | ((d.subsec_nanos() as u64) << 16) / 1_000_000_000) as u32
}

/// RFC 3550 6.4.1：往返时延 = 当前时间 - LSR - DLSR。无发送报告或系统时间跳变时返回空
fn report_rtt(now: u32, last_sender_report: u32, delay: u32) -> Option<Duration> {
    if last_sender_report == 0 {
        return None;
    }
    let ticks = now.wrapping_sub(last_sender_report).wrapping_sub(delay) as i32;
    // 时延极小时，两端时钟的取整误差可能得到略小于零的值
    let rtt = Duration::from_secs_f64(ticks.max(0) as f64 / 65536.0);
    (ticks > -655 && rtt < Duration::from_secs(10)).then_some(rtt)
}

/// 一个统计周期至少需要的包数，样本太少时继续累积
const MIN_WINDOW_PACKETS: u32 = 50;

/// 将挂钟时间换算为每帧的 RTP 时间戳增量。跨管线共用，切换编码器时时间轴保持连续
struct RtpClock {
    origin: Instant,
    sent_ticks: u64,
}

impl RtpClock {
    const RATE: f64 = 90_000.0;

    fn new(origin: Instant) -> Self {
        Self {
            origin,
            sent_ticks: 0,
        }
    }

    /// 推进到 now 所需的时长；按累计值计算，舍入误差不会逐帧累积成漂移
    fn advance(&mut self, now: Instant) -> Duration {
        let target =
            (now.saturating_duration_since(self.origin).as_secs_f64() * Self::RATE) as u64;
        let ticks = target.saturating_sub(self.sent_ticks).max(1);
        self.sent_ticks += ticks;
        // 加半个刻度，抵消 packetizer 换算时的向下取整
        Duration::from_secs_f64((ticks as f64 + 0.5) / Self::RATE)
    }
}

/// 无缝切换时等待新管线首个关键帧的上限，超时则保留旧管线
const SEAMLESS_SWITCH_TIMEOUT: Duration = Duration::from_secs(2);

pub struct RtcSession {
    pub session_id: String,
    pub peer_connection: Arc<RTCPeerConnection>,
    stop_tx: watch::Sender<bool>,
    stream_settings: Arc<Mutex<StreamSettings>>,
    ffmpeg_path: String,
    video_track: Arc<TrackLocalStaticSample>,
    audio_track: Arc<TrackLocalStaticSample>,
    audio_enabled: Arc<AtomicBool>,
    audio_started: AtomicBool,
    capture: Mutex<Option<CapturePipeline>>,
    /// 当前实际产出画面的编码器；无缝切换时沿用，避免误回退软编
    active_encoder: Arc<std::sync::Mutex<Option<&'static str>>>,
    /// 新管线已启动但尚未接管画面
    switching: Arc<AtomicBool>,
    /// 该机器不支持两条管线短暂并存（如显卡编码会话数受限）
    seamless_unsupported: Arc<AtomicBool>,
    rate: Mutex<RateController>,
    /// 累计发送的画面字节数，供码率调节判断拥堵是否由画面数据造成
    video_bytes_sent: Arc<AtomicU64>,
    rtp_clock: Arc<std::sync::Mutex<RtpClock>>,
    active_display: Arc<Mutex<DisplayInfo>>,
    control_dc: Arc<Mutex<Option<Arc<RTCDataChannel>>>>,
    last_clipboard_hash: Arc<Mutex<String>>,
    clipboard_started: AtomicBool,
    cursor_watcher_started: AtomicBool,
    file_manager: Arc<FileTransferManager>,
    aspect_manager: Arc<Mutex<DisplayAspectManager>>,
    privacy: Arc<PrivacyShieldManager>,
    remote_desc_set: AtomicBool,
    pending_ice_candidates: Mutex<Vec<RTCIceCandidateInit>>,
    pressed_keys: Mutex<HashSet<String>>,
    disconnect_grace_seq: AtomicU64,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "t", rename_all = "snake_case")]
enum ControlCommand {
    StreamConfig {
        #[serde(rename = "displayId")]
        display_id: Option<usize>,
        #[serde(rename = "targetFps")]
        target_fps: Option<u32>,
        #[serde(rename = "targetBitrateKbps")]
        target_bitrate_kbps: Option<u32>,
        #[serde(rename = "qualityPreset")]
        quality_preset: Option<String>,
        #[serde(rename = "drawMouse")]
        draw_mouse: Option<bool>,
    },
    AudioConfig {
        enabled: bool,
    },
    ClipboardSync {
        text: String,
    },
    DisplayAspectConfig {
        mode: String,
        #[serde(rename = "clientWidth", default)]
        client_width: u32,
        #[serde(rename = "clientHeight", default)]
        client_height: u32,
        #[serde(rename = "targetFps", default = "default_120")]
        target_fps: u32,
    },
    PrivacyConfig {
        enabled: bool,
        preset: String,
        #[serde(rename = "blockLocalInput", default)]
        block_local_input: bool,
    },
    PrivacyWallpaperUpload {
        #[allow(dead_code)]
        name: String,
        data: String,
    },
    AutostartConfig {
        mode: String,
    },
    RequestPhase3State,
    RequestKeyframe,
}

fn default_120() -> u32 {
    120
}

impl RtcSession {
    pub async fn create(
        session_id: String,
        ice_servers: Vec<IceServerConfig>,
        ffmpeg_path: String,
        initial_settings: StreamSettings,
        signal_out_tx: mpsc::UnboundedSender<Value>,
    ) -> Result<Arc<Self>> {
        let mut media_engine = MediaEngine::default();
        media_engine.register_default_codecs()?;

        let mut registry = Registry::new();
        let link_rtt = Arc::new(LinkRtt::default());
        registry.add(Box::new(RetransmitLimiter::new(Arc::clone(&link_rtt))));
        registry = register_default_interceptors(registry, &mut media_engine)?;

        // 净化 ICE 网卡与 IP：启用本机 127.0.0.1 回环候选，放行 Tailscale/EasyTier 异地组网网卡，
        // 同时彻底屏蔽代理 TUN (198.18.x.x) 与 WSL/Hyper-V 黑洞虚拟网卡
        let mut setting_engine = SettingEngine::default();
        setting_engine.set_include_loopback_candidate(true);
        setting_engine.set_interface_filter(Box::new(|iface_name: &str| {
            let lower = iface_name.to_lowercase();
            // 显式放行 Tailscale / EasyTier / ZeroTier / WireGuard 异地组网虚拟网卡
            if lower.contains("tailscale")
                || lower.contains("easytier")
                || lower.contains("zerotier")
                || lower.contains("wireguard")
                || lower.starts_with("et_")
            {
                return true;
            }
            !(lower.contains("tun")
                || lower.contains("clash")
                || lower.contains("mihomo")
                || lower.contains("wsl")
                || lower.contains("vethernet")
                || lower.contains("hyper-v")
                || lower.contains("vmware")
                || lower.contains("virtualbox")
                || lower.contains("docker"))
        }));
        setting_engine.set_ip_filter(Box::new(|ip: std::net::IpAddr| match ip {
            std::net::IpAddr::V4(v4) => {
                let o = v4.octets();
                // 屏蔽代理 Fake-IP (198.18.0.0/15) 与链路本地 (169.254.0.0/16)
                !(o[0] == 198 && (o[1] == 18 || o[1] == 19)) && !(o[0] == 169 && o[1] == 254)
            }
            std::net::IpAddr::V6(_) => false, // 仅使用 IPv4 避免双栈黑洞延迟
        }));
        setting_engine.set_ice_timeouts(
            Some(Duration::from_secs(15)),
            Some(Duration::from_secs(35)),
            Some(Duration::from_secs(2)),
        );

        let api = APIBuilder::new()
            .with_media_engine(media_engine)
            .with_interceptor_registry(registry)
            .with_setting_engine(setting_engine)
            .build();

        let rtc_ice_servers = ice_servers
            .into_iter()
            .map(|s| RTCIceServer {
                urls: s.urls,
                username: s.username.unwrap_or_default(),
                credential: s.credential.unwrap_or_default(),
                ..Default::default()
            })
            .collect();

        let config = RTCConfiguration {
            ice_servers: rtc_ice_servers,
            ..Default::default()
        };

        let pc = Arc::new(api.new_peer_connection(config).await?);

        // 1. 视频轨 (H.264 2K 120Hz NVENC)
        let video_track = Arc::new(TrackLocalStaticSample::new(
            RTCRtpCodecCapability {
                mime_type: MIME_TYPE_H264.to_owned(),
                clock_rate: 90000,
                sdp_fmtp_line:
                    "level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f"
                        .to_owned(),
                ..Default::default()
            },
            "desklink-video".to_owned(),
            "desklink-screen".to_owned(),
        ));

        let video_sender = pc
            .add_track(Arc::clone(&video_track) as Arc<dyn TrackLocal + Send + Sync>)
            .await?;

        // 2. 音频轨 (WASAPI Loopback -> Opus 48kHz 立体声)
        // 使用独立 Stream ID 与视频轨解耦，避免 libwebrtc 强制 A/V 唇音同步拖慢视频 80~150ms
        let audio_track = Arc::new(TrackLocalStaticSample::new(
            RTCRtpCodecCapability {
                mime_type: MIME_TYPE_OPUS.to_owned(),
                clock_rate: 48000,
                channels: 2,
                sdp_fmtp_line: "minptime=10;useinbandfec=1".to_owned(),
                ..Default::default()
            },
            "desklink-audio".to_owned(),
            "desklink-audio-stream".to_owned(),
        ));

        let audio_sender = pc
            .add_track(Arc::clone(&audio_track) as Arc<dyn TrackLocal + Send + Sync>)
            .await?;
        tokio::spawn(async move {
            let mut rtcp_buf = vec![0u8; 1500];
            while let Ok((_, _)) = audio_sender.read(&mut rtcp_buf).await {}
        });

        let (stop_tx, _stop_rx) = watch::channel(false);
        let displays = enumerate_displays();
        let selected_display = displays
            .get(initial_settings.display_id)
            .cloned()
            .unwrap_or_else(|| displays[0].clone());

        let initial_clip_hash = read_clipboard_text()
            .map(|t| text_hash(&t))
            .unwrap_or_default();

        let wallpaper_path = std::env::current_exe()
            .ok()
            .and_then(|p| p.parent().map(|d| d.join("privacy_wallpaper.png")))
            .unwrap_or_else(|| PathBuf::from("privacy_wallpaper.png"));

        let session = Arc::new(Self {
            session_id: session_id.clone(),
            peer_connection: Arc::clone(&pc),
            stop_tx,
            stream_settings: Arc::new(Mutex::new(initial_settings)),
            ffmpeg_path,
            video_track,
            audio_track,
            audio_enabled: Arc::new(AtomicBool::new(true)),
            audio_started: AtomicBool::new(false),
            capture: Mutex::new(None),
            active_encoder: Arc::new(std::sync::Mutex::new(None)),
            switching: Arc::new(AtomicBool::new(false)),
            seamless_unsupported: Arc::new(AtomicBool::new(false)),
            rate: Mutex::new(RateController::new()),
            video_bytes_sent: Arc::new(AtomicU64::new(0)),
            rtp_clock: Arc::new(std::sync::Mutex::new(RtpClock::new(Instant::now()))),
            active_display: Arc::new(Mutex::new(selected_display)),
            control_dc: Arc::new(Mutex::new(None)),
            last_clipboard_hash: Arc::new(Mutex::new(initial_clip_hash)),
            clipboard_started: AtomicBool::new(false),
            cursor_watcher_started: AtomicBool::new(false),
            file_manager: Arc::new(FileTransferManager::new()),
            aspect_manager: Arc::new(Mutex::new(DisplayAspectManager::new())),
            privacy: Arc::new(PrivacyShieldManager::new(wallpaper_path)),
            remote_desc_set: AtomicBool::new(false),
            pending_ice_candidates: Mutex::new(Vec::new()),
            pressed_keys: Mutex::new(HashSet::new()),
            disconnect_grace_seq: AtomicU64::new(0),
        });

        session.spawn_video_feedback_loop(video_sender, link_rtt);

        let sid_for_ice = session_id.clone();
        let sig_for_ice = signal_out_tx.clone();
        pc.on_ice_candidate(Box::new(move |cand| {
            let sid = sid_for_ice.clone();
            let tx = sig_for_ice.clone();
            Box::pin(async move {
                if let Some(c) = cand {
                    if let Ok(init) = c.to_json() {
                        let _ = tx.send(json!({
                            "type": "ice_candidate",
                            "sessionId": sid,
                            "candidate": {
                                "candidate": init.candidate,
                                "sdpMid": init.sdp_mid,
                                "sdpMLineIndex": init.sdp_mline_index,
                            }
                        }));
                    }
                }
            })
        }));

        let sess_for_state = Arc::clone(&session);
        pc.on_peer_connection_state_change(Box::new(move |state| {
            let sess = Arc::clone(&sess_for_state);
            Box::pin(async move {
                info!("[RTC {}] 连接状态变化: {state}", sess.session_id);
                match state {
                    RTCPeerConnectionState::Connected => {
                        // 取消正在进行的断连宽限倒计时，实现瞬断无缝自愈
                        sess.disconnect_grace_seq.fetch_add(1, Ordering::SeqCst);
                        sess.start_or_restart_capture().await;
                        sess.ensure_audio_started();
                        sess.ensure_clipboard_watcher_started();
                        sess.ensure_cursor_shape_watcher_started();
                        sess.push_phase3_state().await;
                    }
                    RTCPeerConnectionState::Disconnected => {
                        // WebRTC Disconnected 属于瞬时状态（常见于 Wi-Fi 波动或 Tailscale 路径切换），
                        // 给予 12 秒宽限期等待 ICE 自愈，而不是立刻杀掉会话！
                        let seq = sess.disconnect_grace_seq.fetch_add(1, Ordering::SeqCst) + 1;
                        let sess_grace = Arc::clone(&sess);
                        tokio::spawn(async move {
                            tokio::time::sleep(Duration::from_secs(12)).await;
                            if sess_grace.disconnect_grace_seq.load(Ordering::SeqCst) == seq
                                && sess_grace.peer_connection.connection_state()
                                    != RTCPeerConnectionState::Connected
                            {
                                warn!(
                                    "[RTC {}] Disconnected 超过 12 秒未恢复，清理会话",
                                    sess_grace.session_id
                                );
                                sess_grace.shutdown().await;
                            }
                        });
                    }
                    RTCPeerConnectionState::Failed | RTCPeerConnectionState::Closed => {
                        sess.disconnect_grace_seq.fetch_add(1, Ordering::SeqCst);
                        sess.shutdown().await;
                    }
                    _ => {}
                }
            })
        }));

        let sess_for_dc = Arc::clone(&session);
        pc.on_data_channel(Box::new(move |dc: Arc<RTCDataChannel>| {
            let sess = Arc::clone(&sess_for_dc);
            Box::pin(async move {
                let label = dc.label().to_string();
                info!("[RTC {}] 收到 DataChannel: {label}", sess.session_id);

                if label == "control" {
                    *sess.control_dc.lock().await = Some(Arc::clone(&dc));
                    let sess_init = Arc::clone(&sess);
                    dc.on_open(Box::new(move || {
                        let s = Arc::clone(&sess_init);
                        Box::pin(async move {
                            s.push_phase3_state().await;
                        })
                    }));
                }

                let sess_msg = Arc::clone(&sess);
                let label_msg = label.clone();
                let dc_for_msg = Arc::clone(&dc);
                dc.on_message(Box::new(move |msg: DataChannelMessage| {
                    let sess_inner = Arc::clone(&sess_msg);
                    let lbl = label_msg.clone();
                    let dc_inner = Arc::clone(&dc_for_msg);
                    Box::pin(async move {
                        if let Ok(text) = std::str::from_utf8(&msg.data) {
                            if lbl == "file-transfer" {
                                sess_inner.file_manager.handle_message(dc_inner, text).await;
                            } else {
                                sess_inner.handle_dc_message(&lbl, text).await;
                            }
                        }
                    })
                }));
            })
        }));

        Ok(session)
    }

    pub async fn handle_offer(&self, sdp: String) -> Result<String> {
        let offer = RTCSessionDescription::offer(sdp)?;
        self.peer_connection.set_remote_description(offer).await?;
        self.remote_desc_set.store(true, Ordering::SeqCst);

        // 刷入在 set_remote_description 完成前早到的所有 ICE 候选，彻底消除首连竞态
        let queued: Vec<RTCIceCandidateInit> = {
            let mut guard = self.pending_ice_candidates.lock().await;
            std::mem::take(&mut *guard)
        };
        for cand in queued {
            if let Err(e) = self.peer_connection.add_ice_candidate(cand).await {
                warn!("刷入缓存 ICE 候选失败: {e}");
            }
        }

        let answer = self.peer_connection.create_answer(None).await?;
        let mut gather_complete = self.peer_connection.gathering_complete_promise().await;
        self.peer_connection
            .set_local_description(answer.clone())
            .await?;

        // 等待最多 800ms 让本机干净的局域网/回环 ICE 候选直接内嵌进 Answer SDP，彻底消除首连竞态
        let _ = tokio::time::timeout(Duration::from_millis(800), gather_complete.recv()).await;

        let final_sdp = self
            .peer_connection
            .local_description()
            .await
            .map(|d| d.sdp)
            .unwrap_or(answer.sdp);
        let cand_count = final_sdp
            .lines()
            .filter(|l| l.starts_with("a=candidate:"))
            .count();
        info!(
            "[RTC {}] Answer SDP 生成完毕，已内嵌 {cand_count} 条干净 ICE 候选",
            self.session_id
        );
        Ok(final_sdp)
    }

    pub async fn add_ice_candidate(&self, cand_val: &Value) -> Result<()> {
        let candidate = cand_val
            .get("candidate")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .to_string();
        if candidate.is_empty()
            || candidate.contains(" 198.18.")
            || candidate.contains(" 198.19.")
            || candidate.contains(" 169.254.")
        {
            return Ok(());
        }
        let sdp_mid = cand_val
            .get("sdpMid")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string());
        let sdp_mline_index = cand_val
            .get("sdpMLineIndex")
            .and_then(|v| v.as_u64())
            .map(|n| n as u16);

        let init = RTCIceCandidateInit {
            candidate,
            sdp_mid,
            sdp_mline_index,
            username_fragment: None,
        };

        if !self.remote_desc_set.load(Ordering::SeqCst) {
            self.pending_ice_candidates.lock().await.push(init);
            return Ok(());
        }

        self.peer_connection.add_ice_candidate(init).await?;
        Ok(())
    }

    async fn push_phase3_state(&self) {
        let Some(dc) = self.control_dc.lock().await.clone() else {
            return;
        };
        let p = self.privacy.snapshot();
        let d = self.active_display.lock().await.clone();
        let aspect = self.aspect_manager.lock().await.current_mode().as_str();
        let autostart = query_autostart_mode().as_str();

        let payload = json!({
            "t": "phase3_state",
            "privacyEnabled": p.enabled,
            "privacyPreset": p.preset.as_str(),
            "blockLocalInput": p.block_local_input,
            "hasCustomWallpaper": self.privacy.has_custom_wallpaper(),
            "aspectMode": aspect,
            "activeWidth": d.width,
            "activeHeight": d.height,
            "autostartMode": autostart,
        });
        let _ = dc.send_text(payload.to_string()).await;
    }

    async fn release_tracked_keys(&self) {
        let held: Vec<String> = {
            let mut guard = self.pressed_keys.lock().await;
            guard.drain().collect()
        };
        for code in held {
            release_key_code(&code);
        }
        release_modifier_keys();
    }

    async fn handle_dc_message(&self, label: &str, text: &str) {
        if let Ok(input_ev) = serde_json::from_str::<InputEvent>(text) {
            match &input_ev {
                InputEvent::Key { code, down } => {
                    let mut guard = self.pressed_keys.lock().await;
                    if *down {
                        guard.insert(code.clone());
                    } else {
                        guard.remove(code);
                    }
                }
                InputEvent::ReleaseAllKeys => {
                    self.release_tracked_keys().await;
                    return;
                }
                _ => {}
            }
            let display = self.active_display.lock().await.clone();
            handle_input_event(input_ev, &display);
            return;
        }

        if label == "control" {
            if let Ok(cmd) = serde_json::from_str::<ControlCommand>(text) {
                match cmd {
                    ControlCommand::StreamConfig {
                        display_id,
                        target_fps,
                        target_bitrate_kbps,
                        quality_preset,
                        draw_mouse,
                    } => {
                        {
                            let mut s = self.stream_settings.lock().await;
                            if let Some(id) = display_id {
                                s.display_id = id;
                                let displays = enumerate_displays();
                                if let Some(d) = displays.get(id) {
                                    *self.active_display.lock().await = d.clone();
                                }
                            }
                            if let Some(fps) = target_fps {
                                s.fps = fps.clamp(30, 240);
                            }
                            if let Some(br) = target_bitrate_kbps {
                                s.bitrate_kbps = br.clamp(2000, 60000);
                            }
                            if let Some(p) = quality_preset {
                                s.quality_preset = p;
                            }
                            if let Some(dm) = draw_mouse {
                                s.draw_mouse = dm;
                            }
                        }
                        // 用户主动切换画质：从所选档位重新评估网络
                        self.rate.lock().await.reset();
                        self.start_or_restart_capture().await;
                    }
                    ControlCommand::AudioConfig { enabled } => {
                        info!("[RTC {}] 远程音频开关 -> {enabled}", self.session_id);
                        self.audio_enabled.store(enabled, Ordering::Relaxed);
                    }
                    ControlCommand::ClipboardSync { text } => {
                        let hash = text_hash(&text);
                        *self.last_clipboard_hash.lock().await = hash;
                        if write_clipboard_text(&text) {
                            info!(
                                "[RTC {}] 已写入远端剪贴板 ({} 字符)",
                                self.session_id,
                                text.chars().count()
                            );
                        }
                    }
                    ControlCommand::DisplayAspectConfig {
                        mode,
                        client_width,
                        client_height,
                        target_fps,
                    } => {
                        let aspect_mode = AspectMode::from_str_lossy(&mode);
                        let changed = self.aspect_manager.lock().await.apply(
                            aspect_mode,
                            client_width,
                            client_height,
                            target_fps.clamp(60, 240),
                        );
                        if changed {
                            // 等待 Windows 显示器模式稳定后刷新分辨率与抓屏管线
                            tokio::time::sleep(Duration::from_millis(250)).await;
                            let displays = enumerate_displays();
                            let active_id = self.stream_settings.lock().await.display_id;
                            if let Some(d) = displays.get(active_id).or_else(|| displays.first()) {
                                *self.active_display.lock().await = d.clone();
                            }
                            self.start_or_restart_capture().await;
                        }
                        self.push_phase3_state().await;
                    }
                    ControlCommand::PrivacyConfig {
                        enabled,
                        preset,
                        block_local_input,
                    } => {
                        let parsed = PrivacyPreset::from_str_lossy(&preset);
                        let privacy = Arc::clone(&self.privacy);
                        let _ = tokio::task::spawn_blocking(move || {
                            privacy.apply(enabled, parsed, block_local_input);
                        })
                        .await;
                        self.push_phase3_state().await;
                    }
                    ControlCommand::PrivacyWallpaperUpload { data, .. } => {
                        let privacy = Arc::clone(&self.privacy);
                        let _ = tokio::task::spawn_blocking(move || {
                            match base64::engine::general_purpose::STANDARD.decode(data) {
                                Ok(bytes) => {
                                    if let Err(e) = privacy.save_custom_wallpaper(&bytes) {
                                        warn!("保存自定义隐私屏保失败: {e}");
                                    }
                                }
                                Err(e) => warn!("隐私屏保图片 Base64 解码失败: {e}"),
                            }
                        })
                        .await;
                        self.push_phase3_state().await;
                    }
                    ControlCommand::AutostartConfig { mode } => {
                        let target = match mode.as_str() {
                            "user" => AutoStartMode::User,
                            "elevated" => AutoStartMode::Elevated,
                            _ => AutoStartMode::Disabled,
                        };
                        if let Ok(exe) = std::env::current_exe() {
                            let tr = format!("\"{}\"", exe.display());
                            if let Err(e) = configure_autostart(target, &tr) {
                                warn!("远程修改开机自启失败: {e}");
                            }
                        }
                        self.push_phase3_state().await;
                    }
                    ControlCommand::RequestPhase3State => {
                        self.push_phase3_state().await;
                    }
                    ControlCommand::RequestKeyframe => {
                        if !self.switch_capture_seamlessly().await {
                            self.start_or_restart_capture().await;
                        }
                    }
                }
            }
        }
    }

    fn ensure_audio_started(&self) {
        if self.audio_started.swap(true, Ordering::SeqCst) {
            return;
        }
        let (pkt_tx, mut pkt_rx) = mpsc::channel::<Bytes>(16);
        let stop_rx = self.stop_tx.subscribe();
        let _audio_handle = spawn_audio_pipeline(
            self.ffmpeg_path.clone(),
            Arc::clone(&self.audio_enabled),
            pkt_tx,
            stop_rx,
        );

        let audio_track = Arc::clone(&self.audio_track);
        let mut session_stop_rx = self.stop_tx.subscribe();
        tokio::spawn(async move {
            let opus_duration = Duration::from_millis(20);
            loop {
                tokio::select! {
                    _ = session_stop_rx.changed() => {
                        if *session_stop_rx.borrow() { break; }
                    }
                    maybe_pkt = pkt_rx.recv() => {
                        let Some(data) = maybe_pkt else { break; };
                        let sample = Sample {
                            data,
                            duration: opus_duration,
                            ..Default::default()
                        };
                        if let Err(e) = audio_track.write_sample(&sample).await {
                            warn!("写入 WebRTC 音频包失败: {e}");
                            break;
                        }
                    }
                }
            }
        });
    }

    fn ensure_cursor_shape_watcher_started(&self) {
        if self.cursor_watcher_started.swap(true, Ordering::SeqCst) {
            return;
        }
        let control_dc = Arc::clone(&self.control_dc);
        let mut stop_rx = self.stop_tx.subscribe();

        tokio::spawn(async move {
            let mut last_shape = "";
            let mut interval = tokio::time::interval(Duration::from_millis(60));
            loop {
                tokio::select! {
                    _ = stop_rx.changed() => {
                        if *stop_rx.borrow() { break; }
                    }
                    _ = interval.tick() => {
                        let shape = detect_cursor_shape();
                        if shape == last_shape {
                            continue;
                        }
                        last_shape = shape;
                        if let Some(dc) = control_dc.lock().await.as_ref() {
                            let payload = json!({
                                "t": "cursor_shape",
                                "shape": shape,
                            });
                            let _ = dc.send_text(payload.to_string()).await;
                        }
                    }
                }
            }
        });
    }

    fn ensure_clipboard_watcher_started(&self) {
        if self.clipboard_started.swap(true, Ordering::SeqCst) {
            return;
        }
        let control_dc = Arc::clone(&self.control_dc);
        let last_hash = Arc::clone(&self.last_clipboard_hash);
        let mut stop_rx = self.stop_tx.subscribe();
        let sid = self.session_id.clone();

        tokio::spawn(async move {
            let mut seq: u64 = 0;
            let mut interval = tokio::time::interval(Duration::from_millis(550));
            loop {
                tokio::select! {
                    _ = stop_rx.changed() => {
                        if *stop_rx.borrow() { break; }
                    }
                    _ = interval.tick() => {
                        let maybe_text = tokio::task::spawn_blocking(read_clipboard_text)
                            .await
                            .ok()
                            .flatten();
                        let Some(text) = maybe_text else { continue; };
                        if text.is_empty() || text.len() > 256 * 1024 {
                            continue;
                        }
                        let hash = text_hash(&text);
                        let mut guard = last_hash.lock().await;
                        if *guard == hash {
                            continue;
                        }
                        *guard = hash;
                        drop(guard);

                        if let Some(dc) = control_dc.lock().await.as_ref() {
                            seq += 1;
                            let payload = json!({
                                "t": "clipboard_sync",
                                "text": text,
                                "seq": seq,
                            });
                            if dc.send_text(payload.to_string()).await.is_ok() {
                                info!("[RTC {sid}] 已同步主机剪贴板到客户端 (seq={seq})");
                            }
                        }
                    }
                }
            }
        });
    }

    /// 立即停止旧管线并启动新管线（首次连接、切换显示器或用户调整画质）
    async fn start_or_restart_capture(&self) {
        let mut capture = self.capture.lock().await;
        if let Some(prev) = capture.take() {
            let _ = prev.stop_tx.send(true);
            let _ = prev.forward_task.await;
        }
        self.switching.store(false, Ordering::SeqCst);
        *capture = Some(self.spawn_pipeline(None, None).await);
    }

    /// 启动新管线，待其首个关键帧就绪后才停掉旧管线，画面不中断。
    /// 返回 false 表示当前无法无缝切换（未在采集、正在切换或机器不支持）。
    async fn switch_capture_seamlessly(&self) -> bool {
        if self.seamless_unsupported.load(Ordering::SeqCst) {
            return false;
        }
        let encoder = *self.active_encoder.lock().unwrap();
        let mut capture = self.capture.lock().await;
        if encoder.is_none() || capture.is_none() {
            return false;
        }
        if self.switching.swap(true, Ordering::SeqCst) {
            // 已有新管线即将带来关键帧
            return true;
        }
        let prev = capture.take();
        *capture = Some(self.spawn_pipeline(encoder, prev).await);
        true
    }

    async fn spawn_pipeline(
        &self,
        only_encoder: Option<&'static str>,
        previous: Option<CapturePipeline>,
    ) -> CapturePipeline {
        let settings = {
            let base = self.stream_settings.lock().await.clone();
            self.rate.lock().await.apply(&base)
        };
        let (cap_stop_tx, cap_stop_rx) = watch::channel(false);
        let mut forward_stop_rx = cap_stop_tx.subscribe();

        let (frame_tx, mut frame_rx) = mpsc::channel::<EncodedFrame>(8);
        let _cap_handle = spawn_capture_pipeline(
            self.ffmpeg_path.clone(),
            settings.clone(),
            only_encoder,
            frame_tx,
            cap_stop_rx,
        );

        let video_track = Arc::clone(&self.video_track);
        let control_dc = Arc::clone(&self.control_dc);
        let active_display = Arc::clone(&self.active_display);
        let audio_enabled = Arc::clone(&self.audio_enabled);
        let active_encoder = Arc::clone(&self.active_encoder);
        let switching = Arc::clone(&self.switching);
        let seamless_unsupported = Arc::clone(&self.seamless_unsupported);
        let mut session_stop_rx = self.stop_tx.subscribe();
        let rtp_clock = Arc::clone(&self.rtp_clock);
        let video_bytes_sent = Arc::clone(&self.video_bytes_sent);

        let forward_task = tokio::spawn(async move {
            let mut first_frame = None;
            if let Some(prev) = previous {
                // 旧管线继续出画，直到新管线的首个关键帧到达
                first_frame = tokio::select! {
                    f = tokio::time::timeout(SEAMLESS_SWITCH_TIMEOUT, frame_rx.recv()) => f.ok().flatten(),
                    _ = forward_stop_rx.changed() => None,
                    _ = session_stop_rx.changed() => None,
                };
                let stopping = *forward_stop_rx.borrow() || *session_stop_rx.borrow();
                if first_frame.is_none() && !stopping {
                    warn!("新编码管线未能与旧管线并存，继续使用旧管线");
                    seamless_unsupported.store(true, Ordering::SeqCst);
                    switching.store(false, Ordering::SeqCst);
                    // 关闭通道使新管线退出；本任务转为代管旧管线，直到被要求停止
                    drop(frame_rx);
                    let mut prev_task = prev.forward_task;
                    tokio::select! {
                        _ = forward_stop_rx.changed() => {}
                        _ = session_stop_rx.changed() => {}
                        _ = &mut prev_task => return,
                    }
                    let _ = prev.stop_tx.send(true);
                    let _ = prev_task.await;
                    return;
                }
                let _ = prev.stop_tx.send(true);
                let _ = prev.forward_task.await;
                switching.store(false, Ordering::SeqCst);
                if stopping {
                    return;
                }
            }

            let mut frames_in_window: u32 = 0;
            let mut bytes_in_window: usize = 0;
            let mut last_stats_at = Instant::now();

            loop {
                let frame = match first_frame.take() {
                    Some(f) => f,
                    None => tokio::select! {
                        _ = session_stop_rx.changed() => break,
                        _ = forward_stop_rx.changed() => break,
                        maybe_frame = frame_rx.recv() => match maybe_frame {
                            Some(f) => f,
                            None => break,
                        },
                    },
                };
                let frame_len = frame.data.len();
                let encoder_name = frame.encoder_name;
                // 自动重启后可能换了编码器，每帧更新
                *active_encoder.lock().unwrap() = Some(encoder_name);
                // 按真实挂钟时间写入 RTP 时间戳。write_sample 会先用当前时间戳打包再累加时长，
                // 因此先用空样本推进时钟，再以零时长发送本帧，否则时间戳会滞后一帧、被误判为抖动
                let advance = Sample {
                    duration: rtp_clock.lock().unwrap().advance(Instant::now()),
                    ..Default::default()
                };
                let sample = Sample {
                    data: frame.data,
                    ..Default::default()
                };
                let written = match video_track.write_sample(&advance).await {
                    Ok(()) => video_track.write_sample(&sample).await,
                    Err(e) => Err(e),
                };
                if let Err(e) = written {
                    warn!("写入 WebRTC 视频帧失败: {e}");
                    break;
                }

                frames_in_window += 1;
                bytes_in_window += frame_len;
                video_bytes_sent.fetch_add(frame_len as u64, Ordering::Relaxed);

                let elapsed = last_stats_at.elapsed();
                if elapsed >= Duration::from_secs(1) {
                    let fps = frames_in_window as f64 / elapsed.as_secs_f64();
                    let bitrate_kbps =
                        ((bytes_in_window as f64 * 8.0) / elapsed.as_secs_f64() / 1000.0) as u32;
                    frames_in_window = 0;
                    bytes_in_window = 0;
                    last_stats_at = Instant::now();

                    if let Some(dc) = control_dc.lock().await.as_ref() {
                        let d = active_display.lock().await.clone();
                        let stats_msg = json!({
                            "t": "host_stats",
                            "fps": (fps * 10.0).round() / 10.0,
                            "bitrateKbps": bitrate_kbps,
                            "encoder": encoder_name,
                            "width": d.width,
                            "height": d.height,
                            "displayId": d.id,
                            "audioActive": audio_enabled.load(Ordering::Relaxed),
                        });
                        if let Err(e) = dc.send_text(stats_msg.to_string()).await {
                            error!("发送 host_stats 失败: {e}");
                        }
                    }
                }
            }
        });

        CapturePipeline {
            stop_tx: cap_stop_tx,
            forward_task,
        }
    }

    /// 读取控制端的 RTCP 反馈：收到 PLI/FIR 立即补发关键帧，时延升高或持续丢包时自动降低码率
    fn spawn_video_feedback_loop(
        self: &Arc<Self>,
        sender: Arc<RTCRtpSender>,
        link_rtt: Arc<LinkRtt>,
    ) {
        let (fb_tx, mut fb_rx) = mpsc::unbounded_channel::<VideoFeedback>();

        tokio::spawn(async move {
            let ssrc = sender
                .get_parameters()
                .await
                .encodings
                .first()
                .map(|e| e.ssrc)
                .unwrap_or_default();
            while let Ok((packets, _)) = sender.read_rtcp().await {
                for pkt in packets {
                    let any = pkt.as_any();
                    let event = if let Some(p) = any.downcast_ref::<PictureLossIndication>() {
                        (p.media_ssrc == ssrc).then_some(VideoFeedback::KeyframeRequest)
                    } else if let Some(f) = any.downcast_ref::<FullIntraRequest>() {
                        f.fir
                            .iter()
                            .any(|e| e.ssrc == ssrc)
                            .then_some(VideoFeedback::KeyframeRequest)
                    } else if let Some(n) = any.downcast_ref::<TransportLayerNack>() {
                        (n.media_ssrc == ssrc).then(|| {
                            VideoFeedback::Nack(
                                n.nacks.iter().flat_map(|p| p.packet_list()).collect(),
                            )
                        })
                    } else if let Some(r) = any.downcast_ref::<ReceiverReport>() {
                        r.reports.iter().find(|x| x.ssrc == ssrc).map(|x| {
                            VideoFeedback::Report(
                                LossReport::new(x.total_lost, x.last_sequence_number),
                                report_rtt(
                                    ntp_middle(SystemTime::now()),
                                    x.last_sender_report,
                                    x.delay,
                                ),
                            )
                        })
                    } else {
                        None
                    };
                    if let Some(ev) = event {
                        if fb_tx.send(ev).is_err() {
                            return;
                        }
                    }
                }
            }
        });

        let weak = Arc::downgrade(self);
        let mut stop_rx = self.stop_tx.subscribe();
        tokio::spawn(async move {
            let mut tick = tokio::time::interval(Duration::from_secs(1));
            let mut nacked: HashSet<u16> = HashSet::new();
            let mut window_start: Option<LossReport> = None;
            let mut latest: Option<LossReport> = None;
            let mut keyframe_requested = false;
            let mut min_rtt: Option<Duration> = None;
            let mut sent_mark = (Instant::now(), 0u64);

            loop {
                tokio::select! {
                    _ = stop_rx.changed() => break,
                    ev = fb_rx.recv() => match ev {
                        None => break,
                        Some(VideoFeedback::Nack(seqs)) => nacked.extend(seqs),
                        Some(VideoFeedback::Report(report, rtt)) => {
                            if let Some(rtt) = rtt {
                                link_rtt.set(rtt);
                            }
                            min_rtt = min_rtt.into_iter().chain(rtt).min();
                            if window_start.is_none() {
                                window_start = Some(report);
                                nacked.clear();
                            }
                            latest = Some(report);
                        }
                        Some(VideoFeedback::KeyframeRequest) => {
                            keyframe_requested = true;
                            let Some(sess) = weak.upgrade() else { break; };
                            if sess.rate.lock().await.allow_keyframe(Instant::now()) {
                                info!("[RTC {}] 控制端请求关键帧，立即补发", sess.session_id);
                                // 此时控制端画面已停住，不支持无缝切换就直接重启
                                if !sess.switch_capture_seamlessly().await {
                                    sess.start_or_restart_capture().await;
                                }
                            }
                        }
                    },
                    _ = tick.tick() => {
                        let Some(sess) = weak.upgrade() else { break; };
                        let (Some(start), Some(end)) = (window_start, latest) else { continue; };
                        let (expected, unrecovered_loss) = end.since(&start);
                        if expected < MIN_WINDOW_PACKETS {
                            continue;
                        }
                        // 重传补回的包不计入累计丢包，因此同时参考 NACK 数量
                        let nack_loss = (nacked.len() as f64 / expected as f64).min(1.0);
                        let sent = sess.video_bytes_sent.load(Ordering::Relaxed);
                        let secs = sent_mark.0.elapsed().as_secs_f64().max(0.001);
                        let sent_kbps = ((sent - sent_mark.1) as f64 * 8.0 / 1000.0 / secs) as u32;
                        sent_mark = (Instant::now(), sent);
                        let window = FeedbackWindow {
                            loss: nack_loss.max(unrecovered_loss),
                            unrecovered_loss,
                            rtt: min_rtt.take(),
                            sent_kbps,
                            keyframe_requested,
                        };
                        nacked.clear();
                        keyframe_requested = false;
                        window_start = Some(end);

                        if sess.switching.load(Ordering::SeqCst) {
                            continue;
                        }
                        let base_kbps = sess.stream_settings.lock().await.bitrate_kbps;
                        let (changed, level) = {
                            let mut rate = sess.rate.lock().await;
                            (rate.on_window(Instant::now(), window, base_kbps), rate.level())
                        };
                        if changed {
                            info!(
                                "[RTC {}] 往返时延 {}ms，丢包率 {:.1}%，发送 {sent_kbps}kbps，自动切换到码率档位 {level}",
                                sess.session_id,
                                window.rtt.unwrap_or_default().as_millis(),
                                window.loss * 100.0
                            );
                            if !sess.switch_capture_seamlessly().await {
                                sess.start_or_restart_capture().await;
                            }
                        }
                    }
                }
            }
        });
    }

    /// 退出远控 / 断线时的铁律清理：无条件释放残留按键、撤下隐私屏保、解除本地键鼠锁定并恢复原始分辨率！
    pub async fn shutdown(&self) {
        self.release_tracked_keys().await;
        self.privacy.disable_and_restore();
        self.aspect_manager.lock().await.restore();
        let _ = self.stop_tx.send(true);
        if let Some(capture) = self.capture.lock().await.take() {
            let _ = capture.stop_tx.send(true);
        }
        let _ = self.peer_connection.close().await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use webrtc::rtp_transceiver::rtp_codec::RTPCodecType;
    use webrtc::rtp_transceiver::rtp_transceiver_direction::RTCRtpTransceiverDirection;
    use webrtc::rtp_transceiver::RTCRtpTransceiverInit;

    #[test]
    fn test_rtp_clock_follows_wall_clock_without_drift() {
        let t0 = Instant::now();
        let mut clock = RtpClock::new(t0);
        let mut ticks = 0u64;
        // 不均匀间隔 + 一次 5 秒停顿，累计时间戳仍与挂钟一致
        for ms in [8.3, 16.6, 25.0, 33.1, 5033.1, 5041.4] {
            let d = clock.advance(t0 + Duration::from_secs_f64(ms / 1000.0));
            ticks += (d.as_secs_f64() * 90_000.0) as u64;
            assert!((ticks as f64 / 90.0 - ms).abs() < 0.05, "{ticks} vs {ms}");
        }
    }

    #[test]
    fn test_report_rtt_from_sender_report_timestamps() {
        let t0 = SystemTime::now();
        let now = ntp_middle(t0 + Duration::from_millis(350));
        // 对端收到发送报告后等了 250ms 才回报 -> 往返 100ms
        let rtt = report_rtt(now, ntp_middle(t0), 65536 / 4).unwrap();
        assert!((rtt.as_secs_f64() - 0.1).abs() < 0.001, "{rtt:?}");
        assert_eq!(report_rtt(now, 0, 0), None);
        assert_eq!(report_rtt(1000, 1002, 0), Some(Duration::ZERO));
        // 本机时间被回拨
        assert_eq!(report_rtt(0, 65536 * 30, 0), None);
    }

    #[test]
    fn test_loss_report_uses_cumulative_counts_across_window() {
        let start = LossReport::new(10, 1000);
        assert_eq!(LossReport::new(40, 2000).since(&start), (1000, 0.03));
        // 重传补回后累计丢包减少（含 24 位负数）不应算作丢包
        assert_eq!(LossReport::new(0xFF_FFFE, 1100).since(&start), (100, 0.0));
        assert_eq!(LossReport::new(10, 1000).since(&start), (0, 0.0));
    }

    #[tokio::test]
    async fn test_real_webrtc_offer_answer_connects_first_try_without_tun_leak() {
        // 创建干净的客户端 PeerConnection（带回环支持）
        let mut me = MediaEngine::default();
        me.register_default_codecs().unwrap();
        let mut se = SettingEngine::default();
        se.set_include_loopback_candidate(true);
        se.set_ip_filter(Box::new(|ip| match ip {
            std::net::IpAddr::V4(v4) => {
                let o = v4.octets();
                !(o[0] == 198 && (o[1] == 18 || o[1] == 19))
            }
            _ => false,
        }));
        let api = APIBuilder::new()
            .with_media_engine(me)
            .with_setting_engine(se)
            .build();
        let client_pc = Arc::new(
            api.new_peer_connection(RTCConfiguration::default())
                .await
                .unwrap(),
        );
        client_pc
            .add_transceiver_from_kind(
                RTPCodecType::Video,
                Some(RTCRtpTransceiverInit {
                    direction: RTCRtpTransceiverDirection::Recvonly,
                    send_encodings: vec![],
                }),
            )
            .await
            .unwrap();
        client_pc
            .add_transceiver_from_kind(
                RTPCodecType::Audio,
                Some(RTCRtpTransceiverInit {
                    direction: RTCRtpTransceiverDirection::Recvonly,
                    send_encodings: vec![],
                }),
            )
            .await
            .unwrap();
        let _dc = client_pc.create_data_channel("control", None).await.unwrap();

        let (sig_tx, _sig_rx) = mpsc::unbounded_channel();
        let host_session = RtcSession::create(
            "test-first-try".into(),
            vec![],
            "ffmpeg".into(),
            StreamSettings::default(),
            sig_tx,
        )
        .await
        .unwrap();

        let offer = client_pc.create_offer(None).await.unwrap();
        let mut client_gather = client_pc.gathering_complete_promise().await;
        client_pc.set_local_description(offer).await.unwrap();
        let _ = tokio::time::timeout(Duration::from_millis(800), client_gather.recv()).await;
        let full_offer_sdp = client_pc.local_description().await.unwrap().sdp;

        let answer_sdp = host_session.handle_offer(full_offer_sdp).await.unwrap();
        assert!(
            !answer_sdp.contains(" 198.18."),
            "Answer SDP 不应包含代理 TUN 198.18.x.x 候选"
        );
        assert!(
            answer_sdp.contains("a=candidate:"),
            "Answer SDP 必须内嵌完整 ICE 候选"
        );

        let (connected_tx, connected_rx) = tokio::sync::oneshot::channel::<()>();
        let connected_tx = Arc::new(std::sync::Mutex::new(Some(connected_tx)));
        client_pc.on_peer_connection_state_change(Box::new(move |st| {
            let tx_arc = Arc::clone(&connected_tx);
            Box::pin(async move {
                if st == RTCPeerConnectionState::Connected {
                    if let Some(tx) = tx_arc.lock().unwrap().take() {
                        let _ = tx.send(());
                    }
                }
            })
        }));

        client_pc
            .set_remote_description(RTCSessionDescription::answer(answer_sdp).unwrap())
            .await
            .unwrap();

        tokio::time::timeout(Duration::from_secs(5), connected_rx)
            .await
            .expect("WebRTC 必须在 5 秒内首次直连成功")
            .unwrap();

        host_session.shutdown().await;
        let _ = client_pc.close().await;
    }
}

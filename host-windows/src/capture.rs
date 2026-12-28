use crate::display::{capture_target, CaptureTarget};
use bytes::{BufMut, Bytes, BytesMut};
use std::process::Stdio;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader};
use tokio::process::Command;
use tokio::sync::{mpsc, watch};
use tracing::{error, info, warn};

#[derive(Debug, Clone)]
pub struct StreamSettings {
    pub display_id: usize,
    pub fps: u32,
    pub bitrate_kbps: u32,
    pub quality_preset: String, // "sharp_text" | "balanced" | "low_bandwidth"
    pub draw_mouse: bool,
    /// 弱网降档时收紧 VBV，避免关键帧瞬时突发塞满窄链路
    pub limit_bursts: bool,
}

impl Default for StreamSettings {
    fn default() -> Self {
        Self {
            display_id: 0,
            fps: 120,
            bitrate_kbps: 24000,
            quality_preset: "ultra_2k_120".to_string(),
            draw_mouse: true,
            limit_bursts: false,
        }
    }
}

/// 编码器 VBV 缓冲（kbit），决定单个关键帧的最大体积
fn vbv_kbits(maxrate_kbps: u32, limit_bursts: bool) -> u32 {
    if limit_bursts {
        (maxrate_kbps / 15).clamp(120, 1200)
    } else {
        (maxrate_kbps / 16).clamp(600, 1500)
    }
}

#[derive(Debug, Clone)]
pub struct EncodedFrame {
    pub data: Bytes,
    #[allow(dead_code)]
    pub is_keyframe: bool,
    pub encoder_name: &'static str,
}

/// FLV/AVC 零等待精确帧提取器：
/// 每帧末尾由 FLV Tag 的 DataSize 精确界定，最后一字节到达 stdout 瞬间立即输出 Annex-B 帧（0 ms 攒帧等待）
pub struct FlvAvcFrameExtractor {
    buf: Vec<u8>,
    header_parsed: bool,
    nalu_len_size: usize,
    sps_pps_annexb: Vec<u8>,
}

impl FlvAvcFrameExtractor {
    pub fn new() -> Self {
        Self {
            buf: Vec::with_capacity(256 * 1024),
            header_parsed: false,
            nalu_len_size: 4,
            sps_pps_annexb: Vec::new(),
        }
    }

    pub fn push(&mut self, chunk: &[u8], out: &mut Vec<(Bytes, bool)>) {
        self.buf.extend_from_slice(chunk);

        if !self.header_parsed {
            if self.buf.len() < 13 {
                return;
            }
            let header_len =
                u32::from_be_bytes([self.buf[5], self.buf[6], self.buf[7], self.buf[8]]) as usize;
            let skip = header_len.saturating_add(4);
            if self.buf.len() < skip {
                return;
            }
            self.buf.drain(..skip);
            self.header_parsed = true;
        }

        loop {
            if self.buf.len() < 11 {
                return;
            }
            let tag_type = self.buf[0];
            let data_size = ((self.buf[1] as usize) << 16)
                | ((self.buf[2] as usize) << 8)
                | (self.buf[3] as usize);
            let total_tag_len = 11 + data_size + 4;
            if self.buf.len() < total_tag_len {
                return;
            }

            if tag_type == 0x09 && data_size >= 5 {
                let body = &self.buf[11..11 + data_size];
                let frame_type = body[0] >> 4;
                let codec_id = body[0] & 0x0F;
                if codec_id == 7 {
                    let avc_pkt_type = body[1];
                    let payload = &body[5..];
                    if avc_pkt_type == 0 {
                        let cfg_copy = payload.to_vec();
                        self.parse_avc_config(&cfg_copy);
                    } else if avc_pkt_type == 1 {
                        let is_keyframe = frame_type == 1;
                        if let Some(frame) = self.convert_avcc_to_annexb(payload, is_keyframe) {
                            out.push((frame, is_keyframe));
                        }
                    }
                }
            }

            self.buf.drain(..total_tag_len);
        }
    }

    fn parse_avc_config(&mut self, record: &[u8]) {
        if record.len() < 7 {
            return;
        }
        self.nalu_len_size = ((record[4] & 0x03) as usize) + 1;
        let mut pos = 5;
        let num_sps = (record[pos] & 0x1F) as usize;
        pos += 1;

        let mut param_sets = Vec::with_capacity(128);
        for _ in 0..num_sps {
            if pos + 2 > record.len() {
                return;
            }
            let len = u16::from_be_bytes([record[pos], record[pos + 1]]) as usize;
            pos += 2;
            if pos + len > record.len() {
                return;
            }
            param_sets.extend_from_slice(&[0, 0, 0, 1]);
            param_sets.extend_from_slice(&record[pos..pos + len]);
            pos += len;
        }

        if pos >= record.len() {
            self.sps_pps_annexb = param_sets;
            return;
        }
        let num_pps = record[pos] as usize;
        pos += 1;
        for _ in 0..num_pps {
            if pos + 2 > record.len() {
                break;
            }
            let len = u16::from_be_bytes([record[pos], record[pos + 1]]) as usize;
            pos += 2;
            if pos + len > record.len() {
                break;
            }
            param_sets.extend_from_slice(&[0, 0, 0, 1]);
            param_sets.extend_from_slice(&record[pos..pos + len]);
            pos += len;
        }

        if !param_sets.is_empty() {
            self.sps_pps_annexb = param_sets;
        }
    }

    fn convert_avcc_to_annexb(&self, payload: &[u8], is_keyframe: bool) -> Option<Bytes> {
        let len_size = self.nalu_len_size.clamp(1, 4);
        let mut out = BytesMut::with_capacity(payload.len() + self.sps_pps_annexb.len() + 16);
        let mut has_sps = false;
        let mut has_nal = false;

        // 先扫一遍检查是否已内嵌 SPS
        let mut scan = 0;
        while scan + len_size <= payload.len() {
            let nalu_len = read_be_len(&payload[scan..scan + len_size]);
            scan += len_size;
            if nalu_len == 0 || scan + nalu_len > payload.len() {
                break;
            }
            if (payload[scan] & 0x1F) == 7 {
                has_sps = true;
                break;
            }
            scan += nalu_len;
        }

        if is_keyframe && !has_sps && !self.sps_pps_annexb.is_empty() {
            out.put_slice(&self.sps_pps_annexb);
        }

        let mut pos = 0;
        while pos + len_size <= payload.len() {
            let nalu_len = read_be_len(&payload[pos..pos + len_size]);
            pos += len_size;
            if nalu_len == 0 || pos + nalu_len > payload.len() {
                break;
            }
            out.put_slice(&[0, 0, 0, 1]);
            out.put_slice(&payload[pos..pos + nalu_len]);
            has_nal = true;
            pos += nalu_len;
        }

        if has_nal {
            Some(out.freeze())
        } else {
            None
        }
    }
}

fn read_be_len(slice: &[u8]) -> usize {
    let mut v = 0usize;
    for &b in slice {
        v = (v << 8) | (b as usize);
    }
    v
}

/// 增量式 H.264 Annex-B Access Unit (AU) 切帧器
/// 精确利用 SPS/PPS/AUD 与 VCL slice header `first_mb_in_slice == 0` 判定帧边界
#[allow(dead_code)]
pub struct AnnexBAuSplitter {
    buf: Vec<u8>,
    current_au: BytesMut,
    has_vcl: bool,
    current_is_keyframe: bool,
}

impl AnnexBAuSplitter {
    pub fn new() -> Self {
        Self {
            buf: Vec::with_capacity(256 * 1024),
            current_au: BytesMut::with_capacity(128 * 1024),
            has_vcl: false,
            current_is_keyframe: false,
        }
    }

    pub fn push(&mut self, chunk: &[u8], out: &mut Vec<(Bytes, bool)>) {
        self.buf.extend_from_slice(chunk);

        let mut starts = find_start_codes(&self.buf);
        if starts.len() < 2 {
            return;
        }

        // 保留最后一个起始码之后未确认完整的数据
        let last_pos = starts.pop().unwrap();
        for idx in 0..starts.len() {
            let nal_start = starts[idx];
            let nal_end = if idx + 1 < starts.len() {
                starts[idx + 1]
            } else {
                last_pos
            };
            let nal_with_sc = &self.buf[nal_start..nal_end];
            Self::process_nal(
                &mut self.current_au,
                &mut self.has_vcl,
                &mut self.current_is_keyframe,
                nal_with_sc,
                out,
            );
        }

        self.buf.drain(..last_pos);
    }

    fn process_nal(
        current_au: &mut BytesMut,
        has_vcl: &mut bool,
        current_is_keyframe: &mut bool,
        nal_with_sc: &[u8],
        out: &mut Vec<(Bytes, bool)>,
    ) {
        let sc_len = if nal_with_sc.starts_with(&[0, 0, 0, 1]) {
            4
        } else if nal_with_sc.starts_with(&[0, 0, 1]) {
            3
        } else {
            return;
        };

        let nal = &nal_with_sc[sc_len..];
        if nal.is_empty() {
            return;
        }

        let nal_type = nal[0] & 0x1F;
        let is_vcl = nal_type == 1 || nal_type == 5;
        let is_first_mb_zero = is_vcl && nal.len() > 1 && (nal[1] & 0x80) != 0;
        let starts_new_au = *has_vcl
            && (matches!(nal_type, 6 | 7 | 8 | 9) || is_first_mb_zero);

        if starts_new_au && !current_au.is_empty() {
            let frame = current_au.split().freeze();
            out.push((frame, *current_is_keyframe));
            *has_vcl = false;
            *current_is_keyframe = false;
        }

        // 统一规范化为 4 字节起始码，最大化 WebRTC 兼容性
        current_au.put_slice(&[0, 0, 0, 1]);
        current_au.put_slice(nal);

        if is_vcl {
            *has_vcl = true;
            if nal_type == 5 {
                *current_is_keyframe = true;
            }
        }
    }
}

fn find_start_codes(data: &[u8]) -> Vec<usize> {
    let mut positions = Vec::new();
    let mut i = 0;
    let len = data.len();
    while i + 3 < len {
        if data[i] == 0 && data[i + 1] == 0 {
            if data[i + 2] == 1 {
                positions.push(i);
                i += 3;
                continue;
            } else if i + 3 < len && data[i + 2] == 0 && data[i + 3] == 1 {
                positions.push(i);
                i += 4;
                continue;
            }
        }
        i += 1;
    }
    positions
}

/// 编码后端，按优先级排列。无独显的机器由核显 (Intel QSV / AMD AMF) 硬编，最后才用 CPU 软编
const BACKENDS: [(&str, ArgsBuilder); 7] = [
    ("h264_nvenc_zerocopy", build_nvenc_zerocopy_args),
    ("h264_nvenc_fallback", build_nvenc_download_args),
    ("h264_qsv", build_qsv_args),
    ("h264_qsv_cabac", build_qsv_cabac_args),
    ("h264_amf", build_amf_args),
    ("libx264_ddagrab", build_x264_ddagrab_args),
    ("libx264_fallback", build_x264_gdigrab_args),
];
type ArgsBuilder = fn(&StreamSettings, &CaptureTarget) -> Vec<String>;

/// 本机上次成功出画的硬件后端，下次优先使用，省去逐个试错。
/// 软编不记录：硬编可能只是一时被占用，不能因此长期停留在软编
static LAST_GOOD_BACKEND: AtomicUsize = AtomicUsize::new(0);

/// 启动后迟迟没有首帧则换下一个后端
const FIRST_FRAME_TIMEOUT: Duration = Duration::from_secs(5);
/// 抓屏会持续补帧，超过此时间没有任何帧说明抓屏已失效
const STALL_TIMEOUT: Duration = Duration::from_secs(3);
/// 抓屏中断后先只重试原后端，避免桌面短暂不可用时误降级到软编
const SAME_BACKEND_RETRY: Duration = Duration::from_secs(15);
const RETRY_DELAY: Duration = Duration::from_millis(300);

#[derive(Debug, PartialEq)]
enum RunEnd {
    Stopped,
    /// 未产出任何帧
    NoOutput,
    /// 正常出画后中断（切换刷新率 / 分辨率、UAC 安全桌面、显卡驱动重置等）
    Interrupted,
}

/// 启动桌面抓屏与低延迟 H.264 编码协程，抓屏中断后自动重启，直到被要求停止
/// `only_encoder` 指定时只尝试该编码器（用于无缝切换：新管线启动失败时保留旧管线，而不是回退软编）
pub fn spawn_capture_pipeline(
    ffmpeg_path: String,
    settings: StreamSettings,
    only_encoder: Option<&'static str>,
    frame_tx: mpsc::Sender<EncodedFrame>,
    mut stop_rx: watch::Receiver<bool>,
) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        let mut current: Option<usize> = None;
        let mut interrupted_at: Option<Instant> = None;

        loop {
            let retry_same =
                interrupted_at.is_some_and(|t: Instant| t.elapsed() < SAME_BACKEND_RETRY);
            let candidates: Vec<usize> = match (only_encoder, current) {
                (_, Some(i)) if retry_same => vec![i],
                (Some(only), None) => BACKENDS
                    .iter()
                    .position(|(name, _)| *name == only)
                    .into_iter()
                    .collect(),
                _ => backend_order(LAST_GOOD_BACKEND.load(Ordering::Relaxed)),
            };

            for i in candidates {
                match run_backend(&ffmpeg_path, &settings, i, &frame_tx, &mut stop_rx).await {
                    RunEnd::Stopped => return,
                    RunEnd::NoOutput => {}
                    RunEnd::Interrupted => {
                        current = Some(i);
                        interrupted_at = Some(Instant::now());
                        break;
                    }
                }
            }

            if only_encoder.is_some() && current.is_none() {
                return;
            }
            tokio::select! {
                _ = stop_rx.changed() => return,
                _ = frame_tx.closed() => return,
                _ = tokio::time::sleep(RETRY_DELAY) => {}
            }
        }
    })
}

fn is_software(encoder_name: &str) -> bool {
    encoder_name.starts_with("libx264")
}

fn backend_order(first: usize) -> Vec<usize> {
    std::iter::once(first)
        .chain((0..BACKENDS.len()).filter(|i| *i != first))
        .collect()
}

async fn run_backend(
    ffmpeg_path: &str,
    settings: &StreamSettings,
    index: usize,
    frame_tx: &mpsc::Sender<EncodedFrame>,
    stop_rx: &mut watch::Receiver<bool>,
) -> RunEnd {
    let (encoder_name, build_args) = BACKENDS[index];
    if *stop_rx.borrow() {
        return RunEnd::Stopped;
    }
    let target = capture_target(settings.display_id);
    info!(
        "启动采集编码管线 [{encoder_name}] display={} fps={} bitrate={}kbps {target:?}",
        settings.display_id, settings.fps, settings.bitrate_kbps
    );

    let mut cmd = Command::new(ffmpeg_path);
    cmd.args(build_args(settings, &target))
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    #[cfg(windows)]
    if !is_software(encoder_name) {
        // 被控端 CPU 繁忙时仍按时抓屏；软编本身很吃 CPU，保持普通优先级
        const ABOVE_NORMAL_PRIORITY_CLASS: u32 = 0x8000;
        cmd.creation_flags(ABOVE_NORMAL_PRIORITY_CLASS);
    }

    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => {
            warn!("无法启动 FFmpeg ({ffmpeg_path}): {e}");
            return RunEnd::NoOutput;
        }
    };
    let Some(mut stdout) = child.stdout.take() else {
        return RunEnd::NoOutput;
    };
    if let Some(stderr) = child.stderr.take() {
        tokio::spawn(async move {
            let mut lines = BufReader::new(stderr).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                if ["Error", "error", "Cannot", "failed"]
                    .iter()
                    .any(|k| line.contains(k))
                {
                    warn!("[ffmpeg/{encoder_name}] {line}");
                }
            }
        });
    }

    let mut extractor = FlvAvcFrameExtractor::new();
    let mut read_buf = vec![0u8; 64 * 1024];
    let mut out_frames = Vec::with_capacity(8);
    let mut produced_any = false;
    let started = Instant::now();

    let end = 'run: loop {
        let timeout = if produced_any {
            STALL_TIMEOUT
        } else {
            FIRST_FRAME_TIMEOUT.saturating_sub(started.elapsed())
        };
        let ended = if produced_any {
            RunEnd::Interrupted
        } else {
            RunEnd::NoOutput
        };
        tokio::select! {
            _ = stop_rx.changed() => break RunEnd::Stopped,
            read_res = tokio::time::timeout(timeout, stdout.read(&mut read_buf)) => match read_res {
                Err(_) => {
                    warn!("采集管线 [{encoder_name}] {} 秒内没有新画面", timeout.as_secs());
                    break ended;
                }
                Ok(Ok(0)) => {
                    warn!("采集管线 [{encoder_name}] 已退出");
                    break ended;
                }
                Ok(Err(e)) => {
                    error!("读取采集管线失败: {e}");
                    break ended;
                }
                Ok(Ok(n)) => {
                    out_frames.clear();
                    extractor.push(&read_buf[..n], &mut out_frames);
                    for (data, is_keyframe) in out_frames.drain(..) {
                        if !produced_any {
                            produced_any = true;
                            if !is_software(encoder_name) {
                                LAST_GOOD_BACKEND.store(index, Ordering::Relaxed);
                            }
                        }
                        let frame = EncodedFrame { data, is_keyframe, encoder_name };
                        match frame_tx.try_send(frame) {
                            Ok(()) => {}
                            Err(mpsc::error::TrySendError::Full(_)) => {
                                // 丢掉一帧后，后续 P 帧都无法正确解码：立即重启以获得新关键帧
                                warn!("采集管线 [{encoder_name}] 发送积压，重启以获取关键帧");
                                break 'run RunEnd::Interrupted;
                            }
                            Err(mpsc::error::TrySendError::Closed(_)) => {
                                break 'run RunEnd::Stopped;
                            }
                        }
                    }
                }
            },
        }
    };
    let _ = child.kill().await;
    end
}

fn strings(args: &[&str]) -> Vec<String> {
    args.iter().map(|a| a.to_string()).collect()
}

/// 由屏幕刷新事件驱动的抓屏滤镜，再按时间槽限制到目标帧率。
///
/// ddagrab 自带的 framerate 靠 Sleep 定时，而 Windows 默认定时器精度约 15.6ms，
/// 请求 120 帧实际只有 65 帧左右。framerate 设为 1000 后它不再睡眠，只等待桌面刷新。
fn ddagrab_filter(s: &StreamSettings, t: &CaptureTarget, fps: u32) -> String {
    format!(
        "ddagrab=output_idx={}:framerate=1000:draw_mouse={},\
         select='isnan(prev_selected_t)+gt(floor(t*{fps}),floor(prev_selected_t*{fps}))'",
        t.output,
        u8::from(s.draw_mouse)
    )
}

fn assemble(input: Vec<String>, codec: &[&str], rate: RateArgs, fps_args: &[&str]) -> Vec<String> {
    let mut args = strings(&[
        "-hide_banner",
        "-loglevel",
        "warning",
        "-fflags",
        "+nobuffer",
        "-flags",
        "+low_delay",
    ]);
    args.extend(input);
    args.extend(strings(codec));
    args.extend([
        "-b:v".into(),
        format!("{}k", rate.target_kbps),
        "-maxrate".into(),
        format!("{}k", rate.max_kbps),
        "-bufsize".into(),
        format!("{}k", rate.vbv_kbits),
        "-g".into(),
        (rate.fps * GOP_SECONDS).to_string(),
        "-bf".into(),
        "0".into(),
    ]);
    // 必须显式声明帧率：编码器据此分配每帧码率，探测出错会把每帧压成灰屏
    args.extend(strings(fps_args));
    args.push(rate.fps.to_string());
    args.extend(strings(&["-flush_packets", "1", "-f", "flv", "pipe:1"]));
    args
}

/// 关键帧由控制端按需请求，周期关键帧只作兜底，间隔放长以减少周期性卡顿
const GOP_SECONDS: u32 = 4;

struct RateArgs {
    fps: u32,
    target_kbps: u32,
    max_kbps: u32,
    vbv_kbits: u32,
}

fn hardware_rate(s: &StreamSettings) -> RateArgs {
    let max_kbps = s.bitrate_kbps.clamp(800, 24000);
    RateArgs {
        fps: s.fps.max(1),
        target_kbps: max_kbps * 3 / 4,
        max_kbps,
        vbv_kbits: vbv_kbits(max_kbps, s.limit_bursts),
    }
}

/// CPU 软编 2K 120Hz 会占满处理器反而更卡，限制在 60 帧
fn software_rate(s: &StreamSettings) -> RateArgs {
    let max_kbps = s.bitrate_kbps.clamp(800, 12000);
    RateArgs {
        fps: s.fps.clamp(1, 60),
        target_kbps: max_kbps,
        max_kbps,
        vbv_kbits: vbv_kbits(max_kbps, s.limit_bursts),
    }
}

fn ddagrab_input(s: &StreamSettings, t: &CaptureTarget, fps: u32, suffix: &str) -> Vec<String> {
    vec![
        // 显示器可能不在第一块显卡上（多显卡、虚拟显示器），须在其所属显卡上抓屏
        "-init_hw_device".into(),
        format!("d3d11va=cap:{}", t.adapter),
        "-filter_hw_device".into(),
        "cap".into(),
        "-filter_complex".into(),
        format!("{}{suffix}", ddagrab_filter(s, t, fps)),
    ]
}

const TO_NV12: &str = ",hwdownload,format=bgra,format=nv12";

/// VBR + qmin：静止画面自动降到很低的码率，同时 VBV 能真正约束关键帧体积
/// （此前的 -cq 会无视 VBV，2K 关键帧可达 800KB，每秒卡顿一次）
fn nvenc_codec(qmin: &'static str) -> Vec<&'static str> {
    vec![
        "-c:v", "h264_nvenc", "-preset", "p1", "-tune", "ull", "-zerolatency", "1", "-delay", "0",
        "-rc-lookahead", "0", "-no-scenecut", "1", "-spatial-aq", "0", "-temporal-aq", "0", "-rc",
        "vbr", "-qmin", qmin, "-forced-idr", "1", "-profile:v", "main", "-level", "auto",
        // 控制端用 CPU 解码，CAVLC 比 CABAC 省约 1/3 解码耗时，画质几乎不变
        "-coder", "cavlc",
    ]
}

fn qmin_for(s: &StreamSettings) -> &'static str {
    if s.quality_preset == "low_bandwidth" {
        "26"
    } else {
        "20"
    }
}

/// N 卡：D3D11 显存零拷贝
fn build_nvenc_zerocopy_args(s: &StreamSettings, t: &CaptureTarget) -> Vec<String> {
    let rate = hardware_rate(s);
    let input = ddagrab_input(s, t, rate.fps, "");
    assemble(input, &nvenc_codec(qmin_for(s)), rate, &["-fpsmax"])
}

/// N 卡，但显示器接在另一块显卡上：经内存中转。
/// 须显式指定编码设备，否则 ffmpeg 会把抓屏所用的显卡交给编码器而启动失败（AMF 同理）
fn build_nvenc_download_args(s: &StreamSettings, t: &CaptureTarget) -> Vec<String> {
    let rate = hardware_rate(s);
    let mut input = strings(&["-init_hw_device", "cuda=enc"]);
    input.extend(ddagrab_input(s, t, rate.fps, TO_NV12));
    assemble(input, &nvenc_codec(qmin_for(s)), rate, &["-fpsmax"])
}

/// Intel 核显 / 独显，CAVLC 以减轻控制端解码负担
fn build_qsv_args(s: &StreamSettings, t: &CaptureTarget) -> Vec<String> {
    qsv_args(s, t, &["-cavlc", "1"])
}

/// 个别 Intel 型号不接受 CAVLC 时，仍优先使用硬件编码
fn build_qsv_cabac_args(s: &StreamSettings, t: &CaptureTarget) -> Vec<String> {
    qsv_args(s, t, &[])
}

fn qsv_args(s: &StreamSettings, t: &CaptureTarget, extra: &[&'static str]) -> Vec<String> {
    let rate = hardware_rate(s);
    let input = ddagrab_input(s, t, rate.fps, TO_NV12);
    let mut codec = vec![
        "-c:v", "h264_qsv", "-preset", "veryfast", "-async_depth", "1", "-look_ahead", "0",
        "-forced_idr", "1", "-profile:v", "main",
    ];
    codec.extend_from_slice(extra);
    assemble(input, &codec, rate, &["-fpsmax"])
}

/// AMD 核显 / 独显
fn build_amf_args(s: &StreamSettings, t: &CaptureTarget) -> Vec<String> {
    let rate = hardware_rate(s);
    let mut input = Vec::new();
    if let Some(amd) = t.amd_adapter {
        input.push("-init_hw_device".into());
        input.push(format!("d3d11va=amd:{amd}"));
        input.extend(strings(&["-init_hw_device", "amf=enc@amd"]));
    }
    input.extend(ddagrab_input(s, t, rate.fps, TO_NV12));
    let codec = [
        "-c:v", "h264_amf", "-usage", "ultralowlatency", "-quality", "speed", "-rc", "vbr_peak",
        "-latency", "1", "-async_depth", "1", "-frame_skipping", "0", "-filler_data", "0",
        "-forced_idr", "1", "-qmin", qmin_for(s), "-profile:v", "main",
    ];
    assemble(input, &codec, rate, &["-fpsmax"])
}

fn x264_codec(s: &StreamSettings) -> Vec<&'static str> {
    vec![
        "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-qmin", qmin_for(s),
        "-x264-params", "repeat-headers=1",
    ]
}

/// 没有可用的硬件编码器：桌面复制抓屏 + CPU 软编
fn build_x264_ddagrab_args(s: &StreamSettings, t: &CaptureTarget) -> Vec<String> {
    let rate = software_rate(s);
    let input = ddagrab_input(s, t, rate.fps, ",hwdownload,format=bgra,format=yuv420p");
    assemble(input, &x264_codec(s), rate, &["-fpsmax"])
}

/// 最终兜底：GDI 抓屏 + CPU 软编
fn build_x264_gdigrab_args(s: &StreamSettings, t: &CaptureTarget) -> Vec<String> {
    let rate = software_rate(s);
    let mut input = strings(&["-f", "gdigrab", "-framerate"]);
    input.push(rate.fps.to_string());
    input.push("-draw_mouse".into());
    input.push(u8::from(s.draw_mouse).to_string());
    // 不指定区域会抓取整个虚拟桌面，多显示器时所有屏幕会拼在一起
    input.extend([
        "-offset_x".into(),
        t.left.to_string(),
        "-offset_y".into(),
        t.top.to_string(),
        "-video_size".into(),
        format!("{}x{}", t.width & !1, t.height & !1),
    ]);
    input.extend(strings(&["-i", "desktop", "-pix_fmt", "yuv420p"]));
    assemble(input, &x264_codec(s), rate, &["-r"])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn value_of<'a>(args: &'a [String], key: &str) -> &'a str {
        let i = args.iter().position(|a| a == key).expect(key);
        &args[i + 1]
    }

    fn second_monitor() -> CaptureTarget {
        CaptureTarget {
            adapter: 1,
            output: 2,
            amd_adapter: Some(0),
            left: 2560,
            top: -100,
            width: 1921,
            height: 1080,
        }
    }

    #[test]
    fn test_every_backend_captures_only_selected_display() {
        // 回归：gdigrab 抓取整个桌面，扩展模式下主副屏各占一半
        for (name, build) in BACKENDS {
            let args = build(&StreamSettings::default(), &second_monitor());
            if args.iter().any(|a| a == "gdigrab") {
                assert_eq!(value_of(&args, "-offset_x"), "2560");
                assert_eq!(value_of(&args, "-offset_y"), "-100");
                assert_eq!(value_of(&args, "-video_size"), "1920x1080");
            } else {
                assert!(args.iter().any(|a| a == "d3d11va=cap:1"), "{name}");
                assert_eq!(value_of(&args, "-filter_hw_device"), "cap");
                assert!(value_of(&args, "-filter_complex").starts_with("ddagrab=output_idx=2:"));
            }
        }
    }

    #[test]
    fn test_every_backend_declares_frame_rate_to_encoder() {
        // 回归：gdigrab 在 120Hz 下帧率探测出错，x264 误判为百万帧每秒而输出灰屏
        let s = StreamSettings::default();
        let target = second_monitor();
        for (name, build) in BACKENDS {
            let args = build(&s, &target);
            let software = is_software(name);
            let key = if args.iter().any(|a| a == "-r") { "-r" } else { "-fpsmax" };
            assert_eq!(value_of(&args, key), if software { "60" } else { "120" }, "{name}");
            assert_eq!(args.last().unwrap(), "pipe:1");
        }
    }

    #[test]
    fn test_backend_order_starts_with_last_good_and_covers_all() {
        assert_eq!(backend_order(0), vec![0, 1, 2, 3, 4, 5, 6]);
        assert_eq!(backend_order(3), vec![3, 0, 1, 2, 4, 5, 6]);
    }

    #[test]
    fn test_annexb_au_splitter_groups_sps_pps_idr_and_splits_p_frame() {
        let mut splitter = AnnexBAuSplitter::new();
        let mut stream = Vec::new();
        // Frame 1: SPS + PPS + IDR (first_mb=0 => 0x88)
        stream.extend_from_slice(&[0, 0, 0, 1, 0x67, 0x64, 0x00, 0x1F]);
        stream.extend_from_slice(&[0, 0, 0, 1, 0x68, 0xEE, 0x3C, 0x80]);
        stream.extend_from_slice(&[0, 0, 0, 1, 0x65, 0x88, 0x84, 0x21]);
        // Frame 2: P-frame (first_mb=0 => 0x9A)
        stream.extend_from_slice(&[0, 0, 0, 1, 0x41, 0x9A, 0x01, 0x02]);
        // Frame 3: P-frame (triggers flush of Frame 2 once Frame 3 NAL completes)
        stream.extend_from_slice(&[0, 0, 0, 1, 0x41, 0x9A, 0x03, 0x04]);
        // Trailing start code so Frame 3 NAL is complete and flushes Frame 2
        stream.extend_from_slice(&[0, 0, 0, 1, 0x41, 0x9A, 0x05, 0x06]);

        let mut frames = Vec::new();
        splitter.push(&stream, &mut frames);
        assert_eq!(frames.len(), 2);
        assert!(frames[0].1, "第一帧应识别为关键帧 (IDR)");
        assert!(!frames[1].1, "第二帧应识别为普通 P 帧");
    }

    #[test]
    fn test_flv_avc_extractor_emits_single_frame_immediately_with_sps_pps() {
        let mut ext = FlvAvcFrameExtractor::new();
        let mut flv = Vec::new();
        // FLV header (9 bytes) + PreviousTagSize0 (4 bytes)
        flv.extend_from_slice(&[b'F', b'L', b'V', 1, 1, 0, 0, 0, 9, 0, 0, 0, 0]);

        // Tag 1: AVC sequence header with 1 SPS (4B) and 1 PPS (3B)
        let mut seq_body = vec![0x17, 0x00, 0, 0, 0];
        seq_body.extend_from_slice(&[
            1, 0x4D, 0x00, 0x2A, 0xFF, // nalu_len_size = 4
            0xE1, 0x00, 0x04, 0x67, 0x4D, 0x00, 0x2A, // SPS
            0x01, 0x00, 0x03, 0x68, 0xEE, 0x3C, // PPS
        ]);
        push_flv_video_tag(&mut flv, &seq_body);

        // Tag 2: Single IDR frame (no second frame needed to flush!)
        let mut idr_body = vec![0x17, 0x01, 0, 0, 0];
        idr_body.extend_from_slice(&[0, 0, 0, 4, 0x65, 0x88, 0x84, 0x21]);
        push_flv_video_tag(&mut flv, &idr_body);

        let mut frames = Vec::new();
        ext.push(&flv, &mut frames);
        assert_eq!(frames.len(), 1, "单帧到达后应零等待立即输出");
        assert!(frames[0].1);
        assert!(frames[0].0.starts_with(&[0, 0, 0, 1, 0x67]), "关键帧应自动前置 SPS/PPS");
    }

    fn push_flv_video_tag(dst: &mut Vec<u8>, body: &[u8]) {
        let sz = body.len();
        dst.push(0x09);
        dst.push(((sz >> 16) & 0xFF) as u8);
        dst.push(((sz >> 8) & 0xFF) as u8);
        dst.push((sz & 0xFF) as u8);
        dst.extend_from_slice(&[0, 0, 0, 0, 0, 0, 0]);
        dst.extend_from_slice(body);
        let prev = (11 + sz) as u32;
        dst.extend_from_slice(&prev.to_be_bytes());
    }
}

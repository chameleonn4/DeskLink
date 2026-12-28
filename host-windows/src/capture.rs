use bytes::{BufMut, Bytes, BytesMut};
use std::process::Stdio;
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
        (maxrate_kbps / 15).clamp(200, 1200)
    } else {
        (maxrate_kbps / 8).clamp(800, 2500)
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

/// 启动桌面抓屏与低延迟 H.264 硬件编码协程
/// 优先使用 DXGI Desktop Duplication (ddagrab) + NVIDIA NVENC (h264_nvenc)
/// 若环境不支持自动回退到 gdigrab + libx264 ultrafast
/// `only_encoder` 指定时只尝试该编码器（用于无缝切换：新管线启动失败时保留旧管线，而不是回退软编）
pub fn spawn_capture_pipeline(
    ffmpeg_path: String,
    settings: StreamSettings,
    only_encoder: Option<&'static str>,
    frame_tx: mpsc::Sender<EncodedFrame>,
    mut stop_rx: watch::Receiver<bool>,
) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        let backends = [
            ("h264_nvenc_zerocopy", build_nvenc_zerocopy_args(&settings)),
            ("h264_nvenc_fallback", build_nvenc_download_args(&settings)),
            ("libx264_fallback", build_x264_args(&settings)),
        ];

        for (encoder_name, args) in backends {
            if *stop_rx.borrow() {
                break;
            }
            if only_encoder.is_some_and(|only| only != encoder_name) {
                continue;
            }
            info!(
                "启动采集编码管线 [{encoder_name}] display={} fps={} bitrate={}kbps",
                settings.display_id, settings.fps, settings.bitrate_kbps
            );

            let mut cmd = Command::new(&ffmpeg_path);
            cmd.args(&args)
                .stdin(Stdio::null())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .kill_on_drop(true);

            let mut child = match cmd.spawn() {
                Ok(c) => c,
                Err(e) => {
                    warn!("无法启动 FFmpeg ({ffmpeg_path}): {e}");
                    continue;
                }
            };

            let Some(mut stdout) = child.stdout.take() else {
                continue;
            };

            if let Some(stderr) = child.stderr.take() {
                let enc = encoder_name.to_string();
                tokio::spawn(async move {
                    let mut lines = BufReader::new(stderr).lines();
                    while let Ok(Some(line)) = lines.next_line().await {
                        if line.contains("Error")
                            || line.contains("error")
                            || line.contains("Cannot")
                            || line.contains("failed")
                        {
                            warn!("[ffmpeg/{enc}] {line}");
                        }
                    }
                });
            }

            let mut extractor = FlvAvcFrameExtractor::new();
            let mut read_buf = vec![0u8; 64 * 1024];
            let mut out_frames = Vec::with_capacity(8);
            let mut produced_any = false;
            // 若因网络拥塞触发丢帧，跳过后续损坏的 P 帧直到下一个 IDR 关键帧，彻底消除 H.264 拖影花屏
            let mut awaiting_keyframe = false;

            loop {
                tokio::select! {
                    _ = stop_rx.changed() => {
                        if *stop_rx.borrow() {
                            let _ = child.kill().await;
                            return;
                        }
                    }
                    read_res = stdout.read(&mut read_buf) => {
                        match read_res {
                            Ok(0) => {
                                warn!("采集管线 [{encoder_name}] EOF 退出");
                                break;
                            }
                            Ok(n) => {
                                out_frames.clear();
                                extractor.push(&read_buf[..n], &mut out_frames);
                                for (data, is_keyframe) in out_frames.drain(..) {
                                    produced_any = true;
                                    if awaiting_keyframe {
                                        if !is_keyframe {
                                            continue;
                                        }
                                        awaiting_keyframe = false;
                                    }
                                    let frame = EncodedFrame {
                                        data,
                                        is_keyframe,
                                        encoder_name,
                                    };
                                    match frame_tx.try_send(frame) {
                                        Ok(()) => {}
                                        Err(mpsc::error::TrySendError::Full(_)) => {
                                            awaiting_keyframe = true;
                                        }
                                        Err(mpsc::error::TrySendError::Closed(_)) => {
                                            let _ = child.kill().await;
                                            return;
                                        }
                                    }
                                }
                            }
                            Err(e) => {
                                error!("读取采集管线失败: {e}");
                                break;
                            }
                        }
                    }
                }
            }

            let _ = child.kill().await;
            if produced_any {
                // 已正常运行后退出，不再切回软编
                break;
            }
            warn!("采集管线 [{encoder_name}] 未能产出帧，尝试回退方案...");
        }
    })
}

/// 纯 GPU D3D11 显存零拷贝极低延迟管线（无 avio 缓冲、0 帧前瞻、紧凑 VBV + 动态 VBR 防跨网拥塞）
fn build_nvenc_zerocopy_args(s: &StreamSettings) -> Vec<String> {
    let maxrate_kbps = s.bitrate_kbps.clamp(2000, 24000);
    let target_kbps = (maxrate_kbps * 3 / 4).max(1500);
    let bufsize_kbps = vbv_kbits(maxrate_kbps, s.limit_bursts);
    let gop = s.fps.clamp(30, 120).to_string();
    let draw_mouse = if s.draw_mouse { 1 } else { 0 };
    let filter = format!(
        "ddagrab=output_idx={}:framerate={}:draw_mouse={}",
        s.display_id, s.fps, draw_mouse
    );

    // 全档位统一使用最快零延迟 p1 预设（RTX 显卡单帧编码 <1.5ms），配合 FLV 零等待封包输出
    let (preset, cq) = match s.quality_preset.as_str() {
        "sharp_60" | "sharp_text" => ("p1", "20"),
        "ultra_2k_120" => ("p1", "20"),
        "balanced_120" => ("p1", "21"),
        "low_bandwidth" => ("p1", "26"),
        _ => ("p1", "21"),
    };

    vec![
        "-hide_banner".into(),
        "-loglevel".into(),
        "warning".into(),
        "-fflags".into(),
        "+nobuffer".into(),
        "-flags".into(),
        "+low_delay".into(),
        "-filter_complex".into(),
        filter,
        "-c:v".into(),
        "h264_nvenc".into(),
        "-preset".into(),
        preset.into(),
        "-tune".into(),
        "ull".into(),
        "-zerolatency".into(),
        "1".into(),
        "-delay".into(),
        "0".into(),
        "-rc-lookahead".into(),
        "0".into(),
        "-no-scenecut".into(),
        "1".into(),
        "-spatial-aq".into(),
        "0".into(),
        "-temporal-aq".into(),
        "0".into(),
        "-rc".into(),
        "vbr".into(),
        "-cq".into(),
        cq.into(),
        "-b:v".into(),
        format!("{target_kbps}k"),
        "-maxrate".into(),
        format!("{maxrate_kbps}k"),
        "-bufsize".into(),
        format!("{bufsize_kbps}k"),
        "-g".into(),
        gop,
        "-bf".into(),
        "0".into(),
        "-forced-idr".into(),
        "1".into(),
        "-profile:v".into(),
        "main".into(),
        "-level".into(),
        "auto".into(),
        "-flush_packets".into(),
        "1".into(),
        "-f".into(),
        "flv".into(),
        "pipe:1".into(),
    ]
}

/// 兼容回退管线（若多显卡/虚拟屏 D3D11 直通不兼容时经内存 NV12 送入 NVENC）
fn build_nvenc_download_args(s: &StreamSettings) -> Vec<String> {
    let maxrate_kbps = s.bitrate_kbps.clamp(2000, 24000);
    let target_kbps = (maxrate_kbps * 3 / 4).max(1500);
    let bufsize_kbps = vbv_kbits(maxrate_kbps, s.limit_bursts);
    let gop = s.fps.clamp(30, 120).to_string();
    let draw_mouse = if s.draw_mouse { 1 } else { 0 };
    let filter = format!(
        "ddagrab=output_idx={}:framerate={}:draw_mouse={},hwdownload,format=bgra,format=nv12",
        s.display_id, s.fps, draw_mouse
    );

    vec![
        "-hide_banner".into(),
        "-loglevel".into(),
        "warning".into(),
        "-fflags".into(),
        "+nobuffer".into(),
        "-flags".into(),
        "+low_delay".into(),
        "-filter_complex".into(),
        filter,
        "-c:v".into(),
        "h264_nvenc".into(),
        "-preset".into(),
        "p1".into(),
        "-tune".into(),
        "ull".into(),
        "-zerolatency".into(),
        "1".into(),
        "-delay".into(),
        "0".into(),
        "-rc-lookahead".into(),
        "0".into(),
        "-no-scenecut".into(),
        "1".into(),
        "-rc".into(),
        "vbr".into(),
        "-cq".into(),
        "22".into(),
        "-b:v".into(),
        format!("{target_kbps}k"),
        "-maxrate".into(),
        format!("{maxrate_kbps}k"),
        "-bufsize".into(),
        format!("{bufsize_kbps}k"),
        "-g".into(),
        gop,
        "-bf".into(),
        "0".into(),
        "-forced-idr".into(),
        "1".into(),
        "-profile:v".into(),
        "main".into(),
        "-level".into(),
        "auto".into(),
        "-flush_packets".into(),
        "1".into(),
        "-f".into(),
        "flv".into(),
        "pipe:1".into(),
    ]
}

fn build_x264_args(s: &StreamSettings) -> Vec<String> {
    let bitrate = format!("{}k", s.bitrate_kbps.min(6000));
    let bufsize = format!("{}k", (s.bitrate_kbps.min(6000) / 4).max(800));
    let gop = s.fps.clamp(30, 120).to_string();
    vec![
        "-hide_banner".into(),
        "-loglevel".into(),
        "warning".into(),
        "-fflags".into(),
        "+nobuffer".into(),
        "-flags".into(),
        "+low_delay".into(),
        "-f".into(),
        "gdigrab".into(),
        "-framerate".into(),
        s.fps.to_string(),
        "-draw_mouse".into(),
        if s.draw_mouse { "1" } else { "0" }.into(),
        "-i".into(),
        "desktop".into(),
        "-pix_fmt".into(),
        "yuv420p".into(),
        "-c:v".into(),
        "libx264".into(),
        "-preset".into(),
        "ultrafast".into(),
        "-tune".into(),
        "zerolatency".into(),
        "-b:v".into(),
        bitrate.clone(),
        "-maxrate".into(),
        bitrate,
        "-bufsize".into(),
        bufsize,
        "-g".into(),
        gop,
        "-bf".into(),
        "0".into(),
        "-x264-params".into(),
        "repeat-headers=1".into(),
        "-flush_packets".into(),
        "1".into(),
        "-f".into(),
        "flv".into(),
        "pipe:1".into(),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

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

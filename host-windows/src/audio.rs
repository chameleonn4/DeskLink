use bytes::{Bytes, BytesMut};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::process::Command;
use tokio::sync::{mpsc, watch};
use tracing::{debug, info, warn};

/// 从 FFmpeg 输出的 Ogg/Opus 流中零延迟解析出每一个裸 20ms Opus 数据包
pub struct OggOpusExtractor {
    buf: Vec<u8>,
    packet_buf: BytesMut,
    skipped_headers: usize,
}

impl OggOpusExtractor {
    pub fn new() -> Self {
        Self {
            buf: Vec::with_capacity(64 * 1024),
            packet_buf: BytesMut::with_capacity(4096),
            skipped_headers: 0,
        }
    }

    pub fn push(&mut self, chunk: &[u8], out: &mut Vec<Bytes>) {
        self.buf.extend_from_slice(chunk);

        loop {
            // 查找 "OggS" 魔数
            let Some(pos) = self.buf.windows(4).position(|w| w == b"OggS") else {
                if self.buf.len() > 3 {
                    let keep = self.buf.len() - 3;
                    self.buf.drain(..keep);
                }
                return;
            };
            if pos > 0 {
                self.buf.drain(..pos);
            }
            if self.buf.len() < 27 {
                return;
            }
            let num_segments = self.buf[26] as usize;
            let header_len = 27 + num_segments;
            if self.buf.len() < header_len {
                return;
            }
            let body_len: usize = self.buf[27..header_len].iter().map(|&b| b as usize).sum();
            let page_len = header_len + body_len;
            if self.buf.len() < page_len {
                return;
            }

            let mut offset = header_len;
            for seg_idx in 0..num_segments {
                let seg_len = self.buf[27 + seg_idx] as usize;
                self.packet_buf
                    .extend_from_slice(&self.buf[offset..offset + seg_len]);
                offset += seg_len;

                // Ogg 规范：小于 255 字节的段表示当前 Packet 结束
                if seg_len < 255 {
                    let pkt = self.packet_buf.split().freeze();
                    if self.skipped_headers < 2
                        && (pkt.starts_with(b"OpusHead") || pkt.starts_with(b"OpusTags"))
                    {
                        self.skipped_headers += 1;
                    } else if !pkt.is_empty() {
                        out.push(pkt);
                    }
                }
            }

            self.buf.drain(..page_len);
        }
    }
}

/// 启动 Windows WASAPI Loopback 桌面系统音频捕获 + Opus 48kHz 低延迟编码管线
pub fn spawn_audio_pipeline(
    ffmpeg_path: String,
    audio_enabled: Arc<AtomicBool>,
    packet_tx: mpsc::Sender<Bytes>,
    mut stop_rx: watch::Receiver<bool>,
) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        let (pcm_tx, mut pcm_rx) = mpsc::channel::<Vec<u8>>(32);
        let (fmt_tx, fmt_rx) = tokio::sync::oneshot::channel::<Result<(u32, u16), String>>();

        let cap_stop = stop_rx.clone();
        let enabled_for_cap = Arc::clone(&audio_enabled);
        std::thread::Builder::new()
            .name("desklink-wasapi".into())
            .spawn(move || {
                run_wasapi_loopback_thread(pcm_tx, fmt_tx, enabled_for_cap, cap_stop);
            })
            .ok();

        let (sample_rate, channels) = match fmt_rx.await {
            Ok(Ok(fmt)) => fmt,
            Ok(Err(e)) => {
                warn!("WASAPI 系统音频初始化失败（将仅传输视频）: {e}");
                return;
            }
            Err(_) => {
                warn!("WASAPI 采集线程异常退出");
                return;
            }
        };

        info!(
            "WASAPI Loopback 音频采集已启动: {}Hz {}ch -> Opus 48kHz 128kbps",
            sample_rate, channels
        );

        let mut cmd = Command::new(&ffmpeg_path);
        cmd.args([
            "-hide_banner",
            "-loglevel",
            "error",
            "-f",
            "s16le",
            "-ar",
            &sample_rate.to_string(),
            "-ac",
            &channels.to_string(),
            "-i",
            "pipe:0",
            "-c:a",
            "libopus",
            "-b:a",
            "128k",
            "-ar",
            "48000",
            "-ac",
            "2",
            "-frame_duration",
            "20",
            "-application",
            "lowdelay",
            "-page_duration",
            "20000",
            "-flush_packets",
            "1",
            "-f",
            "ogg",
            "pipe:1",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true);

        let mut child = match cmd.spawn() {
            Ok(c) => c,
            Err(e) => {
                warn!("无法启动 Opus 音频编码进程: {e}");
                return;
            }
        };

        let Some(mut stdin) = child.stdin.take() else {
            return;
        };
        let Some(mut stdout) = child.stdout.take() else {
            return;
        };

        let mut stop_writer = stop_rx.clone();
        let writer = tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = stop_writer.changed() => {
                        if *stop_writer.borrow() { break; }
                    }
                    maybe_pcm = pcm_rx.recv() => {
                        let Some(pcm) = maybe_pcm else { break; };
                        if stdin.write_all(&pcm).await.is_err() {
                            break;
                        }
                    }
                }
            }
        });

        let mut extractor = OggOpusExtractor::new();
        let mut read_buf = vec![0u8; 8192];
        let mut packets = Vec::with_capacity(8);

        loop {
            tokio::select! {
                _ = stop_rx.changed() => {
                    if *stop_rx.borrow() {
                        break;
                    }
                }
                res = stdout.read(&mut read_buf) => {
                    match res {
                        Ok(0) => {
                            debug!("Opus 音频编码管线结束");
                            break;
                        }
                        Ok(n) => {
                            packets.clear();
                            extractor.push(&read_buf[..n], &mut packets);
                            for pkt in packets.drain(..) {
                                if packet_tx.try_send(pkt).is_err() && packet_tx.is_closed() {
                                    break;
                                }
                            }
                        }
                        Err(_) => break,
                    }
                }
            }
        }

        writer.abort();
        let _ = child.kill().await;
    })
}

#[cfg(windows)]
fn run_wasapi_loopback_thread(
    pcm_tx: mpsc::Sender<Vec<u8>>,
    fmt_tx: tokio::sync::oneshot::Sender<Result<(u32, u16), String>>,
    audio_enabled: Arc<AtomicBool>,
    stop_rx: watch::Receiver<bool>,
) {
    use std::time::{Duration, Instant};
    use windows::Win32::Media::Audio::{
        eConsole, eRender, IAudioCaptureClient, IAudioClient, IMMDeviceEnumerator,
        MMDeviceEnumerator, AUDCLNT_BUFFERFLAGS_SILENT, AUDCLNT_SHAREMODE_SHARED,
        AUDCLNT_STREAMFLAGS_LOOPBACK, WAVEFORMATEX, WAVEFORMATEXTENSIBLE,
    };
    use windows::Win32::System::Com::{
        CoCreateInstance, CoInitializeEx, CoTaskMemFree, CoUninitialize, CLSCTX_ALL,
        COINIT_MULTITHREADED,
    };

    const WAVE_FORMAT_PCM_TAG: u16 = 1;
    const WAVE_FORMAT_IEEE_FLOAT_TAG: u16 = 3;
    const WAVE_FORMAT_EXTENSIBLE_TAG: u16 = 0xFFFE;
    // KSDATAFORMAT_SUBTYPE_IEEE_FLOAT = {00000003-0000-0010-8000-00aa00389b71}
    const IEEE_FLOAT_SUBTYPE_DATA1: u32 = 0x0000_0003;

    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let mut fmt_tx = Some(fmt_tx);

        let result: Result<(), String> = (|| {
            let enumerator: IMMDeviceEnumerator =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
                    .map_err(|e| format!("CoCreateInstance(MMDeviceEnumerator) 失败: {e}"))?;
            let device = enumerator
                .GetDefaultAudioEndpoint(eRender, eConsole)
                .map_err(|e| format!("未找到默认播放设备: {e}"))?;
            let audio_client: IAudioClient = device
                .Activate(CLSCTX_ALL, None)
                .map_err(|e| format!("激活 IAudioClient 失败: {e}"))?;

            let mix_fmt_ptr = audio_client
                .GetMixFormat()
                .map_err(|e| format!("GetMixFormat 失败: {e}"))?;
            let wf: WAVEFORMATEX = *mix_fmt_ptr;
            let sample_rate = wf.nSamplesPerSec;
            let channels = wf.nChannels;
            let bits_per_sample = wf.wBitsPerSample;

            let is_float = if wf.wFormatTag == WAVE_FORMAT_IEEE_FLOAT_TAG {
                true
            } else if wf.wFormatTag == WAVE_FORMAT_EXTENSIBLE_TAG {
                let ext = *(mix_fmt_ptr as *const WAVEFORMATEXTENSIBLE);
                ext.SubFormat.data1 == IEEE_FLOAT_SUBTYPE_DATA1
            } else {
                wf.wFormatTag != WAVE_FORMAT_PCM_TAG && bits_per_sample == 32
            };

            // 20ms 缓冲周期 (100ns 单位: 200_000 = 20ms)
            audio_client
                .Initialize(
                    AUDCLNT_SHAREMODE_SHARED,
                    AUDCLNT_STREAMFLAGS_LOOPBACK,
                    200_000,
                    0,
                    mix_fmt_ptr,
                    None,
                )
                .map_err(|e| format!("IAudioClient::Initialize(LOOPBACK) 失败: {e}"))?;

            CoTaskMemFree(Some(mix_fmt_ptr as *const _));

            let capture_client: IAudioCaptureClient = audio_client
                .GetService()
                .map_err(|e| format!("获取 IAudioCaptureClient 失败: {e}"))?;

            audio_client
                .Start()
                .map_err(|e| format!("IAudioClient::Start 失败: {e}"))?;

            if let Some(tx) = fmt_tx.take() {
                let _ = tx.send(Ok((sample_rate, channels)));
            }

            let silence_20ms_bytes = (sample_rate as usize / 50) * (channels as usize) * 2;
            let silence_chunk = vec![0u8; silence_20ms_bytes.max(64)];
            let mut last_sent = Instant::now();

            while !*stop_rx.borrow() {
                let mut got_packet = false;
                loop {
                    let pkt_frames = match capture_client.GetNextPacketSize() {
                        Ok(n) => n,
                        Err(_) => break,
                    };
                    if pkt_frames == 0 {
                        break;
                    }

                    let mut data_ptr: *mut u8 = std::ptr::null_mut();
                    let mut num_frames: u32 = 0;
                    let mut flags: u32 = 0;
                    if capture_client
                        .GetBuffer(&mut data_ptr, &mut num_frames, &mut flags, None, None)
                        .is_err()
                    {
                        break;
                    }

                    let sample_count = (num_frames as usize) * (channels as usize);
                    let mut out_s16 = Vec::with_capacity(sample_count * 2);

                    let muted = !audio_enabled.load(Ordering::Relaxed)
                        || (flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32) != 0
                        || data_ptr.is_null();

                    if muted {
                        out_s16.resize(sample_count * 2, 0u8);
                    } else if is_float && bits_per_sample == 32 {
                        let floats = std::slice::from_raw_parts(data_ptr as *const f32, sample_count);
                        for &f in floats {
                            let s = (f.clamp(-1.0, 1.0) * 32767.0) as i16;
                            out_s16.extend_from_slice(&s.to_le_bytes());
                        }
                    } else if bits_per_sample == 16 {
                        let raw = std::slice::from_raw_parts(data_ptr, sample_count * 2);
                        out_s16.extend_from_slice(raw);
                    } else {
                        out_s16.resize(sample_count * 2, 0u8);
                    }

                    let _ = capture_client.ReleaseBuffer(num_frames);
                    got_packet = true;
                    last_sent = Instant::now();

                    if pcm_tx.try_send(out_s16).is_err() && pcm_tx.is_closed() {
                        let _ = audio_client.Stop();
                        return Ok(());
                    }
                }

                // 无声音播放时持续补发静音帧保持 Opus/WebRTC 音频时钟连续
                if !got_packet && last_sent.elapsed() >= Duration::from_millis(20) {
                    last_sent = Instant::now();
                    if pcm_tx.try_send(silence_chunk.clone()).is_err() && pcm_tx.is_closed() {
                        break;
                    }
                }

                std::thread::sleep(Duration::from_millis(5));
            }

            let _ = audio_client.Stop();
            Ok(())
        })();

        if let Err(e) = result {
            if let Some(tx) = fmt_tx.take() {
                let _ = tx.send(Err(e));
            }
        }

        CoUninitialize();
    }
}

#[cfg(not(windows))]
fn run_wasapi_loopback_thread(
    _pcm_tx: mpsc::Sender<Vec<u8>>,
    fmt_tx: tokio::sync::oneshot::Sender<Result<(u32, u16), String>>,
    _audio_enabled: Arc<AtomicBool>,
    _stop_rx: watch::Receiver<bool>,
) {
    let _ = fmt_tx.send(Err("非 Windows 平台不支持 WASAPI".into()));
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_ogg_page(payload: &[u8]) -> Vec<u8> {
        let mut page = Vec::new();
        page.extend_from_slice(b"OggS");
        page.extend_from_slice(&[0u8; 22]); // version..checksum
        page.push(1); // 1 segment
        page.push(payload.len() as u8);
        page.extend_from_slice(payload);
        page
    }

    #[test]
    fn test_ogg_opus_extractor_skips_headers_and_emits_packets() {
        let mut ext = OggOpusExtractor::new();
        let mut stream = Vec::new();
        stream.extend_from_slice(&make_ogg_page(b"OpusHead\x01\x02"));
        stream.extend_from_slice(&make_ogg_page(b"OpusTags\x00\x00"));
        stream.extend_from_slice(&make_ogg_page(b"\xFC\x01\x02\x03"));
        stream.extend_from_slice(&make_ogg_page(b"\xFC\x04\x05\x06"));

        let mut packets = Vec::new();
        ext.push(&stream, &mut packets);
        assert_eq!(packets.len(), 2);
        assert_eq!(&packets[0][..], b"\xFC\x01\x02\x03");
        assert_eq!(&packets[1][..], b"\xFC\x04\x05\x06");
    }
}

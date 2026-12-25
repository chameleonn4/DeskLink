mod audio;
mod capture;
mod clipboard;
mod config;
mod display;
mod file_transfer;
mod input;
mod rtc;
mod signaling;

use anyhow::Result;
use clap::Parser;
use config::{collect_local_interfaces, HostConfig};
use display::enumerate_displays;
use std::path::PathBuf;
use std::sync::Arc;
use tracing::info;

#[derive(Debug, Parser)]
#[command(name = "desklink-host", about = "DeskLink Windows 远程控制被控端")]
struct Cli {
    /// 配置文件路径
    #[arg(long, default_value = "config.local.json")]
    config: PathBuf,

    /// 覆盖访问密码
    #[arg(long, env = "DESKLINK_ACCESS_CODE")]
    access_code: Option<String>,

    /// 公网信令服务器地址（例如 wss://signal.example.com/ws 或 ws://127.0.0.1:19821/ws）
    #[arg(long, env = "DESKLINK_RELAY_URL")]
    relay_url: Option<String>,

    /// 覆盖直连监听地址
    #[arg(long, env = "DESKLINK_LISTEN")]
    listen: Option<String>,
}

#[cfg(windows)]
fn enable_per_monitor_dpi_awareness() {
    use windows::Win32::UI::HiDpi::{
        SetProcessDpiAwarenessContext, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
    };
    unsafe {
        let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    #[cfg(windows)]
    enable_per_monitor_dpi_awareness();

    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "desklink_host=info,webrtc=warn".into()),
        )
        .init();

    let cli = Cli::parse();
    let mut cfg = HostConfig::load_or_create(&cli.config)?;

    if let Some(code) = cli.access_code {
        cfg.access_code = code;
    }
    if let Some(relay) = cli.relay_url {
        cfg.relay_url_override(relay);
    }
    if let Some(listen) = cli.listen {
        cfg.direct_listen_addr = listen;
    }

    let displays = enumerate_displays();
    let local_ifaces = collect_local_interfaces();
    let port = cfg
        .direct_listen_addr
        .rsplit(':')
        .next()
        .unwrap_or("19820");

    println!("============================================================");
    println!("  DeskLink Windows Host v0.2.0 (2K 120Hz + 音频 + 剪贴板 + 文件)");
    println!("------------------------------------------------------------");
    println!("  设备 ID      : {}", cfg.device_id);
    println!("  设备名称     : {}", cfg.device_name);
    println!("  访问密码     : {}", cfg.access_code);
    println!("  检测到显示器 :");
    for d in &displays {
        println!(
            "    [{}] {} - {}x{} (坐标 {},{})",
            d.id, d.name, d.width, d.height, d.left, d.top
        );
    }
    println!("  推荐直连地址 :");
    if local_ifaces.is_empty() {
        println!("    [本机回环] ws://127.0.0.1:{port}/ws");
    } else {
        for iface in &local_ifaces {
            println!(
                "    [{} · {}] ws://{}:{port}/ws",
                iface.kind, iface.name, iface.ip
            );
        }
    }
    if let Some(ref relay) = cfg.relay_signaling_url {
        println!("  公网信令地址 : {relay}");
    }
    println!("============================================================");

    let shared_cfg = Arc::new(cfg);

    if let Some(relay_url) = shared_cfg.relay_signaling_url.clone() {
        let cfg_relay = Arc::clone(&shared_cfg);
        tokio::spawn(async move {
            signaling::run_relay_signaling_client(cfg_relay, relay_url).await;
        });
    }

    info!("按 Ctrl+C 退出 DeskLink Host");
    signaling::run_direct_signaling_server(shared_cfg).await
}

trait RelayOverrideExt {
    fn relay_url_override(&mut self, url: String);
}

impl RelayOverrideExt for HostConfig {
    fn relay_url_override(&mut self, url: String) {
        self.relay_signaling_url = if url.trim().is_empty() {
            None
        } else {
            Some(url)
        };
    }
}

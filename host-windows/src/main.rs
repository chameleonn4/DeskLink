mod audio;
mod autostart;
mod capture;
mod clipboard;
mod config;
mod discovery;
mod display;
mod display_control;
mod file_transfer;
mod input;
mod privacy;
mod rate_control;
mod retransmit;
mod rtc;
mod signaling;

use anyhow::Result;
use clap::Parser;
use config::{collect_local_interfaces, derive_account_secret_hash, HostConfig};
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

    /// 可选开机自启管理（status | user | elevated | disable），设置后立即退出
    #[arg(long)]
    autostart: Option<String>,

    /// 绑定账号名（用于同账号自动发现与免密直连）
    #[arg(long, env = "DESKLINK_ACCOUNT")]
    account: Option<String>,

    /// 绑定账号密码（本地单向哈希派生，不明文持久化）
    #[arg(long, env = "DESKLINK_ACCOUNT_PASSWORD")]
    account_password: Option<String>,

    /// 账号服务颁发的登录 Token（用于跨外网账号设备目录上线）
    #[arg(long, env = "DESKLINK_ACCOUNT_TOKEN")]
    account_token: Option<String>,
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

    if let Some(ref mode_str) = cli.autostart {
        if mode_str == "status" {
            println!("当前开机自启模式: {}", autostart::query_autostart_mode().as_str());
            return Ok(());
        }
        let mode = match mode_str.as_str() {
            "user" => autostart::AutoStartMode::User,
            "elevated" => autostart::AutoStartMode::Elevated,
            "disable" | "disabled" => autostart::AutoStartMode::Disabled,
            other => {
                anyhow::bail!("无效的 --autostart 参数: {other}（可选: status | user | elevated | disable）");
            }
        };
        let exe = std::env::current_exe()?.to_string_lossy().to_string();
        let tr = format!("\"{exe}\" --config \"{}\"", cli.config.display());
        match autostart::configure_autostart(mode, &tr) {
            Ok(msg) => println!("{msg}"),
            Err(e) => anyhow::bail!(e),
        }
        return Ok(());
    }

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
    if let Some(acct) = cli.account {
        if !acct.trim().is_empty() {
            cfg.account_name = Some(acct.trim().to_string());
        }
    }
    if let (Some(ref acct), Some(ref pwd)) = (&cfg.account_name, &cli.account_password) {
        cfg.account_secret_hash = Some(derive_account_secret_hash(acct, pwd));
    }
    if let Some(token) = cli.account_token {
        if !token.trim().is_empty() {
            cfg.account_token = Some(token.trim().to_string());
        }
    }
    // 尝试读取客户端同步的本机账号文件 (%APPDATA%\DeskLink\account_sync.json)
    apply_synced_account_if_present(&mut cfg);

    let displays = enumerate_displays();
    let local_ifaces = collect_local_interfaces();
    let port = cfg
        .direct_listen_addr
        .rsplit(':')
        .next()
        .unwrap_or("19820");

    println!("============================================================");
    println!("  DeskLink Windows Host v0.3.0 (2K 120Hz · 音频 · 文件 · 隐私屏保)");
    println!("------------------------------------------------------------");
    println!("  设备 ID      : {}", cfg.device_id);
    println!("  设备名称     : {}", cfg.device_name);
    if let Some(ref acct) = cfg.account_name {
        println!("  登录账号     : {acct} (同账号免密自动发现已开启)");
    }
    println!("  访问密码     : {}", cfg.access_code);
    println!("  开机自启     : {} (可选，默认关闭)", autostart::query_autostart_mode().as_str());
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

    // 启动局域网 UDP 19822 自动发现广播（同 Wi-Fi 下免填 IP 秒发现）
    {
        let cfg_lan = Arc::clone(&shared_cfg);
        tokio::spawn(async move {
            discovery::run_lan_discovery_beacon(cfg_lan).await;
        });
    }

    if let Some(relay_url) = shared_cfg.relay_signaling_url.clone() {
        let cfg_relay = Arc::clone(&shared_cfg);
        tokio::spawn(async move {
            signaling::run_relay_signaling_client(cfg_relay, relay_url).await;
        });
    }

    info!("按 Ctrl+C 退出 DeskLink Host");
    signaling::run_direct_signaling_server(shared_cfg).await
}

fn apply_synced_account_if_present(cfg: &mut HostConfig) {
    let Ok(appdata) = std::env::var("APPDATA") else {
        return;
    };
    let sync_path = PathBuf::from(appdata).join("DeskLink").join("account_sync.json");
    let Ok(raw) = std::fs::read_to_string(sync_path) else {
        return;
    };
    let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) else {
        return;
    };
    if cfg.account_name.is_none() {
        if let Some(u) = val.get("username").and_then(|v| v.as_str()) {
            if !u.trim().is_empty() {
                cfg.account_name = Some(u.trim().to_string());
            }
        }
    }
    if cfg.account_secret_hash.is_none() {
        if let Some(h) = val.get("accountSecretHash").and_then(|v| v.as_str()) {
            if !h.trim().is_empty() {
                cfg.account_secret_hash = Some(h.trim().to_string());
            }
        }
    }
    if cfg.account_token.is_none() {
        if let Some(t) = val.get("token").and_then(|v| v.as_str()) {
            if !t.trim().is_empty() {
                cfg.account_token = Some(t.trim().to_string());
            }
        }
    }
    if cfg.relay_signaling_url.is_none() {
        if let Some(u) = val.get("serverWsUrl").and_then(|v| v.as_str()) {
            if !u.trim().is_empty() {
                cfg.relay_signaling_url = Some(u.trim().to_string());
            }
        }
    }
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

use crate::config::{collect_local_interfaces, collect_mesh_ipv4s, HostConfig};
use crate::display::enumerate_displays;
use serde_json::json;
use std::sync::Arc;
use std::time::Duration;
use tokio::net::UdpSocket;
use tracing::{debug, info, warn};

pub const LAN_DISCOVERY_PORT: u16 = 19822;

/// 局域网零服务器自动发现广播协程
/// 每 2 秒向局域网广播本台式机在线信标（携带脱敏 accountTag），供同账号设备自动发现免填 IP
pub async fn run_lan_discovery_beacon(config: Arc<HostConfig>) {
    let socket = match UdpSocket::bind("0.0.0.0:0").await {
        Ok(s) => s,
        Err(e) => {
            warn!("无法启动局域网自动发现广播: {e}");
            return;
        }
    };
    if let Err(e) = socket.set_broadcast(true) {
        warn!("无法开启 UDP 广播权限: {e}");
        return;
    }

    let direct_port: u16 = config
        .direct_listen_addr
        .rsplit(':')
        .next()
        .and_then(|p| p.parse().ok())
        .unwrap_or(19820);

    info!("局域网自动发现信标已开启 (UDP 广播端口 {LAN_DISCOVERY_PORT})");

    let broadcast_target = format!("255.255.255.255:{LAN_DISCOVERY_PORT}");
    let mut interval = tokio::time::interval(Duration::from_secs(2));

    loop {
        interval.tick().await;
        let ifaces = collect_local_interfaces();
        let Some(primary_ip) = ifaces.first().map(|i| i.ip.clone()) else {
            continue;
        };
        let displays = enumerate_displays();
        let (w, h) = displays
            .first()
            .map(|d| (d.width, d.height))
            .unwrap_or((2560, 1440));

        let mesh_ips = collect_mesh_ipv4s();
        let beacon = json!({
            "t": "desklink_lan_beacon",
            "deviceId": config.device_id,
            "deviceName": config.device_name,
            "category": "computer",
            "platform": "windows",
            "accountTag": config.account_tag().unwrap_or_default(),
            "ip": primary_ip,
            "meshIps": mesh_ips,
            "port": direct_port,
            "width": w,
            "height": h,
            "maxFps": config.default_fps,
        });

        let payload = beacon.to_string();
        if let Err(e) = socket.send_to(payload.as_bytes(), &broadcast_target).await {
            debug!("发送局域网发现广播失败: {e}");
        }
    }
}

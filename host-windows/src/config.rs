use anyhow::Result;
use hmac::{Hmac, Mac};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::path::Path;

type HmacSha256 = Hmac<Sha256>;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IceServerConfig {
    pub urls: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub username: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub credential: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HostConfig {
    pub device_id: String,
    pub device_name: String,
    pub access_code: String,
    pub auth_salt: String,
    pub direct_listen_addr: String,
    pub relay_signaling_url: Option<String>,
    #[serde(default)]
    pub account_name: Option<String>,
    #[serde(default)]
    pub account_token: Option<String>,
    #[serde(default)]
    pub account_secret_hash: Option<String>,
    pub ffmpeg_path: String,
    pub default_fps: u32,
    pub default_bitrate_kbps: u32,
    pub ice_servers: Vec<IceServerConfig>,
}

impl HostConfig {
    pub fn load_or_create(path: &Path) -> Result<Self> {
        if path.exists() {
            let content = std::fs::read_to_string(path)?;
            let cfg: HostConfig = serde_json::from_str(&content)?;
            return Ok(cfg);
        }

        let mut salt_bytes = [0u8; 16];
        rand::thread_rng().fill_bytes(&mut salt_bytes);
        let auth_salt = hex::encode(salt_bytes);

        let mut code_bytes = [0u8; 4];
        rand::thread_rng().fill_bytes(&mut code_bytes);
        let num = u32::from_be_bytes(code_bytes) % 900_000 + 100_000;
        let access_code = format!("DL-{num}");

        let host_name = std::env::var("COMPUTERNAME").unwrap_or_else(|_| "Windows-Desktop".into());
        let device_id = host_name
            .to_lowercase()
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
            .collect::<String>();

        let exe_dir = std::env::current_exe()
            .ok()
            .and_then(|p| p.parent().map(|d| d.to_path_buf()));
        let ffmpeg_path = exe_dir
            .as_ref()
            .and_then(|dir| {
                let direct = dir.join("ffmpeg.exe");
                if direct.exists() {
                    return Some(direct.to_string_lossy().to_string());
                }
                let nested = dir.join("ffmpeg").join("bin").join("ffmpeg.exe");
                if nested.exists() {
                    return Some(nested.to_string_lossy().to_string());
                }
                None
            })
            .unwrap_or_else(|| {
                if Path::new(r"D:\DevTools\ffmpeg\bin\ffmpeg.exe").exists() {
                    r"D:\DevTools\ffmpeg\bin\ffmpeg.exe".to_string()
                } else {
                    "ffmpeg".to_string()
                }
            });

        let cfg = HostConfig {
            device_id,
            device_name: host_name,
            access_code,
            auth_salt,
            direct_listen_addr: "0.0.0.0:19820".to_string(),
            relay_signaling_url: None,
            account_name: None,
            account_token: None,
            account_secret_hash: None,
            ffmpeg_path,
            default_fps: 120,
            default_bitrate_kbps: 24000,
            ice_servers: vec![
                IceServerConfig {
                    urls: vec!["stun:stun.l.google.com:19302".to_string()],
                    username: None,
                    credential: None,
                },
                IceServerConfig {
                    urls: vec!["stun:stun.miwifi.com:3478".to_string()],
                    username: None,
                    credential: None,
                },
            ],
        };

        let json = serde_json::to_string_pretty(&cfg)?;
        std::fs::write(path, json)?;
        Ok(cfg)
    }

    /// authVerifier = sha256(authSalt + ":" + accessCode)
    pub fn auth_verifier_hex(&self) -> String {
        let mut hasher = Sha256::new();
        hasher.update(format!("{}:{}", self.auth_salt, self.access_code).as_bytes());
        hex::encode(hasher.finalize())
    }

    /// 验证客户端回传的 HMAC-SHA256 证明（支持一次性访问码 或 同账号免密派生密钥）
    pub fn verify_proof(&self, nonce_hex: &str, proof_hex: &str) -> bool {
        if verify_hmac_hex(&self.auth_verifier_hex(), nonce_hex, proof_hex) {
            return true;
        }
        if let Some(ref acct_hash) = self.account_secret_hash {
            if verify_hmac_hex(acct_hash, nonce_hex, proof_hex) {
                return true;
            }
        }
        false
    }

    /// 计算用于局域网 UDP 发现匹配的脱敏账号标签 (不暴露明文账号名)
    pub fn account_tag(&self) -> Option<String> {
        let name = self.account_name.as_deref()?.trim().to_lowercase();
        if name.is_empty() {
            return None;
        }
        let mut h = Sha256::new();
        h.update(format!("desklink-tag:{name}").as_bytes());
        let full = hex::encode(h.finalize());
        Some(full[..16].to_string())
    }
}

pub fn derive_account_secret_hash(account_name: &str, password: &str) -> String {
    let mut h = Sha256::new();
    h.update(format!("desklink-acct:{}:{}", account_name.trim().to_lowercase(), password).as_bytes());
    hex::encode(h.finalize())
}

fn verify_hmac_hex(key_hex: &str, nonce_hex: &str, proof_hex: &str) -> bool {
    let Ok(key_bytes) = hex::decode(key_hex) else {
        return false;
    };
    let Ok(provided_bytes) = hex::decode(proof_hex) else {
        return false;
    };
    let Ok(mut mac) = HmacSha256::new_from_slice(&key_bytes) else {
        return false;
    };
    mac.update(nonce_hex.as_bytes());
    mac.verify_slice(&provided_bytes).is_ok()
}

#[derive(Debug, Clone)]
pub struct LocalInterfaceIp {
    pub name: String,
    pub ip: String,
    pub kind: &'static str,
    pub priority: u8,
}

/// 智能筛选局域网与异地组网网卡（自动过滤代理 TUN 198.18.x.x 及 WSL / Hyper-V 虚拟网段）
pub fn collect_local_interfaces() -> Vec<LocalInterfaceIp> {
    let mut preferred = Vec::new();
    let mut fallback = Vec::new();

    if let Ok(ifaces) = local_ip_address::list_afinet_netifas() {
        for (name, ip) in ifaces {
            let std::net::IpAddr::V4(v4) = ip else {
                continue;
            };
            if v4.is_loopback() || v4.is_link_local() {
                continue;
            }
            let octets = v4.octets();
            let lower = name.to_lowercase();
            let ip_str = v4.to_string();

            // 优先识别 Tailscale / EasyTier / ZeroTier / WireGuard 异地组网网卡，避免被下方 TUN 规则误伤
            let is_mesh_vpn = (octets[0] == 100 && octets[1] >= 64 && octets[1] <= 127)
                || lower.contains("tailscale")
                || lower.contains("zerotier")
                || lower.contains("easytier")
                || lower.contains("wireguard")
                || lower.starts_with("et_");

            // 过滤代理 Fake-IP (198.18.0.0/15) 与代理 TUN 网卡
            let is_proxy_tun = !is_mesh_vpn
                && ((octets[0] == 198 && (octets[1] == 18 || octets[1] == 19))
                    || lower.contains("tun")
                    || lower.contains("clash")
                    || lower.contains("mihomo")
                    || lower.contains("meta"));

            // 过滤 WSL / Hyper-V / Docker / VMware 本地虚拟交换机
            let is_vm_vswitch = !is_mesh_vpn
                && (lower.contains("vethernet")
                    || lower.contains("wsl")
                    || lower.contains("hyper-v")
                    || lower.contains("vmware")
                    || lower.contains("virtualbox")
                    || lower.contains("docker"));

            if is_proxy_tun || is_vm_vswitch {
                fallback.push(LocalInterfaceIp {
                    name,
                    ip: ip_str,
                    kind: "虚拟/代理",
                    priority: 9,
                });
                continue;
            }

            let (kind, priority) = if is_mesh_vpn {
                ("异地组网", 1)
            } else {
                ("局域网推荐", 0)
            };

            if !preferred.iter().any(|x: &LocalInterfaceIp| x.ip == ip_str) {
                preferred.push(LocalInterfaceIp {
                    name,
                    ip: ip_str,
                    kind,
                    priority,
                });
            }
        }
    }

    preferred.sort_by_key(|x| (x.priority, x.name.clone()));
    if preferred.is_empty() {
        return fallback;
    }
    preferred
}

pub fn collect_mesh_ipv4s() -> Vec<String> {
    collect_local_interfaces()
        .into_iter()
        .filter(|x| x.kind == "异地组网")
        .map(|x| x.ip)
        .collect()
}

pub fn collect_local_ipv4s() -> Vec<String> {
    collect_local_interfaces()
        .into_iter()
        .map(|x| x.ip)
        .collect()
}

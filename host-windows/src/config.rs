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

        let ffmpeg_path = if Path::new(r"D:\DevTools\ffmpeg\bin\ffmpeg.exe").exists() {
            r"D:\DevTools\ffmpeg\bin\ffmpeg.exe".to_string()
        } else {
            "ffmpeg".to_string()
        };

        let cfg = HostConfig {
            device_id,
            device_name: host_name,
            access_code,
            auth_salt,
            direct_listen_addr: "0.0.0.0:19820".to_string(),
            relay_signaling_url: None,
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

    /// 验证客户端回传的 HMAC-SHA256 证明
    pub fn verify_proof(&self, nonce_hex: &str, proof_hex: &str) -> bool {
        let Ok(key_bytes) = hex::decode(self.auth_verifier_hex()) else {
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
}

pub fn collect_local_ipv4s() -> Vec<String> {
    let mut ips = Vec::new();
    if let Ok(ifaces) = local_ip_address::list_afinet_netifas() {
        for (_name, ip) in ifaces {
            if let std::net::IpAddr::V4(v4) = ip {
                if !v4.is_loopback() && !v4.is_link_local() {
                    let s = v4.to_string();
                    if !ips.contains(&s) {
                        ips.push(s);
                    }
                }
            }
        }
    }
    ips
}

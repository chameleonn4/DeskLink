use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::UNIX_EPOCH;
use tokio::fs::{self, File};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::Mutex;
use tracing::{info, warn};
use webrtc::data_channel::RTCDataChannel;

const CHUNK_SIZE: usize = 32 * 1024;
const MAX_DC_BUFFERED_BYTES: usize = 512 * 1024;

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FsEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub size: u64,
    pub modified_ms: u64,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "t", rename_all = "snake_case")]
enum FsMessage {
    FsListReq {
        #[serde(rename = "reqId")]
        req_id: String,
        path: String,
    },
    FsDownloadReq {
        #[serde(rename = "transferId")]
        transfer_id: String,
        path: String,
    },
    FsUploadStart {
        #[serde(rename = "transferId")]
        transfer_id: String,
        #[serde(rename = "destDir")]
        dest_dir: String,
        name: String,
        #[allow(dead_code)]
        size: u64,
    },
    FsChunk {
        #[serde(rename = "transferId")]
        transfer_id: String,
        #[allow(dead_code)]
        offset: u64,
        data: String,
    },
    FsUploadEnd {
        #[serde(rename = "transferId")]
        transfer_id: String,
    },
}

struct ActiveUpload {
    file: File,
    saved_path: PathBuf,
}

pub struct FileTransferManager {
    uploads: Mutex<HashMap<String, ActiveUpload>>,
}

impl FileTransferManager {
    pub fn new() -> Self {
        Self {
            uploads: Mutex::new(HashMap::new()),
        }
    }

    pub async fn handle_message(self: &Arc<Self>, dc: Arc<RTCDataChannel>, raw: &str) {
        let Ok(msg) = serde_json::from_str::<FsMessage>(raw) else {
            return;
        };

        match msg {
            FsMessage::FsListReq { req_id, path } => {
                let res = list_directory(&path);
                let payload = match res {
                    Ok((resolved, parent, entries)) => json!({
                        "t": "fs_list_res",
                        "reqId": req_id,
                        "path": resolved,
                        "parentPath": parent,
                        "entries": entries,
                    }),
                    Err(e) => json!({
                        "t": "fs_list_res",
                        "reqId": req_id,
                        "path": path,
                        "parentPath": "",
                        "entries": [],
                        "error": e,
                    }),
                };
                let _ = dc.send_text(payload.to_string()).await;
            }
            FsMessage::FsDownloadReq { transfer_id, path } => {
                let dc_clone = Arc::clone(&dc);
                tokio::spawn(async move {
                    if let Err(e) = stream_file_download(&dc_clone, &transfer_id, &path).await {
                        let _ = dc_clone
                            .send_text(
                                json!({
                                    "t": "fs_transfer_done",
                                    "transferId": transfer_id,
                                    "ok": false,
                                    "error": e,
                                })
                                .to_string(),
                            )
                            .await;
                    }
                });
            }
            FsMessage::FsUploadStart {
                transfer_id,
                dest_dir,
                name,
                ..
            } => {
                let safe_name = sanitize_filename(&name);
                let target_dir = if dest_dir.trim().is_empty() {
                    default_upload_dir()
                } else {
                    PathBuf::from(dest_dir.trim())
                };
                if let Err(e) = fs::create_dir_all(&target_dir).await {
                    let _ = dc
                        .send_text(
                            json!({
                                "t": "fs_transfer_done",
                                "transferId": transfer_id,
                                "ok": false,
                                "error": format!("创建目录失败: {e}"),
                            })
                            .to_string(),
                        )
                        .await;
                    return;
                }
                let saved_path = target_dir.join(safe_name);
                match File::create(&saved_path).await {
                    Ok(file) => {
                        info!("开始接收上传文件: {}", saved_path.display());
                        self.uploads
                            .lock()
                            .await
                            .insert(transfer_id, ActiveUpload { file, saved_path });
                    }
                    Err(e) => {
                        let _ = dc
                            .send_text(
                                json!({
                                    "t": "fs_transfer_done",
                                    "transferId": transfer_id,
                                    "ok": false,
                                    "error": format!("无法创建目标文件: {e}"),
                                })
                                .to_string(),
                            )
                            .await;
                    }
                }
            }
            FsMessage::FsChunk {
                transfer_id, data, ..
            } => {
                let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(data) else {
                    warn!("上传分片 Base64 解码失败: {transfer_id}");
                    return;
                };
                let mut uploads = self.uploads.lock().await;
                if let Some(up) = uploads.get_mut(&transfer_id) {
                    if let Err(e) = up.file.write_all(&bytes).await {
                        warn!("写入上传文件失败: {e}");
                    }
                }
            }
            FsMessage::FsUploadEnd { transfer_id } => {
                let maybe_up = self.uploads.lock().await.remove(&transfer_id);
                if let Some(mut up) = maybe_up {
                    let _ = up.file.flush().await;
                    info!("文件上传完成: {}", up.saved_path.display());
                    let _ = dc
                        .send_text(
                            json!({
                                "t": "fs_transfer_done",
                                "transferId": transfer_id,
                                "ok": true,
                                "savedPath": up.saved_path.to_string_lossy(),
                            })
                            .to_string(),
                        )
                        .await;
                }
            }
        }
    }
}

async fn stream_file_download(
    dc: &Arc<RTCDataChannel>,
    transfer_id: &str,
    path_str: &str,
) -> Result<(), String> {
    let path = Path::new(path_str);
    let meta = fs::metadata(path)
        .await
        .map_err(|e| format!("无法读取文件信息: {e}"))?;
    if !meta.is_file() {
        return Err("目标不是普通文件".into());
    }

    let name = path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "download.bin".into());

    let _ = dc
        .send_text(
            json!({
                "t": "fs_download_meta",
                "transferId": transfer_id,
                "name": name,
                "size": meta.len(),
            })
            .to_string(),
        )
        .await;

    let mut file = File::open(path)
        .await
        .map_err(|e| format!("无法打开文件: {e}"))?;
    let mut buf = vec![0u8; CHUNK_SIZE];
    let mut offset: u64 = 0;

    loop {
        // 独立通道流控背压，确保大文件传输绝不挤占 2K 120Hz 视频带宽
        while dc.buffered_amount().await > MAX_DC_BUFFERED_BYTES {
            tokio::time::sleep(std::time::Duration::from_millis(12)).await;
        }

        let n = file
            .read(&mut buf)
            .await
            .map_err(|e| format!("读取文件失败: {e}"))?;
        if n == 0 {
            break;
        }
        let encoded = base64::engine::general_purpose::STANDARD.encode(&buf[..n]);
        dc.send_text(
            json!({
                "t": "fs_chunk",
                "transferId": transfer_id,
                "offset": offset,
                "data": encoded,
            })
            .to_string(),
        )
        .await
        .map_err(|e| format!("发送文件分片失败: {e}"))?;
        offset += n as u64;
    }

    let _ = dc
        .send_text(
            json!({
                "t": "fs_transfer_done",
                "transferId": transfer_id,
                "ok": true,
            })
            .to_string(),
        )
        .await;
    Ok(())
}

pub fn list_directory(path_str: &str) -> Result<(String, String, Vec<FsEntry>), String> {
    let trimmed = path_str.trim();
    if trimmed.is_empty() {
        // 枚举所有可用 Windows 磁盘分区
        let mut drives = Vec::new();
        for letter in b'A'..=b'Z' {
            let root = format!("{}:\\", letter as char);
            if Path::new(&root).exists() {
                drives.push(FsEntry {
                    name: format!("本地磁盘 ({}:)", letter as char),
                    path: root,
                    is_dir: true,
                    size: 0,
                    modified_ms: 0,
                });
            }
        }
        return Ok((String::new(), String::new(), drives));
    }

    let path = Path::new(trimmed);
    let read_dir = std::fs::read_dir(path).map_err(|e| format!("无法访问目录: {e}"))?;
    let mut entries = Vec::new();

    for item in read_dir.flatten() {
        let p = item.path();
        let name = item.file_name().to_string_lossy().to_string();
        let Ok(meta) = item.metadata() else {
            continue;
        };
        let modified_ms = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
        entries.push(FsEntry {
            name,
            path: p.to_string_lossy().to_string(),
            is_dir: meta.is_dir(),
            size: if meta.is_dir() { 0 } else { meta.len() },
            modified_ms,
        });
    }

    entries.sort_by(|a, b| {
        b.is_dir
            .cmp(&a.is_dir)
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });

    let parent = path
        .parent()
        .map(|p| p.to_string_lossy().to_string())
        .unwrap_or_default();

    Ok((path.to_string_lossy().to_string(), parent, entries))
}

fn sanitize_filename(raw: &str) -> String {
    let cleaned: String = raw
        .chars()
        .filter(|&c| !matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|'))
        .collect();
    let trimmed = cleaned.trim_matches('.').trim();
    if trimmed.is_empty() {
        "uploaded_file.bin".to_string()
    } else {
        trimmed.to_string()
    }
}

fn default_upload_dir() -> PathBuf {
    if let Ok(profile) = std::env::var("USERPROFILE") {
        let downloads = PathBuf::from(profile).join("Downloads");
        if downloads.exists() {
            return downloads;
        }
    }
    PathBuf::from(r"D:\")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_sanitize_filename_blocks_traversal() {
        assert_eq!(sanitize_filename("../../evil.exe"), "evil.exe");
        assert_eq!(sanitize_filename("报告 2026.pdf"), "报告 2026.pdf");
        assert_eq!(sanitize_filename("..."), "uploaded_file.bin");
    }

    #[test]
    fn test_list_drives_returns_existing_volumes() {
        let (path, _parent, drives) = list_directory("").expect("应能枚举磁盘分区");
        assert!(path.is_empty());
        assert!(!drives.is_empty(), "Windows 至少应检测到一个磁盘分区");
    }
}

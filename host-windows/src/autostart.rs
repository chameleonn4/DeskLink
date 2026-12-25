use std::process::Command;

const TASK_NAME: &str = "DeskLinkHostAutoStart";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AutoStartMode {
    Disabled,
    User,
    Elevated,
}

impl AutoStartMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            AutoStartMode::Disabled => "disabled",
            AutoStartMode::User => "user",
            AutoStartMode::Elevated => "elevated",
        }
    }
}

/// 查询当前是否启用了可选的 Windows 开机自启任务
pub fn query_autostart_mode() -> AutoStartMode {
    #[cfg(windows)]
    {
        let Ok(out) = Command::new("schtasks.exe")
            .args(["/Query", "/TN", TASK_NAME, "/XML"])
            .output()
        else {
            return AutoStartMode::Disabled;
        };
        if !out.status.success() {
            return AutoStartMode::Disabled;
        }
        let xml = String::from_utf8_lossy(&out.stdout);
        if xml.contains("HighestAvailable") {
            AutoStartMode::Elevated
        } else {
            AutoStartMode::User
        }
    }
    #[cfg(not(windows))]
    {
        AutoStartMode::Disabled
    }
}

/// 可选开启/关闭开机自启（绝不默认强行写入）
pub fn configure_autostart(mode: AutoStartMode, exe_path: &str) -> Result<String, String> {
    #[cfg(windows)]
    {
        match mode {
            AutoStartMode::Disabled => {
                let _ = Command::new("schtasks.exe")
                    .args(["/Delete", "/TN", TASK_NAME, "/F"])
                    .output();
                Ok("已关闭开机自启".into())
            }
            AutoStartMode::User | AutoStartMode::Elevated => {
                let mut args = vec![
                    "/Create",
                    "/TN",
                    TASK_NAME,
                    "/SC",
                    "ONLOGON",
                    "/TR",
                    exe_path,
                    "/F",
                ];
                if mode == AutoStartMode::Elevated {
                    args.extend(["/RL", "HIGHEST"]);
                }
                let out = Command::new("schtasks.exe")
                    .args(&args)
                    .output()
                    .map_err(|e| format!("调用 schtasks 失败: {e}"))?;
                if out.status.success() {
                    Ok(if mode == AutoStartMode::Elevated {
                        "已开启开机自启（管理员高权限模式，可操作 UAC 弹窗）".into()
                    } else {
                        "已开启开机自启（当前用户登录自启）".into()
                    })
                } else {
                    Err(format!(
                        "配置开机自启失败: {}",
                        String::from_utf8_lossy(&out.stderr).trim()
                    ))
                }
            }
        }
    }
    #[cfg(not(windows))]
    {
        let _ = (mode, exe_path);
        Err("仅 Windows 支持开机自启任务".into())
    }
}

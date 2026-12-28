use serde::{Deserialize, Serialize};
use tracing::{info, warn};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum AspectMode {
    #[serde(rename = "auto")]
    Auto,
    #[serde(rename = "native")]
    Native,
    #[serde(rename = "16:9")]
    Ratio16x9,
    #[serde(rename = "16:10")]
    Ratio16x10,
    #[serde(rename = "4:3")]
    Ratio4x3,
    #[serde(rename = "21:9")]
    Ratio21x9,
}

impl AspectMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            AspectMode::Auto => "auto",
            AspectMode::Native => "native",
            AspectMode::Ratio16x9 => "16:9",
            AspectMode::Ratio16x10 => "16:10",
            AspectMode::Ratio4x3 => "4:3",
            AspectMode::Ratio21x9 => "21:9",
        }
    }

    pub fn from_str_lossy(s: &str) -> Self {
        match s {
            "native" => AspectMode::Native,
            "16:9" => AspectMode::Ratio16x9,
            "16:10" => AspectMode::Ratio16x10,
            "4:3" => AspectMode::Ratio4x3,
            "21:9" => AspectMode::Ratio21x9,
            _ => AspectMode::Auto,
        }
    }

    pub fn target_ratio(&self, client_w: u32, client_h: u32) -> Option<f64> {
        match self {
            AspectMode::Native => None,
            AspectMode::Auto => {
                if client_w > 0 && client_h > 0 {
                    Some(client_w as f64 / client_h as f64)
                } else {
                    None
                }
            }
            AspectMode::Ratio16x9 => Some(16.0 / 9.0),
            AspectMode::Ratio16x10 => Some(16.0 / 10.0),
            AspectMode::Ratio4x3 => Some(4.0 / 3.0),
            AspectMode::Ratio21x9 => Some(21.0 / 9.0),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DisplayModeCandidate {
    pub width: u32,
    pub height: u32,
    pub refresh_hz: u32,
}

/// 从显示器所有支持的物理/虚拟分辨率列表中，按目标宽高比 + 2K 优先（不盲目升频 4K DSR）+ 高刷智能择优
pub fn pick_best_display_mode(
    candidates: &[DisplayModeCandidate],
    target_ratio: f64,
    preferred_fps: u32,
) -> Option<DisplayModeCandidate> {
    if candidates.is_empty() {
        return None;
    }

    let mut best: Option<(f64, DisplayModeCandidate)> = None;
    for &c in candidates {
        if c.width < 1280 || c.height < 720 {
            continue;
        }
        let ratio = c.width as f64 / c.height as f64;
        let ratio_diff = (ratio - target_ratio).abs();
        let pixels = c.width as f64 * c.height as f64;
        let ref_2k = 2560.0 * 1440.0;
        // 优先接近 2K 清晰度，严禁盲目偏向 4K DSR（3840x2160@60Hz 会导致刷新率骤降且 120fps 编码超标花屏）
        let area_score = (pixels / ref_2k).min(1.0);
        let over_2k_penalty = if pixels > ref_2k * 1.15 { 0.35 } else { 0.0 };
        let fps_penalty = if c.refresh_hz >= preferred_fps {
            0.0
        } else {
            ((preferred_fps - c.refresh_hz) as f64 / preferred_fps as f64) * 0.45
        };
        let score = ratio_diff * 4.0 + fps_penalty + over_2k_penalty - area_score * 0.08;
        match best {
            None => best = Some((score, c)),
            Some((best_score, _)) if score < best_score => best = Some((score, c)),
            _ => {}
        }
    }
    best.map(|(_, c)| c)
}

pub struct DisplayAspectManager {
    modified: bool,
    current_mode: AspectMode,
    #[cfg(windows)]
    original_devmode: Option<windows::Win32::Graphics::Gdi::DEVMODEW>,
    #[cfg(windows)]
    device_name: Option<Vec<u16>>,
}

impl DisplayAspectManager {
    pub fn new() -> Self {
        Self {
            modified: false,
            current_mode: AspectMode::Auto,
            #[cfg(windows)]
            original_devmode: None,
            #[cfg(windows)]
            device_name: None,
        }
    }

    pub fn current_mode(&self) -> &AspectMode {
        &self.current_mode
    }

    /// 按用户选择的比例策略应用显示器模式（返回是否实际发生了分辨率切换）
    pub fn apply(
        &mut self,
        mode: AspectMode,
        client_w: u32,
        client_h: u32,
        preferred_fps: u32,
    ) -> bool {
        self.current_mode = mode.clone();
        if mode == AspectMode::Native {
            return self.restore();
        }

        let Some(target_ratio) = mode.target_ratio(client_w, client_h) else {
            return false;
        };

        #[cfg(windows)]
        {
            self.apply_windows(target_ratio, preferred_fps)
        }
        #[cfg(not(windows))]
        {
            let _ = (target_ratio, preferred_fps);
            false
        }
    }

    /// 退出远控或切回原生模式时，无条件恢复台式机原始分辨率与刷新率
    pub fn restore(&mut self) -> bool {
        if !self.modified {
            return false;
        }
        #[cfg(windows)]
        {
            use windows::core::PCWSTR;
            use windows::Win32::Graphics::Gdi::{
                ChangeDisplaySettingsExW, CDS_TYPE, DISP_CHANGE_SUCCESSFUL,
            };

            let restored = unsafe {
                let dev_ptr = self
                    .device_name
                    .as_ref()
                    .map(|v| PCWSTR(v.as_ptr()))
                    .unwrap_or(PCWSTR::null());
                let res = if let Some(ref orig) = self.original_devmode {
                    ChangeDisplaySettingsExW(dev_ptr, Some(orig), None, CDS_TYPE(0), None)
                } else {
                    ChangeDisplaySettingsExW(dev_ptr, None, None, CDS_TYPE(0), None)
                };
                res == DISP_CHANGE_SUCCESSFUL
            };
            self.modified = false;
            if restored {
                info!("已自动恢复台式机原始显示分辨率与刷新率");
            } else {
                warn!("恢复原始分辨率返回非成功状态，尝试回退系统默认注册表模式");
                unsafe {
                    let _ = ChangeDisplaySettingsExW(
                        PCWSTR::null(),
                        None,
                        None,
                        CDS_TYPE(0),
                        None,
                    );
                }
            }
            return true;
        }
        #[cfg(not(windows))]
        {
            self.modified = false;
            false
        }
    }

    #[cfg(windows)]
    fn apply_windows(&mut self, target_ratio: f64, preferred_fps: u32) -> bool {
        use windows::core::PCWSTR;
        use windows::Win32::Graphics::Gdi::{
            ChangeDisplaySettingsExW, EnumDisplaySettingsW, CDS_TYPE, DEVMODEW,
            DISP_CHANGE_SUCCESSFUL, DM_DISPLAYFREQUENCY, DM_PELSHEIGHT, DM_PELSWIDTH,
            ENUM_CURRENT_SETTINGS, ENUM_DISPLAY_SETTINGS_MODE, ENUM_REGISTRY_SETTINGS,
        };

        unsafe {
            let mut cur = DEVMODEW::default();
            cur.dmSize = std::mem::size_of::<DEVMODEW>() as u16;
            if !EnumDisplaySettingsW(PCWSTR::null(), ENUM_CURRENT_SETTINGS, &mut cur).as_bool() {
                return false;
            }

            let mut reg = DEVMODEW::default();
            reg.dmSize = std::mem::size_of::<DEVMODEW>() as u16;
            let has_reg =
                EnumDisplaySettingsW(PCWSTR::null(), ENUM_REGISTRY_SETTINGS, &mut reg).as_bool();
            let native_w = if has_reg && reg.dmPelsWidth > 0 {
                reg.dmPelsWidth
            } else {
                cur.dmPelsWidth
            };
            let native_h = if has_reg && reg.dmPelsHeight > 0 {
                reg.dmPelsHeight
            } else {
                cur.dmPelsHeight
            };

            if self.original_devmode.is_none() {
                self.original_devmode = Some(if has_reg { reg } else { cur });
            }

            // 若当前显示器原生比例已与目标一致（如 16:9 笔记本连 16:9 2K 240Hz 台式机），直接保持原生模式不闪屏不降刷
            let cur_ratio = cur.dmPelsWidth as f64 / cur.dmPelsHeight.max(1) as f64;
            if (cur_ratio - target_ratio).abs() <= 0.035
                && cur.dmPelsWidth <= native_w
                && cur.dmPelsHeight <= native_h
                && cur.dmDisplayFrequency >= preferred_fps.min(reg.dmDisplayFrequency.max(60))
            {
                return false;
            }

            // 枚举当前主显示器全部可用模式（不超过显示器物理原生分辨率，杜绝误切虚拟 4K DSR 降刷花屏）
            let max_w = native_w.max(2560);
            let max_h = native_h.max(1440);
            let mut candidates = Vec::new();
            let mut idx = 0u32;
            loop {
                let mut dm = DEVMODEW::default();
                dm.dmSize = std::mem::size_of::<DEVMODEW>() as u16;
                if !EnumDisplaySettingsW(
                    PCWSTR::null(),
                    ENUM_DISPLAY_SETTINGS_MODE(idx),
                    &mut dm,
                )
                .as_bool()
                {
                    break;
                }
                if dm.dmBitsPerPel >= 32 && dm.dmPelsWidth <= max_w && dm.dmPelsHeight <= max_h {
                    candidates.push(DisplayModeCandidate {
                        width: dm.dmPelsWidth,
                        height: dm.dmPelsHeight,
                        refresh_hz: dm.dmDisplayFrequency,
                    });
                }
                idx += 1;
            }

            let Some(chosen) = pick_best_display_mode(&candidates, target_ratio, preferred_fps)
            else {
                return false;
            };

            // 如果当前分辨率已经一致则无需触发闪屏
            if chosen.width == cur.dmPelsWidth
                && chosen.height == cur.dmPelsHeight
                && chosen.refresh_hz == cur.dmDisplayFrequency
            {
                return false;
            }

            let mut target = cur;
            target.dmPelsWidth = chosen.width;
            target.dmPelsHeight = chosen.height;
            target.dmDisplayFrequency = chosen.refresh_hz;
            target.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;

            let res = ChangeDisplaySettingsExW(
                PCWSTR::null(),
                Some(&target),
                None,
                CDS_TYPE(0),
                None,
            );
            if res == DISP_CHANGE_SUCCESSFUL {
                self.modified = true;
                info!(
                    "已按比例模式 {:?} 切换显示器至 {}x{} @ {}Hz",
                    self.current_mode, chosen.width, chosen.height, chosen.refresh_hz
                );
                true
            } else {
                warn!(
                    "切换显示器至 {}x{} @ {}Hz 失败 (code={:?})，保持原分辨率",
                    chosen.width, chosen.height, chosen.refresh_hz, res
                );
                false
            }
        }
    }
}

impl Drop for DisplayAspectManager {
    fn drop(&mut self) {
        self.restore();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_pick_best_display_mode_matches_ipad_4_3_and_desktop_16_9() {
        let modes = vec![
            DisplayModeCandidate { width: 2560, height: 1440, refresh_hz: 240 },
            DisplayModeCandidate { width: 2560, height: 1600, refresh_hz: 120 },
            DisplayModeCandidate { width: 2048, height: 1536, refresh_hz: 120 },
            DisplayModeCandidate { width: 1920, height: 1080, refresh_hz: 60 },
        ];

        // iPad Air 近似 4:3 (2360x1640 ≈ 1.439) -> 应优先选中 2048x1536 (1.333)
        let ipad_pick = pick_best_display_mode(&modes, 4.0 / 3.0, 120).unwrap();
        assert_eq!(ipad_pick.width, 2048);
        assert_eq!(ipad_pick.height, 1536);

        // 16:9 笔记本 -> 即使存在 4K@60Hz DSR 模式，也必须优先选中 2560x1440 @ 240Hz
        let modes_with_4k = vec![
            DisplayModeCandidate { width: 3840, height: 2160, refresh_hz: 60 },
            DisplayModeCandidate { width: 2560, height: 1440, refresh_hz: 240 },
            DisplayModeCandidate { width: 1920, height: 1080, refresh_hz: 120 },
        ];
        let win_pick = pick_best_display_mode(&modes_with_4k, 16.0 / 9.0, 120).unwrap();
        assert_eq!(win_pick.width, 2560);
        assert_eq!(win_pick.height, 1440);
        assert_eq!(win_pick.refresh_hz, 240);
    }
}

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use tracing::{info, warn};

/// 全局本地输入防护原子开关（仅在隐私屏保激活且用户勾选屏蔽本地键鼠时为 true）
static BLOCK_LOCAL_INPUT_FLAG: AtomicBool = AtomicBool::new(false);
static EMERGENCY_UNLOCK_TRIGGERED: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PrivacyPreset {
    Aurora,   // 默认极光磨砂渐变
    Midnight, // 深空极简网格
    Away,     // 离开休眠极简质感
    Black,    // 纯黑息屏
    Custom,   // 用户本地上传的图片
}

impl PrivacyPreset {
    pub fn from_str_lossy(s: &str) -> Self {
        match s {
            "midnight" => PrivacyPreset::Midnight,
            "away" => PrivacyPreset::Away,
            "black" => PrivacyPreset::Black,
            "custom" => PrivacyPreset::Custom,
            _ => PrivacyPreset::Aurora,
        }
    }

    pub fn as_str(&self) -> &'static str {
        match self {
            PrivacyPreset::Aurora => "aurora",
            PrivacyPreset::Midnight => "midnight",
            PrivacyPreset::Away => "away",
            PrivacyPreset::Black => "black",
            PrivacyPreset::Custom => "custom",
        }
    }
}

#[derive(Debug, Clone)]
pub struct PrivacyState {
    pub enabled: bool,
    pub preset: PrivacyPreset,
    pub block_local_input: bool,
    pub custom_wallpaper_path: PathBuf,
}

enum PrivacyCmd {
    Update {
        enabled: bool,
        preset: PrivacyPreset,
        block_local_input: bool,
        custom_path: PathBuf,
    },
    Shutdown,
}

/// 隐私屏保管理器
/// - 默认严格关闭 (enabled = false)
/// - 使用 Windows 原生 WDA_EXCLUDEFROMCAPTURE 让物理屏显示全屏屏保图片、而远控画面完全穿透不受遮挡
/// - 退出远控 / Drop 时强制关闭屏保并解除所有本地键鼠锁定
pub struct PrivacyShieldManager {
    state: Arc<Mutex<PrivacyState>>,
    cmd_tx: Option<mpsc::Sender<PrivacyCmd>>,
}

impl PrivacyShieldManager {
    pub fn new(custom_wallpaper_path: PathBuf) -> Self {
        let state = Arc::new(Mutex::new(PrivacyState {
            enabled: false,
            preset: PrivacyPreset::Aurora,
            block_local_input: false,
            custom_wallpaper_path,
        }));

        let (cmd_tx, cmd_rx) = mpsc::channel::<PrivacyCmd>();
        #[cfg(windows)]
        {
            std::thread::Builder::new()
                .name("desklink-privacy-shield".into())
                .spawn(move || {
                    run_privacy_window_loop(cmd_rx);
                })
                .ok();
        }
        #[cfg(not(windows))]
        {
            let _ = cmd_rx;
        }

        Self {
            state,
            cmd_tx: Some(cmd_tx),
        }
    }

    pub fn snapshot(&self) -> PrivacyState {
        let mut s = self.state.lock().unwrap().clone();
        if EMERGENCY_UNLOCK_TRIGGERED.swap(false, Ordering::SeqCst) {
            s.enabled = false;
            s.block_local_input = false;
            *self.state.lock().unwrap() = s.clone();
        }
        s
    }

    pub fn has_custom_wallpaper(&self) -> bool {
        self.state.lock().unwrap().custom_wallpaper_path.exists()
    }

    pub fn save_custom_wallpaper(&self, raw_bytes: &[u8]) -> Result<PathBuf, String> {
        // 先用 image crate 校验是否为合法图片并统一转存为 PNG
        let img = image::load_from_memory(raw_bytes)
            .map_err(|e| format!("无法解析上传的图片格式: {e}"))?;
        let path = self.state.lock().unwrap().custom_wallpaper_path.clone();
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        img.save_with_format(&path, image::ImageFormat::Png)
            .map_err(|e| format!("保存自定义隐私屏保失败: {e}"))?;
        info!("已保存自定义隐私屏保图片: {}", path.display());

        // 若当前已经处于 custom 模式且已开启隐私屏保，立即热刷新画面
        let cur = self.snapshot();
        if cur.enabled && cur.preset == PrivacyPreset::Custom {
            self.apply(true, PrivacyPreset::Custom, cur.block_local_input);
        }
        Ok(path)
    }

    pub fn apply(&self, enabled: bool, preset: PrivacyPreset, block_local_input: bool) {
        let custom_path = {
            let mut s = self.state.lock().unwrap();
            s.enabled = enabled;
            s.preset = preset.clone();
            s.block_local_input = enabled && block_local_input;
            s.custom_wallpaper_path.clone()
        };
        BLOCK_LOCAL_INPUT_FLAG.store(enabled && block_local_input, Ordering::SeqCst);
        if let Some(ref tx) = self.cmd_tx {
            let _ = tx.send(PrivacyCmd::Update {
                enabled,
                preset,
                block_local_input: enabled && block_local_input,
                custom_path,
            });
        }
    }

    /// 退出远控时无条件关闭隐私屏保并恢复物理屏幕与本地键鼠
    pub fn disable_and_restore(&self) {
        BLOCK_LOCAL_INPUT_FLAG.store(false, Ordering::SeqCst);
        let cur_preset = {
            let mut s = self.state.lock().unwrap();
            s.enabled = false;
            s.block_local_input = false;
            s.preset.clone()
        };
        if let Some(ref tx) = self.cmd_tx {
            let _ = tx.send(PrivacyCmd::Update {
                enabled: false,
                preset: cur_preset,
                block_local_input: false,
                custom_path: PathBuf::new(),
            });
        }
        info!("隐私屏保与本地输入防护已全部撤下，被控端恢复正常");
    }
}

impl Drop for PrivacyShieldManager {
    fn drop(&mut self) {
        self.disable_and_restore();
        if let Some(tx) = self.cmd_tx.take() {
            let _ = tx.send(PrivacyCmd::Shutdown);
        }
    }
}

/// 生成 BGRA 32-bit 像素缓冲区（Top-Down），供 Win32 StretchDIBits 直接全屏绘制
pub fn render_privacy_bgra(
    width: u32,
    height: u32,
    preset: &PrivacyPreset,
    custom_path: &Path,
) -> Vec<u8> {
    let w = width.clamp(320, 3840);
    let h = height.clamp(240, 2160);

    if *preset == PrivacyPreset::Custom && custom_path.exists() {
        if let Ok(img) = image::open(custom_path) {
            let resized = img
                .resize_to_fill(w, h, image::imageops::FilterType::Triangle)
                .to_rgba8();
            let mut bgra = vec![0u8; (w * h * 4) as usize];
            for (src, dst) in resized.chunks_exact(4).zip(bgra.chunks_exact_mut(4)) {
                dst[0] = src[2]; // B
                dst[1] = src[1]; // G
                dst[2] = src[0]; // R
                dst[3] = 255;
            }
            return bgra;
        }
    }

    let mut bgra = vec![0u8; (w * h * 4) as usize];
    if *preset == PrivacyPreset::Black {
        return bgra;
    }

    let wf = w as f32;
    let hf = h as f32;
    for y in 0..h {
        let ny = y as f32 / hf;
        for x in 0..w {
            let nx = x as f32 / wf;
            let (r, g, b) = match preset {
                PrivacyPreset::Aurora => {
                    // 深邃 Apple 极光暗色渐变（钴蓝 + 靛紫 + 暗翠柔光）
                    let dx1 = nx - 0.28;
                    let dy1 = ny - 0.32;
                    let glow1 = (-((dx1 * dx1 + dy1 * dy1) * 5.2)).exp();
                    let dx2 = nx - 0.74;
                    let dy2 = ny - 0.65;
                    let glow2 = (-((dx2 * dx2 + dy2 * dy2) * 4.5)).exp();
                    let r = 12.0 + glow1 * 28.0 + glow2 * 52.0;
                    let g = 16.0 + glow1 * 88.0 + glow2 * 40.0;
                    let b = 26.0 + glow1 * 145.0 + glow2 * 125.0;
                    (r, g, b)
                }
                PrivacyPreset::Midnight => {
                    // 静谧深空微光 + 细微建筑网格线
                    let base = 10.0 + (1.0 - ny) * 18.0;
                    let grid = if x % 64 == 0 || y % 64 == 0 { 9.0 } else { 0.0 };
                    (base + grid, base + 4.0 + grid, base + 14.0 + grid)
                }
                PrivacyPreset::Away | PrivacyPreset::Custom => {
                    // 极简暗色磨砂卡片底纹（中心带柔和圆角呼吸卡片轮廓）
                    let in_card = nx > 0.34 && nx < 0.66 && ny > 0.38 && ny < 0.62;
                    let border = (nx > 0.338 && nx < 0.662 && ny > 0.378 && ny < 0.622) && !in_card;
                    if border {
                        (90.0, 96.0, 108.0)
                    } else if in_card {
                        (30.0 + ny * 12.0, 32.0 + ny * 12.0, 38.0 + ny * 14.0)
                    } else {
                        (14.0 + ny * 8.0, 15.0 + ny * 8.0, 18.0 + ny * 10.0)
                    }
                }
                PrivacyPreset::Black => (0.0, 0.0, 0.0),
            };
            let idx = ((y * w + x) * 4) as usize;
            bgra[idx] = b.clamp(0.0, 255.0) as u8;
            bgra[idx + 1] = g.clamp(0.0, 255.0) as u8;
            bgra[idx + 2] = r.clamp(0.0, 255.0) as u8;
            bgra[idx + 3] = 255;
        }
    }
    bgra
}

#[cfg(windows)]
fn run_privacy_window_loop(cmd_rx: mpsc::Receiver<PrivacyCmd>) {
    use crate::display::virtual_desktop_bounds;
    use crate::input::DESKLINK_INPUT_EXTRA_INFO;
    use std::cell::RefCell;
    use windows::core::w;
    use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, RECT, WPARAM};
    use windows::Win32::Graphics::Gdi::{
        BeginPaint, EndPaint, InvalidateRect, StretchDIBits, BITMAPINFO, BITMAPINFOHEADER,
        BI_RGB, DIB_RGB_COLORS, PAINTSTRUCT, SRCCOPY,
    };
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::UI::Input::KeyboardAndMouse::GetAsyncKeyState;
    use windows::Win32::UI::WindowsAndMessaging::{
        CallNextHookEx, CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW,
        PeekMessageW, RegisterClassW, SetWindowDisplayAffinity, SetWindowPos, SetWindowsHookExW,
        ShowWindow, TranslateMessage, UnhookWindowsHookEx, HHOOK, HWND_TOPMOST, KBDLLHOOKSTRUCT,
        MSG, MSLLHOOKSTRUCT, PM_REMOVE, SWP_NOACTIVATE, SWP_SHOWWINDOW, SW_HIDE,
        WDA_EXCLUDEFROMCAPTURE, WH_KEYBOARD_LL, WH_MOUSE_LL, WM_PAINT, WNDCLASSW,
        WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_EX_TRANSPARENT, WS_POPUP,
    };

    struct RenderBuffer {
        width: u32,
        height: u32,
        bgra: Vec<u8>,
    }

    thread_local! {
        static RENDER_BUF: RefCell<RenderBuffer> = RefCell::new(RenderBuffer {
            width: 0,
            height: 0,
            bgra: Vec::new(),
        });
    }

    unsafe extern "system" fn wnd_proc(
        hwnd: HWND,
        msg: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        if msg == WM_PAINT {
            let mut ps = PAINTSTRUCT::default();
            let hdc = BeginPaint(hwnd, &mut ps);
            RENDER_BUF.with(|cell| {
                let buf = cell.borrow();
                if buf.width > 0 && buf.height > 0 && !buf.bgra.is_empty() {
                    let mut bmi = BITMAPINFO::default();
                    bmi.bmiHeader = BITMAPINFOHEADER {
                        biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                        biWidth: buf.width as i32,
                        biHeight: -(buf.height as i32), // Top-down DIB
                        biPlanes: 1,
                        biBitCount: 32,
                        biCompression: BI_RGB.0,
                        ..Default::default()
                    };
                    let mut rect = RECT::default();
                    let _ = windows::Win32::UI::WindowsAndMessaging::GetClientRect(hwnd, &mut rect);
                    StretchDIBits(
                        hdc,
                        0,
                        0,
                        rect.right - rect.left,
                        rect.bottom - rect.top,
                        0,
                        0,
                        buf.width as i32,
                        buf.height as i32,
                        Some(buf.bgra.as_ptr() as *const _),
                        &bmi,
                        DIB_RGB_COLORS,
                        SRCCOPY,
                    );
                }
            });
            let _ = EndPaint(hwnd, &ps);
            return LRESULT(0);
        }
        DefWindowProcW(hwnd, msg, wparam, lparam)
    }

    unsafe extern "system" fn kb_hook_proc(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
        if code >= 0 && BLOCK_LOCAL_INPUT_FLAG.load(Ordering::Relaxed) {
            let info = &*(lparam.0 as *const KBDLLHOOKSTRUCT);
            if info.dwExtraInfo != DESKLINK_INPUT_EXTRA_INFO {
                // 紧急逃生热键: Ctrl + Alt + Shift + U (0x55) 立刻解除本地锁定并撤下隐私屏
                let ctrl = (GetAsyncKeyState(0x11) as u16 & 0x8000) != 0;
                let alt = (GetAsyncKeyState(0x12) as u16 & 0x8000) != 0;
                let shift = (GetAsyncKeyState(0x10) as u16 & 0x8000) != 0;
                if info.vkCode == 0x55 && ctrl && alt && shift {
                    BLOCK_LOCAL_INPUT_FLAG.store(false, Ordering::SeqCst);
                    EMERGENCY_UNLOCK_TRIGGERED.store(true, Ordering::SeqCst);
                    return CallNextHookEx(HHOOK::default(), code, wparam, lparam);
                }
                return LRESULT(1);
            }
        }
        CallNextHookEx(HHOOK::default(), code, wparam, lparam)
    }

    unsafe extern "system" fn mouse_hook_proc(
        code: i32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        if code >= 0 && BLOCK_LOCAL_INPUT_FLAG.load(Ordering::Relaxed) {
            let info = &*(lparam.0 as *const MSLLHOOKSTRUCT);
            if info.dwExtraInfo != DESKLINK_INPUT_EXTRA_INFO {
                return LRESULT(1);
            }
        }
        CallNextHookEx(HHOOK::default(), code, wparam, lparam)
    }

    unsafe {
        let hinstance = GetModuleHandleW(None).unwrap_or_default();
        let class_name = w!("DeskLinkPrivacyShieldWindow");
        let wc = WNDCLASSW {
            lpfnWndProc: Some(wnd_proc),
            hInstance: hinstance.into(),
            lpszClassName: class_name,
            ..Default::default()
        };
        RegisterClassW(&wc);

        let v = virtual_desktop_bounds();
        let Ok(hwnd) = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE,
            class_name,
            w!("DeskLink Privacy Shield"),
            WS_POPUP,
            v.left,
            v.top,
            v.width,
            v.height,
            None,
            None,
            hinstance,
            None,
        ) else {
            warn!("创建隐私屏保窗口失败");
            return;
        };

        // 核心黑科技：物理显示器正常展示全屏屏保，而 DXGI Desktop Duplication 抓屏完全穿透！
        if SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE).is_err() {
            warn!("SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE) 失败，禁用隐私窗口以防遮挡远控画面");
            let _ = DestroyWindow(hwnd);
            return;
        }

        let mut kb_hook: Option<HHOOK> = None;
        let mut mouse_hook: Option<HHOOK> = None;

        let uninstall_hooks = |kb: &mut Option<HHOOK>, ms: &mut Option<HHOOK>| {
            if let Some(h) = kb.take() {
                let _ = UnhookWindowsHookEx(h);
            }
            if let Some(h) = ms.take() {
                let _ = UnhookWindowsHookEx(h);
            }
        };

        loop {
            let mut msg = MSG::default();
            while PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE).as_bool() {
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }

            if EMERGENCY_UNLOCK_TRIGGERED.load(Ordering::Relaxed) {
                let _ = ShowWindow(hwnd, SW_HIDE);
                uninstall_hooks(&mut kb_hook, &mut mouse_hook);
                warn!("检测到本地紧急热键 Ctrl+Alt+Shift+U，已立即撤下隐私屏保并恢复键鼠！");
            }

            match cmd_rx.try_recv() {
                Ok(PrivacyCmd::Update {
                    enabled,
                    preset,
                    block_local_input,
                    custom_path,
                }) => {
                    if enabled {
                        let bounds = virtual_desktop_bounds();
                        // 按 1280x720 渲染并交给 StretchDIBits 硬件拉伸，极低内存与瞬间切换
                        let rw = (bounds.width as u32).min(1920);
                        let rh = (bounds.height as u32).min(1080);
                        let bgra = render_privacy_bgra(rw, rh, &preset, &custom_path);
                        RENDER_BUF.with(|cell| {
                            *cell.borrow_mut() = RenderBuffer {
                                width: rw,
                                height: rh,
                                bgra,
                            };
                        });
                        let _ = SetWindowPos(
                            hwnd,
                            HWND_TOPMOST,
                            bounds.left,
                            bounds.top,
                            bounds.width,
                            bounds.height,
                            SWP_NOACTIVATE | SWP_SHOWWINDOW,
                        );
                        let _ = InvalidateRect(hwnd, None, false);

                        if block_local_input {
                            if kb_hook.is_none() {
                                kb_hook = SetWindowsHookExW(
                                    WH_KEYBOARD_LL,
                                    Some(kb_hook_proc),
                                    None,
                                    0,
                                )
                                .ok();
                            }
                            if mouse_hook.is_none() {
                                mouse_hook = SetWindowsHookExW(
                                    WH_MOUSE_LL,
                                    Some(mouse_hook_proc),
                                    None,
                                    0,
                                )
                                .ok();
                            }
                        } else {
                            uninstall_hooks(&mut kb_hook, &mut mouse_hook);
                        }
                        info!(
                            "隐私屏保已激活: preset={} block_local_input={}",
                            preset.as_str(),
                            block_local_input
                        );
                    } else {
                        let _ = ShowWindow(hwnd, SW_HIDE);
                        uninstall_hooks(&mut kb_hook, &mut mouse_hook);
                    }
                }
                Ok(PrivacyCmd::Shutdown) | Err(mpsc::TryRecvError::Disconnected) => {
                    let _ = ShowWindow(hwnd, SW_HIDE);
                    uninstall_hooks(&mut kb_hook, &mut mouse_hook);
                    let _ = DestroyWindow(hwnd);
                    break;
                }
                Err(mpsc::TryRecvError::Empty) => {
                    std::thread::sleep(std::time::Duration::from_millis(16));
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_render_privacy_presets_produce_expected_buffer_size() {
        let aurora = render_privacy_bgra(320, 240, &PrivacyPreset::Aurora, Path::new("nonexistent.png"));
        assert_eq!(aurora.len(), 320 * 240 * 4);
        assert!(aurora.iter().any(|&b| b > 20), "极光屏保不应为全黑");

        let black = render_privacy_bgra(320, 240, &PrivacyPreset::Black, Path::new("nonexistent.png"));
        assert_eq!(black.len(), 320 * 240 * 4);
        assert!(black.iter().all(|&b| b == 0), "纯黑屏保应为全零");
    }
}

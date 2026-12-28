use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use tracing::{info, warn};

/// 全局本地输入防护原子开关（仅在隐私屏保激活且用户勾选屏蔽本地键鼠时为 true）
static BLOCK_LOCAL_INPUT_FLAG: AtomicBool = AtomicBool::new(false);
static EMERGENCY_UNLOCK_TRIGGERED: AtomicBool = AtomicBool::new(false);
static PRIVACY_THREAD_ID: AtomicU32 = AtomicU32::new(0);

#[cfg(windows)]
const WM_PRIVACY_WAKE: u32 = 0x8000 + 201; // WM_APP + 201
#[cfg(windows)]
const WM_PRIVACY_EMERGENCY: u32 = 0x8000 + 202; // WM_APP + 202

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

#[derive(Clone)]
struct RenderedSurface {
    width: u32,
    height: u32,
    bgra: Vec<u8>,
}

enum PrivacyCmd {
    Update {
        enabled: bool,
        preset_name: String,
        block_local_input: bool,
        surface: Option<Arc<RenderedSurface>>,
    },
    Shutdown,
}

/// 隐私屏保管理器
/// - 默认严格关闭 (enabled = false)
/// - 使用 WS_EX_LAYERED | WS_EX_TRANSPARENT + WDA_EXCLUDEFROMCAPTURE：
///   物理屏显示全屏屏保图片、鼠标点击 100% 穿透、远控抓屏完全穿透不受遮挡
/// - Win32 窗口与低级钩子运行在纯事件驱动 GetMessageW 线程，绝不 sleep 也不做像素计算，彻底杜绝卡死
/// - 退出远控 / Drop 时强制关闭屏保并解除所有本地键鼠锁定
pub struct PrivacyShieldManager {
    state: Arc<Mutex<PrivacyState>>,
    pending_cmd: Arc<Mutex<Option<PrivacyCmd>>>,
    thread_id: Arc<AtomicU32>,
}

impl PrivacyShieldManager {
    pub fn new(custom_wallpaper_path: PathBuf) -> Self {
        let state = Arc::new(Mutex::new(PrivacyState {
            enabled: false,
            preset: PrivacyPreset::Aurora,
            block_local_input: false,
            custom_wallpaper_path,
        }));
        let pending_cmd: Arc<Mutex<Option<PrivacyCmd>>> = Arc::new(Mutex::new(None));
        let thread_id = Arc::new(AtomicU32::new(0));

        #[cfg(windows)]
        {
            let cmd_slot = Arc::clone(&pending_cmd);
            let tid_slot = Arc::clone(&thread_id);
            std::thread::Builder::new()
                .name("desklink-privacy-shield".into())
                .spawn(move || {
                    run_privacy_window_loop(cmd_slot, tid_slot);
                })
                .ok();
        }

        Self {
            state,
            pending_cmd,
            thread_id,
        }
    }

    fn wake_window_thread(&self) {
        #[cfg(windows)]
        {
            use windows::Win32::Foundation::{LPARAM, WPARAM};
            use windows::Win32::UI::WindowsAndMessaging::PostThreadMessageW;
            let tid = self.thread_id.load(Ordering::Acquire);
            if tid != 0 {
                unsafe {
                    let _ = PostThreadMessageW(tid, WM_PRIVACY_WAKE, WPARAM(0), LPARAM(0));
                }
            }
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
        let img = image::load_from_memory(raw_bytes)
            .map_err(|e| format!("无法解析上传的图片格式: {e}"))?;
        let path = self.state.lock().unwrap().custom_wallpaper_path.clone();
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        img.save_with_format(&path, image::ImageFormat::Png)
            .map_err(|e| format!("保存自定义隐私屏保失败: {e}"))?;
        info!("已保存自定义隐私屏保图片: {}", path.display());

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

        // 在调用线程/工作线程提前渲染像素缓冲，绝不阻塞 Win32 钩子消息循环
        let surface = if enabled {
            let (rw, rh) = if preset == PrivacyPreset::Custom {
                (1280, 720)
            } else {
                (640, 360)
            };
            let bgra = render_privacy_bgra(rw, rh, &preset, &custom_path);
            Some(Arc::new(RenderedSurface {
                width: rw,
                height: rh,
                bgra,
            }))
        } else {
            None
        };

        *self.pending_cmd.lock().unwrap() = Some(PrivacyCmd::Update {
            enabled,
            preset_name: preset.as_str().to_string(),
            block_local_input: enabled && block_local_input,
            surface,
        });
        self.wake_window_thread();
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
        *self.pending_cmd.lock().unwrap() = Some(PrivacyCmd::Update {
            enabled: false,
            preset_name: cur_preset.as_str().to_string(),
            block_local_input: false,
            surface: None,
        });
        self.wake_window_thread();
        info!("隐私屏保与本地输入防护已全部撤下，被控端恢复正常");
    }
}

impl Drop for PrivacyShieldManager {
    fn drop(&mut self) {
        BLOCK_LOCAL_INPUT_FLAG.store(false, Ordering::SeqCst);
        *self.pending_cmd.lock().unwrap() = Some(PrivacyCmd::Shutdown);
        self.wake_window_thread();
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
                    let base = 10.0 + (1.0 - ny) * 18.0;
                    let grid = if x % 32 == 0 || y % 32 == 0 { 9.0 } else { 0.0 };
                    (base + grid, base + 4.0 + grid, base + 14.0 + grid)
                }
                PrivacyPreset::Away | PrivacyPreset::Custom => {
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
fn run_privacy_window_loop(
    pending_cmd: Arc<Mutex<Option<PrivacyCmd>>>,
    thread_id_out: Arc<AtomicU32>,
) {
    use crate::display::virtual_desktop_bounds;
    use crate::input::DESKLINK_INPUT_EXTRA_INFO;
    use std::cell::RefCell;
    use windows::core::w;
    use windows::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, RECT, WPARAM};
    use windows::Win32::Graphics::Gdi::{
        BeginPaint, EndPaint, InvalidateRect, SetStretchBltMode, StretchDIBits, BITMAPINFO,
        BITMAPINFOHEADER, BI_RGB, DIB_RGB_COLORS, HALFTONE, PAINTSTRUCT, SRCCOPY,
    };
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::System::Threading::GetCurrentThreadId;
    use windows::Win32::UI::Input::KeyboardAndMouse::GetAsyncKeyState;
    use windows::Win32::UI::WindowsAndMessaging::{
        CallNextHookEx, CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW,
        GetClientRect, GetMessageW, PeekMessageW, PostThreadMessageW, RegisterClassW,
        SetLayeredWindowAttributes, SetWindowDisplayAffinity, SetWindowPos, SetWindowsHookExW,
        ShowWindow, TranslateMessage, UnhookWindowsHookEx, HHOOK, HTTRANSPARENT, HWND_TOPMOST,
        KBDLLHOOKSTRUCT, LWA_ALPHA, MSG, MSLLHOOKSTRUCT, PM_NOREMOVE, SWP_NOACTIVATE,
        SWP_SHOWWINDOW, SW_HIDE, WDA_EXCLUDEFROMCAPTURE, WH_KEYBOARD_LL, WH_MOUSE_LL,
        WM_ERASEBKGND, WM_NCHITTEST, WM_PAINT, WNDCLASSW, WS_EX_LAYERED, WS_EX_NOACTIVATE,
        WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_EX_TRANSPARENT, WS_POPUP,
    };

    thread_local! {
        static RENDER_BUF: RefCell<Option<Arc<RenderedSurface>>> = const { RefCell::new(None) };
    }

    unsafe extern "system" fn wnd_proc(
        hwnd: HWND,
        msg: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        match msg {
            // 双保险：配合 WS_EX_LAYERED | WS_EX_TRANSPARENT 确保所有鼠标事件 100% 穿透到底层桌面应用
            WM_NCHITTEST => return LRESULT(HTTRANSPARENT as isize),
            WM_ERASEBKGND => return LRESULT(1),
            WM_PAINT => {
                let mut ps = PAINTSTRUCT::default();
                let hdc = BeginPaint(hwnd, &mut ps);
                RENDER_BUF.with(|cell| {
                    if let Some(ref buf) = *cell.borrow() {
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
                            let _ = GetClientRect(hwnd, &mut rect);
                            let _ = SetStretchBltMode(hdc, HALFTONE);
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
                    }
                });
                let _ = EndPaint(hwnd, &ps);
                return LRESULT(0);
            }
            _ => {}
        }
        DefWindowProcW(hwnd, msg, wparam, lparam)
    }

    unsafe extern "system" fn kb_hook_proc(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
        if code >= 0 && BLOCK_LOCAL_INPUT_FLAG.load(Ordering::Relaxed) {
            let info = &*(lparam.0 as *const KBDLLHOOKSTRUCT);
            // 精准放行 DeskLink 远控注入的键盘事件，仅拦截物理本机键盘
            if info.dwExtraInfo != DESKLINK_INPUT_EXTRA_INFO {
                let ctrl = (GetAsyncKeyState(0x11) as u16 & 0x8000) != 0;
                let alt = (GetAsyncKeyState(0x12) as u16 & 0x8000) != 0;
                let shift = (GetAsyncKeyState(0x10) as u16 & 0x8000) != 0;
                if info.vkCode == 0x55 && ctrl && alt && shift {
                    BLOCK_LOCAL_INPUT_FLAG.store(false, Ordering::SeqCst);
                    EMERGENCY_UNLOCK_TRIGGERED.store(true, Ordering::SeqCst);
                    let tid = PRIVACY_THREAD_ID.load(Ordering::Acquire);
                    if tid != 0 {
                        let _ = PostThreadMessageW(tid, WM_PRIVACY_EMERGENCY, WPARAM(0), LPARAM(0));
                    }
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
            // 精准放行 DeskLink 远控注入的鼠标移动/点击/滚轮事件，仅拦截本机物理鼠标
            if info.dwExtraInfo != DESKLINK_INPUT_EXTRA_INFO {
                return LRESULT(1);
            }
        }
        CallNextHookEx(HHOOK::default(), code, wparam, lparam)
    }

    unsafe {
        // 先建立本线程消息队列，再发布 tid，防止早到的 PostThreadMessageW 丢失
        let mut init_msg = MSG::default();
        let _ = PeekMessageW(&mut init_msg, None, 0, 0, PM_NOREMOVE);
        let tid = GetCurrentThreadId();
        PRIVACY_THREAD_ID.store(tid, Ordering::Release);
        thread_id_out.store(tid, Ordering::Release);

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
        // 关键修复：必须同时设置 WS_EX_LAYERED 与 WS_EX_TRANSPARENT（并调用 SetLayeredWindowAttributes），
        // 否则 Windows 顶层窗口会拦截所有鼠标点击导致桌面“假死卡住”！
        let Ok(hwnd) = CreateWindowExW(
            WS_EX_TOPMOST
                | WS_EX_TOOLWINDOW
                | WS_EX_LAYERED
                | WS_EX_TRANSPARENT
                | WS_EX_NOACTIVATE,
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

        let _ = SetLayeredWindowAttributes(hwnd, COLORREF(0), 255, LWA_ALPHA);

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

        let apply_pending = |kb_hook: &mut Option<HHOOK>, mouse_hook: &mut Option<HHOOK>| -> bool {
            let cmd = pending_cmd.lock().unwrap().take();
            let Some(cmd) = cmd else {
                return true;
            };
            match cmd {
                PrivacyCmd::Update {
                    enabled,
                    preset_name,
                    block_local_input,
                    surface,
                } => {
                    if enabled {
                        let bounds = virtual_desktop_bounds();
                        RENDER_BUF.with(|cell| {
                            *cell.borrow_mut() = surface;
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
                                *kb_hook = SetWindowsHookExW(
                                    WH_KEYBOARD_LL,
                                    Some(kb_hook_proc),
                                    hinstance,
                                    0,
                                )
                                .ok();
                            }
                            if mouse_hook.is_none() {
                                *mouse_hook = SetWindowsHookExW(
                                    WH_MOUSE_LL,
                                    Some(mouse_hook_proc),
                                    hinstance,
                                    0,
                                )
                                .ok();
                            }
                        } else {
                            uninstall_hooks(kb_hook, mouse_hook);
                        }
                        info!(
                            "隐私屏保已激活: preset={} block_local_input={}",
                            preset_name, block_local_input
                        );
                    } else {
                        let _ = ShowWindow(hwnd, SW_HIDE);
                        uninstall_hooks(kb_hook, mouse_hook);
                    }
                    true
                }
                PrivacyCmd::Shutdown => {
                    let _ = ShowWindow(hwnd, SW_HIDE);
                    uninstall_hooks(kb_hook, mouse_hook);
                    let _ = DestroyWindow(hwnd);
                    false
                }
            }
        };

        // 处理线程就绪前可能已经写入的初始命令
        if !apply_pending(&mut kb_hook, &mut mouse_hook) {
            return;
        }

        // 纯事件驱动 GetMessageW 消息泵：空闲 0% CPU，低级钩子回调 0ms 响应绝不卡顿！
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            if msg.message == WM_PRIVACY_WAKE {
                if !apply_pending(&mut kb_hook, &mut mouse_hook) {
                    break;
                }
                continue;
            }
            if msg.message == WM_PRIVACY_EMERGENCY {
                let _ = ShowWindow(hwnd, SW_HIDE);
                uninstall_hooks(&mut kb_hook, &mut mouse_hook);
                warn!("检测到本地紧急热键 Ctrl+Alt+Shift+U，已立即撤下隐私屏保并恢复键鼠！");
                continue;
            }
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }

        uninstall_hooks(&mut kb_hook, &mut mouse_hook);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_render_privacy_presets_produce_expected_buffer_size() {
        let aurora =
            render_privacy_bgra(320, 240, &PrivacyPreset::Aurora, Path::new("nonexistent.png"));
        assert_eq!(aurora.len(), 320 * 240 * 4);
        assert!(aurora.iter().any(|&b| b > 20), "极光屏保不应为全黑");

        let black =
            render_privacy_bgra(320, 240, &PrivacyPreset::Black, Path::new("nonexistent.png"));
        assert_eq!(black.len(), 320 * 240 * 4);
        assert!(black.iter().all(|&b| b == 0), "纯黑屏保应为全零");
    }
}

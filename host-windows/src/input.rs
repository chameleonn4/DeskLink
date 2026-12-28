use crate::display::{virtual_desktop_bounds, DisplayInfo};
use serde::Deserialize;
use tracing::{debug, warn};

/// 远程注入事件魔数标记，用于在隐私屏屏蔽本地物理键鼠时精准放行远控输入
pub const DESKLINK_INPUT_EXTRA_INFO: usize = 0x444C_494E;

#[derive(Debug, Deserialize)]
#[serde(tag = "t", rename_all = "snake_case")]
pub enum InputEvent {
    MouseAbs {
        x: f64,
        y: f64,
    },
    MouseRel {
        dx: i32,
        dy: i32,
    },
    MouseBtn {
        button: String,
        down: bool,
    },
    MouseWheel {
        dx: i32,
        dy: i32,
    },
    Key {
        code: String,
        down: bool,
    },
    Shortcut {
        keys: Vec<String>,
    },
    TextInput {
        text: String,
    },
    ReleaseAllKeys,
}

pub fn handle_input_event(ev: InputEvent, active_display: &DisplayInfo) {
    match ev {
        InputEvent::MouseAbs { x, y } => send_mouse_abs(x, y, active_display),
        InputEvent::MouseRel { dx, dy } => send_mouse_rel(dx, dy),
        InputEvent::MouseBtn { button, down } => send_mouse_button(&button, down),
        InputEvent::MouseWheel { dx, dy } => send_mouse_wheel(dx, dy),
        InputEvent::Key { code, down } => send_key_code(&code, down),
        InputEvent::Shortcut { keys } => {
            for k in &keys {
                send_key_code(k, true);
            }
            for k in keys.iter().rev() {
                send_key_code(k, false);
            }
        }
        InputEvent::TextInput { text } => send_unicode_text(&text),
        InputEvent::ReleaseAllKeys => release_modifier_keys(),
    }
}

pub fn release_key_code(code: &str) {
    send_key_code(code, false);
}

pub fn release_modifier_keys() {
    for code in [
        "ControlLeft",
        "ControlRight",
        "ShiftLeft",
        "ShiftRight",
        "AltLeft",
        "AltRight",
        "MetaLeft",
        "MetaRight",
    ] {
        send_key_code(code, false);
    }
}

#[cfg(windows)]
fn send_inputs(inputs: &[windows::Win32::UI::Input::KeyboardAndMouse::INPUT]) {
    use windows::Win32::UI::Input::KeyboardAndMouse::{SendInput, INPUT};
    if inputs.is_empty() {
        return;
    }
    unsafe {
        let sent = SendInput(inputs, std::mem::size_of::<INPUT>() as i32);
        if sent == 0 {
            debug!("SendInput returned 0 (可能遇到管理员 UAC 窗口权限隔离)");
        }
    }
}

#[cfg(windows)]
fn send_mouse_abs(norm_x: f64, norm_y: f64, display: &DisplayInfo) {
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        INPUT, INPUT_0, INPUT_MOUSE, MOUSEEVENTF_ABSOLUTE, MOUSEEVENTF_MOVE,
        MOUSEEVENTF_VIRTUALDESK, MOUSEINPUT,
    };

    let clamped_x = norm_x.clamp(0.0, 1.0);
    let clamped_y = norm_y.clamp(0.0, 1.0);

    let px = display.left as f64 + clamped_x * (display.width.saturating_sub(1)) as f64;
    let py = display.top as f64 + clamped_y * (display.height.saturating_sub(1)) as f64;

    let v = virtual_desktop_bounds();
    let abs_x = (((px - v.left as f64) * 65535.0) / (v.width.saturating_sub(1).max(1)) as f64)
        .round() as i32;
    let abs_y = (((py - v.top as f64) * 65535.0) / (v.height.saturating_sub(1).max(1)) as f64)
        .round() as i32;

    let input = INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx: abs_x,
                dy: abs_y,
                mouseData: 0,
                dwFlags: MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK,
                time: 0,
                dwExtraInfo: DESKLINK_INPUT_EXTRA_INFO,
            },
        },
    };
    send_inputs(&[input]);
}

#[cfg(windows)]
fn send_mouse_rel(dx: i32, dy: i32) {
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        INPUT, INPUT_0, INPUT_MOUSE, MOUSEEVENTF_MOVE, MOUSEINPUT,
    };
    let input = INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx,
                dy,
                mouseData: 0,
                dwFlags: MOUSEEVENTF_MOVE,
                time: 0,
                dwExtraInfo: DESKLINK_INPUT_EXTRA_INFO,
            },
        },
    };
    send_inputs(&[input]);
}

#[cfg(windows)]
fn send_mouse_button(button: &str, down: bool) {
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        INPUT, INPUT_0, INPUT_MOUSE, MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP,
        MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP, MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP,
        MOUSEEVENTF_XDOWN, MOUSEEVENTF_XUP, MOUSEINPUT,
    };

    let (flags, data) = match (button, down) {
        ("left", true) => (MOUSEEVENTF_LEFTDOWN, 0),
        ("left", false) => (MOUSEEVENTF_LEFTUP, 0),
        ("right", true) => (MOUSEEVENTF_RIGHTDOWN, 0),
        ("right", false) => (MOUSEEVENTF_RIGHTUP, 0),
        ("middle", true) => (MOUSEEVENTF_MIDDLEDOWN, 0),
        ("middle", false) => (MOUSEEVENTF_MIDDLEUP, 0),
        ("x1", true) => (MOUSEEVENTF_XDOWN, 1),
        ("x1", false) => (MOUSEEVENTF_XUP, 1),
        ("x2", true) => (MOUSEEVENTF_XDOWN, 2),
        ("x2", false) => (MOUSEEVENTF_XUP, 2),
        _ => return,
    };

    let input = INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx: 0,
                dy: 0,
                mouseData: data,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: DESKLINK_INPUT_EXTRA_INFO,
            },
        },
    };
    send_inputs(&[input]);
}

#[cfg(windows)]
fn send_mouse_wheel(dx: i32, dy: i32) {
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        INPUT, INPUT_0, INPUT_MOUSE, MOUSEEVENTF_HWHEEL, MOUSEEVENTF_WHEEL, MOUSEINPUT,
    };
    let mut list = Vec::new();
    if dy != 0 {
        list.push(INPUT {
            r#type: INPUT_MOUSE,
            Anonymous: INPUT_0 {
                mi: MOUSEINPUT {
                    dx: 0,
                    dy: 0,
                    mouseData: dy as u32,
                    dwFlags: MOUSEEVENTF_WHEEL,
                    time: 0,
                    dwExtraInfo: DESKLINK_INPUT_EXTRA_INFO,
                },
            },
        });
    }
    if dx != 0 {
        list.push(INPUT {
            r#type: INPUT_MOUSE,
            Anonymous: INPUT_0 {
                mi: MOUSEINPUT {
                    dx: 0,
                    dy: 0,
                    mouseData: dx as u32,
                    dwFlags: MOUSEEVENTF_HWHEEL,
                    time: 0,
                    dwExtraInfo: DESKLINK_INPUT_EXTRA_INFO,
                },
            },
        });
    }
    send_inputs(&list);
}

#[cfg(windows)]
fn send_key_code(code: &str, down: bool) {
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        MapVirtualKeyW, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYBD_EVENT_FLAGS,
        KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP, MAPVK_VK_TO_VSC_EX, VIRTUAL_KEY,
    };

    let Some((vk, extended)) = dom_code_to_vk(code) else {
        warn!("未映射的键码: {code}");
        return;
    };

    // 同时传入准确的 wVk + 硬件 wScan（不设 KEYEVENTF_SCANCODE，避免忽略 wVk 导致中文输入法与多布局异常）
    let scan_ex = unsafe { MapVirtualKeyW(vk as u32, MAPVK_VK_TO_VSC_EX) };
    let scan = (scan_ex & 0xFF) as u16;
    let is_extended = extended || (scan_ex & 0xFF00) == 0xE000 || (scan_ex & 0xFF00) == 0xE100;

    let mut flags = KEYBD_EVENT_FLAGS(0);
    if is_extended {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    if !down {
        flags |= KEYEVENTF_KEYUP;
    }

    let input = INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: VIRTUAL_KEY(vk),
                wScan: scan,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: DESKLINK_INPUT_EXTRA_INFO,
            },
        },
    };
    send_inputs(&[input]);
}

#[cfg(windows)]
fn send_unicode_text(text: &str) {
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_KEYUP, KEYEVENTF_UNICODE,
        VIRTUAL_KEY,
    };
    let mut list = Vec::with_capacity(text.len() * 2);
    for unit in text.encode_utf16() {
        list.push(INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 {
                ki: KEYBDINPUT {
                    wVk: VIRTUAL_KEY(0),
                    wScan: unit,
                    dwFlags: KEYEVENTF_UNICODE,
                    time: 0,
                    dwExtraInfo: DESKLINK_INPUT_EXTRA_INFO,
                },
            },
        });
        list.push(INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 {
                ki: KEYBDINPUT {
                    wVk: VIRTUAL_KEY(0),
                    wScan: unit,
                    dwFlags: KEYEVENTF_UNICODE | KEYEVENTF_KEYUP,
                    time: 0,
                    dwExtraInfo: DESKLINK_INPUT_EXTRA_INFO,
                },
            },
        });
    }
    send_inputs(&list);
}

#[cfg(windows)]
pub fn detect_cursor_shape() -> &'static str {
    use windows::Win32::UI::WindowsAndMessaging::{
        GetCursorInfo, LoadCursorW, CURSORINFO, IDC_APPSTARTING, IDC_CROSS, IDC_HAND, IDC_IBEAM,
        IDC_NO, IDC_SIZEALL, IDC_SIZENESW, IDC_SIZENS, IDC_SIZENWSE, IDC_SIZEWE, IDC_WAIT,
    };

    unsafe {
        let mut ci = CURSORINFO {
            cbSize: std::mem::size_of::<CURSORINFO>() as u32,
            ..Default::default()
        };
        if GetCursorInfo(&mut ci).is_err() || ci.hCursor.0.is_null() {
            return "basic";
        }
        let h = ci.hCursor;
        if LoadCursorW(None, IDC_IBEAM).ok() == Some(h) {
            return "text";
        }
        if LoadCursorW(None, IDC_HAND).ok() == Some(h) {
            return "click";
        }
        if LoadCursorW(None, IDC_SIZEWE).ok() == Some(h) {
            return "resize_ew";
        }
        if LoadCursorW(None, IDC_SIZENS).ok() == Some(h) {
            return "resize_ns";
        }
        if LoadCursorW(None, IDC_SIZENWSE).ok() == Some(h) {
            return "resize_nwse";
        }
        if LoadCursorW(None, IDC_SIZENESW).ok() == Some(h) {
            return "resize_nesw";
        }
        if LoadCursorW(None, IDC_SIZEALL).ok() == Some(h) {
            return "move";
        }
        if LoadCursorW(None, IDC_WAIT).ok() == Some(h)
            || LoadCursorW(None, IDC_APPSTARTING).ok() == Some(h)
        {
            return "wait";
        }
        if LoadCursorW(None, IDC_NO).ok() == Some(h) {
            return "forbidden";
        }
        if LoadCursorW(None, IDC_CROSS).ok() == Some(h) {
            return "precise";
        }
        "basic"
    }
}

#[cfg(not(windows))]
pub fn detect_cursor_shape() -> &'static str {
    "basic"
}

#[cfg(not(windows))]
fn send_mouse_abs(_x: f64, _y: f64, _display: &DisplayInfo) {}
#[cfg(not(windows))]
fn send_mouse_rel(_dx: i32, _dy: i32) {}
#[cfg(not(windows))]
fn send_mouse_button(_button: &str, _down: bool) {}
#[cfg(not(windows))]
fn send_mouse_wheel(_dx: i32, _dy: i32) {}
#[cfg(not(windows))]
fn send_key_code(_code: &str, _down: bool) {}
#[cfg(not(windows))]
fn send_unicode_text(_text: &str) {}

/// DOM KeyboardEvent.code -> (Windows Virtual-Key, is_extended)
fn dom_code_to_vk(code: &str) -> Option<(u16, bool)> {
    let pair = match code {
        // Letters A-Z
        "KeyA" => (0x41, false),
        "KeyB" => (0x42, false),
        "KeyC" => (0x43, false),
        "KeyD" => (0x44, false),
        "KeyE" => (0x45, false),
        "KeyF" => (0x46, false),
        "KeyG" => (0x47, false),
        "KeyH" => (0x48, false),
        "KeyI" => (0x49, false),
        "KeyJ" => (0x4A, false),
        "KeyK" => (0x4B, false),
        "KeyL" => (0x4C, false),
        "KeyM" => (0x4D, false),
        "KeyN" => (0x4E, false),
        "KeyO" => (0x4F, false),
        "KeyP" => (0x50, false),
        "KeyQ" => (0x51, false),
        "KeyR" => (0x52, false),
        "KeyS" => (0x53, false),
        "KeyT" => (0x54, false),
        "KeyU" => (0x55, false),
        "KeyV" => (0x56, false),
        "KeyW" => (0x57, false),
        "KeyX" => (0x58, false),
        "KeyY" => (0x59, false),
        "KeyZ" => (0x5A, false),

        // Digits 0-9
        "Digit0" => (0x30, false),
        "Digit1" => (0x31, false),
        "Digit2" => (0x32, false),
        "Digit3" => (0x33, false),
        "Digit4" => (0x34, false),
        "Digit5" => (0x35, false),
        "Digit6" => (0x36, false),
        "Digit7" => (0x37, false),
        "Digit8" => (0x38, false),
        "Digit9" => (0x39, false),

        // Function keys
        "F1" => (0x70, false),
        "F2" => (0x71, false),
        "F3" => (0x72, false),
        "F4" => (0x73, false),
        "F5" => (0x74, false),
        "F6" => (0x75, false),
        "F7" => (0x76, false),
        "F8" => (0x77, false),
        "F9" => (0x78, false),
        "F10" => (0x79, false),
        "F11" => (0x7A, false),
        "F12" => (0x7B, false),

        // Whitespace & Editing
        "Backspace" => (0x08, false),
        "Tab" => (0x09, false),
        "Enter" => (0x0D, false),
        "NumpadEnter" => (0x0D, true),
        "Escape" => (0x1B, false),
        "Space" => (0x20, false),
        "CapsLock" => (0x14, false),

        // Modifiers
        "ShiftLeft" => (0xA0, false),
        "ShiftRight" => (0xA1, false),
        "ControlLeft" => (0xA2, false),
        "ControlRight" => (0xA3, true),
        "AltLeft" => (0xA4, false),
        "AltRight" => (0xA5, true),
        "MetaLeft" => (0x5B, true),
        "MetaRight" => (0x5C, true),

        // Navigation (extended)
        "Insert" => (0x2D, true),
        "Delete" => (0x2E, true),
        "Home" => (0x24, true),
        "End" => (0x23, true),
        "PageUp" => (0x21, true),
        "PageDown" => (0x22, true),
        "ArrowLeft" => (0x25, true),
        "ArrowUp" => (0x26, true),
        "ArrowRight" => (0x27, true),
        "ArrowDown" => (0x28, true),
        "PrintScreen" => (0x2C, true),

        // Punctuation
        "Minus" => (0xBD, false),
        "Equal" => (0xBB, false),
        "BracketLeft" => (0xDB, false),
        "BracketRight" => (0xDD, false),
        "Backslash" => (0xDC, false),
        "Semicolon" => (0xBA, false),
        "Quote" => (0xDE, false),
        "Backquote" => (0xC0, false),
        "Comma" => (0xBC, false),
        "Period" => (0xBE, false),
        "Slash" => (0xBF, false),

        // Numpad
        "Numpad0" => (0x60, false),
        "Numpad1" => (0x61, false),
        "Numpad2" => (0x62, false),
        "Numpad3" => (0x63, false),
        "Numpad4" => (0x64, false),
        "Numpad5" => (0x65, false),
        "Numpad6" => (0x66, false),
        "Numpad7" => (0x67, false),
        "Numpad8" => (0x68, false),
        "Numpad9" => (0x69, false),
        "NumpadMultiply" => (0x6A, false),
        "NumpadAdd" => (0x6B, false),
        "NumpadSubtract" => (0x6D, false),
        "NumpadDecimal" => (0x6E, false),
        "NumpadDivide" => (0x6F, true),

        _ => return None,
    };
    Some(pair)
}

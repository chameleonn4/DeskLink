use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DisplayInfo {
    pub id: usize,
    pub name: String,
    /// 显示器 EDID 友好型号名（例如 "IG27QK"）
    #[serde(rename = "monitorModel", default)]
    pub monitor_model: String,
    /// 显示器硬件型号 ID / PNP ID（例如 "HKC2741"）
    #[serde(rename = "modelId", default)]
    pub model_id: String,
    /// Windows GDI 设备名（例如 "\\.\DISPLAY1"）
    #[serde(rename = "deviceName", default)]
    pub device_name: String,
    /// 当前刷新率（Hz，例如 240）
    #[serde(rename = "refreshHz", default)]
    pub refresh_hz: u32,
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
    pub primary: bool,
}

#[derive(Debug, Clone, Copy)]
pub struct VirtualDesktopBounds {
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
}

#[derive(Debug, Clone, Default)]
struct MonitorHardwareMeta {
    friendly_name: String,
    model_id: String,
}

/// 将 16 位 EDID 厂商代码解码为 3 字母 PNP 厂商代号（例如 HKC / DEL / AOC / SAM）
fn decode_edid_manufacturer(raw_be_or_le: u16) -> String {
    // Win32 DISPLAYCONFIG_TARGET_DEVICE_NAME.edidManufactureId 按大端字节序存放在低/高字节中
    let v = raw_be_or_le.swap_bytes();
    let c1 = (((v >> 10) & 0x1F) as u8).saturating_add(b'A').saturating_sub(1);
    let c2 = (((v >> 5) & 0x1F) as u8).saturating_add(b'A').saturating_sub(1);
    let c3 = ((v & 0x1F) as u8).saturating_add(b'A').saturating_sub(1);
    if c1.is_ascii_uppercase() && c2.is_ascii_uppercase() && c3.is_ascii_uppercase() {
        format!("{}{}{}", c1 as char, c2 as char, c3 as char)
    } else {
        String::new()
    }
}

/// 从 Windows 显示器设备路径（如 `\\?\DISPLAY#HKC2741#5&131b34d7&0&UID4353#{...}`）提取 PNP 型号 ID（`HKC2741`）
fn extract_pnp_id_from_device_path(path: &str) -> String {
    let upper = path.to_ascii_uppercase();
    if let Some(pos) = upper.find("DISPLAY#") {
        let rest = &path[pos + "DISPLAY#".len()..];
        if let Some(end) = rest.find('#') {
            let candidate = rest[..end].trim();
            if !candidate.is_empty() {
                return candidate.to_string();
            }
        }
    }
    String::new()
}

fn utf16_slice_to_string(slice: &[u16]) -> String {
    let end = slice.iter().position(|&c| c == 0).unwrap_or(slice.len());
    String::from_utf16_lossy(&slice[..end]).trim().to_string()
}

/// 通过 Win32 CCD (`QueryDisplayConfig`) 读取每个活跃 GDI 显示器对应的 EDID 型号名与硬件型号 ID
#[cfg(windows)]
fn query_monitor_hardware_map() -> HashMap<String, MonitorHardwareMeta> {
    use windows::Win32::Devices::Display::{
        DisplayConfigGetDeviceInfo, GetDisplayConfigBufferSizes, QueryDisplayConfig,
        DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME, DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME,
        DISPLAYCONFIG_DEVICE_INFO_HEADER, DISPLAYCONFIG_MODE_INFO, DISPLAYCONFIG_PATH_INFO,
        DISPLAYCONFIG_SOURCE_DEVICE_NAME, DISPLAYCONFIG_TARGET_DEVICE_NAME, QDC_ONLY_ACTIVE_PATHS,
    };

    let mut map = HashMap::new();
    let mut num_paths = 0u32;
    let mut num_modes = 0u32;

    let rc = unsafe {
        GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &mut num_paths, &mut num_modes)
    };
    if rc.0 != 0 || num_paths == 0 {
        return map;
    }

    let mut paths = vec![DISPLAYCONFIG_PATH_INFO::default(); num_paths as usize];
    let mut modes = vec![DISPLAYCONFIG_MODE_INFO::default(); num_modes as usize];
    let rc = unsafe {
        QueryDisplayConfig(
            QDC_ONLY_ACTIVE_PATHS,
            &mut num_paths,
            paths.as_mut_ptr(),
            &mut num_modes,
            modes.as_mut_ptr(),
            None,
        )
    };
    if rc.0 != 0 {
        return map;
    }

    for path in paths.iter().take(num_paths as usize) {
        let mut src_name = DISPLAYCONFIG_SOURCE_DEVICE_NAME {
            header: DISPLAYCONFIG_DEVICE_INFO_HEADER {
                r#type: DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME,
                size: std::mem::size_of::<DISPLAYCONFIG_SOURCE_DEVICE_NAME>() as u32,
                adapterId: path.sourceInfo.adapterId,
                id: path.sourceInfo.id,
            },
            ..Default::default()
        };
        if unsafe { DisplayConfigGetDeviceInfo(&mut src_name.header) } != 0 {
            continue;
        }
        let gdi_name = utf16_slice_to_string(&src_name.viewGdiDeviceName);
        if gdi_name.is_empty() {
            continue;
        }

        let mut target_name = DISPLAYCONFIG_TARGET_DEVICE_NAME {
            header: DISPLAYCONFIG_DEVICE_INFO_HEADER {
                r#type: DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME,
                size: std::mem::size_of::<DISPLAYCONFIG_TARGET_DEVICE_NAME>() as u32,
                adapterId: path.targetInfo.adapterId,
                id: path.targetInfo.id,
            },
            ..Default::default()
        };
        if unsafe { DisplayConfigGetDeviceInfo(&mut target_name.header) } != 0 {
            continue;
        }

        let friendly = utf16_slice_to_string(&target_name.monitorFriendlyDeviceName);
        let dev_path = utf16_slice_to_string(&target_name.monitorDevicePath);
        let mut model_id = extract_pnp_id_from_device_path(&dev_path);
        if model_id.is_empty() && target_name.edidManufactureId != 0 {
            let mfg = decode_edid_manufacturer(target_name.edidManufactureId);
            if !mfg.is_empty() {
                model_id = format!("{mfg}{:04X}", target_name.edidProductCodeId);
            }
        }

        map.insert(
            gdi_name,
            MonitorHardwareMeta {
                friendly_name: friendly,
                model_id,
            },
        );
    }

    map
}

#[cfg(windows)]
fn query_current_display_mode(gdi_device_name: &str) -> Option<(i32, i32, u32)> {
    use windows::core::PCWSTR;
    use windows::Win32::Graphics::Gdi::{EnumDisplaySettingsW, DEVMODEW, ENUM_CURRENT_SETTINGS};

    let wide: Vec<u16> = gdi_device_name
        .encode_utf16()
        .chain(std::iter::once(0))
        .collect();
    let mut dm = DEVMODEW {
        dmSize: std::mem::size_of::<DEVMODEW>() as u16,
        ..Default::default()
    };
    let ok = unsafe { EnumDisplaySettingsW(PCWSTR(wide.as_ptr()), ENUM_CURRENT_SETTINGS, &mut dm) }
        .as_bool();
    if ok && dm.dmPelsWidth > 0 && dm.dmPelsHeight > 0 {
        Some((
            dm.dmPelsWidth as i32,
            dm.dmPelsHeight as i32,
            dm.dmDisplayFrequency,
        ))
    } else {
        None
    }
}

#[cfg(windows)]
pub fn enumerate_displays() -> Vec<DisplayInfo> {
    use windows::Win32::Foundation::{BOOL, LPARAM, RECT};
    use windows::Win32::Graphics::Gdi::{
        EnumDisplayMonitors, GetMonitorInfoW, HDC, HMONITOR, MONITORINFOEXW,
    };

    unsafe extern "system" fn callback(
        hmonitor: HMONITOR,
        _hdc: HDC,
        _rect: *mut RECT,
        data: LPARAM,
    ) -> BOOL {
        let displays = &mut *(data.0 as *mut Vec<DisplayInfo>);
        let mut info = MONITORINFOEXW::default();
        info.monitorInfo.cbSize = std::mem::size_of::<MONITORINFOEXW>() as u32;
        if GetMonitorInfoW(hmonitor, &mut info.monitorInfo as *mut _ as *mut _).as_bool() {
            let r = info.monitorInfo.rcMonitor;
            let primary = (info.monitorInfo.dwFlags & 1) != 0; // MONITORINFOF_PRIMARY = 1
            let dev_name = utf16_slice_to_string(&info.szDevice);
            let id = displays.len();
            displays.push(DisplayInfo {
                id,
                name: String::new(),
                monitor_model: String::new(),
                model_id: String::new(),
                device_name: dev_name,
                refresh_hz: 60,
                left: r.left,
                top: r.top,
                width: (r.right - r.left).max(1),
                height: (r.bottom - r.top).max(1),
                primary,
            });
        }
        BOOL(1)
    }

    let mut displays: Vec<DisplayInfo> = Vec::new();
    unsafe {
        let _ = EnumDisplayMonitors(
            HDC::default(),
            None,
            Some(callback),
            LPARAM(&mut displays as *mut _ as isize),
        );
    }

    let hw_map = query_monitor_hardware_map();

    // 主显示器固定排在首位（id = 0），与 DXGI output_idx 默认顺序一致
    displays.sort_by_key(|d| (!d.primary, d.left, d.top));
    for (idx, d) in displays.iter_mut().enumerate() {
        d.id = idx;
        if let Some((w, h, hz)) = query_current_display_mode(&d.device_name) {
            d.width = w;
            d.height = h;
            if hz > 0 {
                d.refresh_hz = hz;
            }
        }
        if let Some(meta) = hw_map.get(&d.device_name) {
            d.monitor_model = meta.friendly_name.clone();
            d.model_id = meta.model_id.clone();
        }
        let short_dev = d
            .device_name
            .trim_start_matches(r"\\.\")
            .to_string();
        d.name = if !d.monitor_model.is_empty() {
            if d.primary {
                format!("{} (主显示器)", d.monitor_model)
            } else {
                format!("{} (副显示器 {})", d.monitor_model, idx + 1)
            }
        } else if d.primary {
            format!("主显示器 ({short_dev})")
        } else {
            format!("副显示器 {} ({short_dev})", idx + 1)
        };
    }

    if displays.is_empty() {
        displays.push(DisplayInfo {
            id: 0,
            name: "默认显示器".to_string(),
            monitor_model: String::new(),
            model_id: String::new(),
            device_name: r"\\.\DISPLAY1".to_string(),
            refresh_hz: 60,
            left: 0,
            top: 0,
            width: 1920,
            height: 1080,
            primary: true,
        });
    }
    displays
}

#[cfg(not(windows))]
pub fn enumerate_displays() -> Vec<DisplayInfo> {
    vec![DisplayInfo {
        id: 0,
        name: "Default Display".to_string(),
        monitor_model: String::new(),
        model_id: String::new(),
        device_name: "DISPLAY1".to_string(),
        refresh_hz: 60,
        left: 0,
        top: 0,
        width: 1920,
        height: 1080,
        primary: true,
    }]
}

/// 抓取某个显示器所需的定位信息
#[derive(Debug, Clone, PartialEq)]
pub struct CaptureTarget {
    /// 显示器所在显卡的 DXGI 序号，及其在该显卡上的输出序号
    pub adapter: usize,
    pub output: usize,
    /// AMD 显卡的 DXGI 序号，供 AMF 编码器使用（不一定是显示器所在的显卡）
    pub amd_adapter: Option<usize>,
    /// 在虚拟桌面中的物理像素区域
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
}

/// 将显示器 id 解析为抓屏目标。每次启动抓屏时重新解析，以适应插拔与主副屏切换
pub fn capture_target(display_id: usize) -> CaptureTarget {
    let displays = enumerate_displays();
    let d = displays.get(display_id).unwrap_or(&displays[0]);
    let (outputs, amd_adapter) = query_dxgi();
    make_capture_target(d, &outputs, amd_adapter)
}

/// DXGI 的输出顺序与本程序的显示器 id（主屏优先、从左到右）无关，必须按设备名匹配
fn make_capture_target(
    d: &DisplayInfo,
    outputs: &[DxgiOutput],
    amd_adapter: Option<usize>,
) -> CaptureTarget {
    let (adapter, output) = outputs
        .iter()
        .find(|(_, _, name)| *name == d.device_name)
        .map(|(a, o, _)| (*a, *o))
        .unwrap_or((0, d.id));
    CaptureTarget {
        adapter,
        output,
        amd_adapter,
        left: d.left,
        top: d.top,
        width: d.width,
        height: d.height,
    }
}

/// (显卡序号, 输出序号, GDI 设备名)
type DxgiOutput = (usize, usize, String);

/// 列出所有显卡的输出，以及首个 AMD 显卡的序号
#[cfg(windows)]
fn query_dxgi() -> (Vec<DxgiOutput>, Option<usize>) {
    use windows::Win32::Graphics::Dxgi::{CreateDXGIFactory1, IDXGIFactory1};

    const VENDOR_AMD: u32 = 0x1002;
    let mut list = Vec::new();
    let mut amd = None;
    unsafe {
        let Ok(factory) = CreateDXGIFactory1::<IDXGIFactory1>() else {
            return (list, amd);
        };
        let mut a = 0;
        while let Ok(adapter) = factory.EnumAdapters1(a) {
            if amd.is_none() && adapter.GetDesc1().is_ok_and(|d| d.VendorId == VENDOR_AMD) {
                amd = Some(a as usize);
            }
            let mut o = 0;
            while let Ok(output) = adapter.EnumOutputs(o) {
                if let Ok(desc) = output.GetDesc() {
                    list.push((
                        a as usize,
                        o as usize,
                        utf16_slice_to_string(&desc.DeviceName),
                    ));
                }
                o += 1;
            }
            a += 1;
        }
    }
    (list, amd)
}

#[cfg(not(windows))]
fn query_dxgi() -> (Vec<DxgiOutput>, Option<usize>) {
    (Vec::new(), None)
}

#[cfg(windows)]
pub fn virtual_desktop_bounds() -> VirtualDesktopBounds {
    use windows::Win32::UI::WindowsAndMessaging::{
        GetSystemMetrics, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN,
        SM_YVIRTUALSCREEN,
    };
    unsafe {
        VirtualDesktopBounds {
            left: GetSystemMetrics(SM_XVIRTUALSCREEN),
            top: GetSystemMetrics(SM_YVIRTUALSCREEN),
            width: GetSystemMetrics(SM_CXVIRTUALSCREEN).max(1),
            height: GetSystemMetrics(SM_CYVIRTUALSCREEN).max(1),
        }
    }
}

#[cfg(not(windows))]
pub fn virtual_desktop_bounds() -> VirtualDesktopBounds {
    VirtualDesktopBounds {
        left: 0,
        top: 0,
        width: 1920,
        height: 1080,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_extract_pnp_id_from_device_path() {
        let p = r"\\?\DISPLAY#HKC2741#5&131b34d7&0&UID4353#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}";
        assert_eq!(extract_pnp_id_from_device_path(p), "HKC2741");
    }

    #[test]
    fn test_capture_target_matches_by_device_name_not_order() {
        let mut d = enumerate_displays()[0].clone();
        d.id = 1;
        d.device_name = r"\\.\DISPLAY2".into();
        (d.left, d.top, d.width, d.height) = (-2560, 0, 2560, 1440);
        // 副屏接在第二块显卡的第一个输出上
        let outputs = vec![
            (0, 0, r"\\.\DISPLAY5".to_string()),
            (1, 0, r"\\.\DISPLAY2".to_string()),
            (1, 1, r"\\.\DISPLAY1".to_string()),
        ];
        let t = make_capture_target(&d, &outputs, None);
        assert_eq!((t.adapter, t.output, t.left, t.width), (1, 0, -2560, 2560));
        // DXGI 查不到时退回原有编号
        assert_eq!(make_capture_target(&d, &[], None).output, 1);
    }

    #[test]
    fn test_enumerate_displays_reads_monitor_model_and_resolution() {
        let list = enumerate_displays();
        assert!(!list.is_empty());
        let primary = &list[0];
        assert!(primary.width > 0 && primary.height > 0);
        assert!(primary.refresh_hz > 0);
        println!(
            "Detected primary display: name='{}', monitor_model='{}', model_id='{}', device='{}', {}x{} @ {}Hz",
            primary.name,
            primary.monitor_model,
            primary.model_id,
            primary.device_name,
            primary.width,
            primary.height,
            primary.refresh_hz
        );
    }
}

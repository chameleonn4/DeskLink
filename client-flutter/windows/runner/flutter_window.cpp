#include "flutter_window.h"

#include <imm.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "delta_updater.h"
#include "resource.h"

namespace {
constexpr UINT kTrayIconId = 1001;
constexpr UINT kWmTrayIcon = WM_APP + 101;
constexpr UINT kWmCapturedKey = WM_APP + 102;
constexpr UINT_PTR kMenuIdShow = 2001;
constexpr UINT_PTR kMenuIdExit = 2002;
FlutterWindow* g_active_flutter_window = nullptr;
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {
  g_active_flutter_window = this;
}

FlutterWindow::~FlutterWindow() {
  SetSystemKeyCapture(false);
  if (g_active_flutter_window == this) {
    g_active_flutter_window = nullptr;
  }
  RemoveTrayIcon();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  SetupTrayChannel();

  activate_instance_message_ =
      ::RegisterWindowMessageW(kActivateInstanceMessageName);
  taskbar_created_message_ = ::RegisterWindowMessageW(L"TaskbarCreated");
  if (activate_instance_message_ != 0) {
    // 允许低权限/普通权限的二次启动进程向已运行实例发送唤醒消息（穿透 UIPI）
    ::ChangeWindowMessageFilterEx(GetHandle(), activate_instance_message_,
                                  MSGFLT_ALLOW, nullptr);
  }
  if (taskbar_created_message_ != 0) {
    // 允许 Explorer 重启广播的 TaskbarCreated 穿透 UIPI，防止高权限下托盘图标丢失
    ::ChangeWindowMessageFilterEx(GetHandle(), taskbar_created_message_,
                                  MSGFLT_ALLOW, nullptr);
  }

  InitTrayIcon();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
    if (HWND hwnd = this->GetHandle()) {
      ::BringWindowToTop(hwnd);
      ::SetForegroundWindow(hwnd);
    }
  });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupTrayChannel() {
  tray_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.desklink/window_tray",
          &flutter::StandardMethodCodec::GetInstance());

  tray_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setCloseAction") {
          if (const auto* action = std::get_if<std::string>(call.arguments())) {
            minimize_to_tray_ = (*action != "exitApp");
            result->Success(flutter::EncodableValue(true));
            return;
          }
          result->Error("INVALID_ARGS", "Expected string close action");
          return;
        }
        if (call.method_name() == "setImeEnabled") {
          if (const auto* enabled = std::get_if<bool>(call.arguments())) {
            SetImeEnabled(*enabled);
            result->Success(flutter::EncodableValue(true));
            return;
          }
          result->Error("INVALID_ARGS", "Expected bool for setImeEnabled");
          return;
        }
        if (call.method_name() == "setFullscreen") {
          if (const auto* enabled = std::get_if<bool>(call.arguments())) {
            SetFullscreen(*enabled);
            result->Success(flutter::EncodableValue(true));
            return;
          }
          result->Error("INVALID_ARGS", "Expected bool for setFullscreen");
          return;
        }
        if (call.method_name() == "setRemoteSessionActive") {
          if (const auto* active = std::get_if<bool>(call.arguments())) {
            remote_session_active_ = *active;
            result->Success(flutter::EncodableValue(true));
            return;
          }
          result->Error("INVALID_ARGS",
                        "Expected bool for setRemoteSessionActive");
          return;
        }
        if (call.method_name() == "setSystemKeyCapture") {
          if (const auto* enabled = std::get_if<bool>(call.arguments())) {
            SetSystemKeyCapture(*enabled);
            result->Success(flutter::EncodableValue(true));
            return;
          }
          result->Error("INVALID_ARGS",
                        "Expected bool for setSystemKeyCapture");
          return;
        }
        if (call.method_name() == "launchDeltaUpdater") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (!args) {
            result->Error("INVALID_ARGS", "Expected map for launchDeltaUpdater");
            return;
          }
          auto get_str = [&](const char* key) -> std::string {
            auto it = args->find(flutter::EncodableValue(key));
            if (it == args->end()) return {};
            const auto* s = std::get_if<std::string>(&it->second);
            return s ? *s : std::string{};
          };
          auto utf8_to_wide = [](const std::string& utf8) -> std::wstring {
            if (utf8.empty()) return {};
            int n = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                          static_cast<int>(utf8.size()),
                                          nullptr, 0);
            if (n <= 0) return {};
            std::wstring w(static_cast<size_t>(n), L'\0');
            ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                  static_cast<int>(utf8.size()), &w[0], n);
            return w;
          };
          std::wstring updater_exe = utf8_to_wide(get_str("updaterExe"));
          std::wstring job_path = utf8_to_wide(get_str("jobPath"));
          bool require_admin = false;
          auto admin_it = args->find(flutter::EncodableValue("requireAdmin"));
          if (admin_it != args->end()) {
            if (const auto* b = std::get_if<bool>(&admin_it->second)) {
              require_admin = *b;
            }
          }
          if (updater_exe.empty() || job_path.empty()) {
            result->Error("INVALID_ARGS", "Missing updaterExe or jobPath");
            return;
          }
          std::string err;
          if (desklink::LaunchNativeDeltaUpdater(updater_exe, job_path,
                                                 require_admin, &err)) {
            result->Success(flutter::EncodableValue(true));
          } else {
            result->Error("LAUNCH_FAILED", err);
          }
          return;
        }
        if (call.method_name() == "exitApp") {
          force_exit_ = true;
          SetSystemKeyCapture(false);
          RemoveTrayIcon();
          DestroyWindow(GetHandle());
          result->Success(flutter::EncodableValue(true));
          return;
        }
        result->NotImplemented();
      });
}

void FlutterWindow::SetImeEnabled(bool enabled) {
  const DWORD flags = enabled ? IACE_DEFAULT : 0;
  if (HWND top_hwnd = GetHandle()) {
    ::ImmAssociateContextEx(top_hwnd, nullptr, flags);
  }
  if (flutter_controller_ && flutter_controller_->view()) {
    if (HWND view_hwnd = flutter_controller_->view()->GetNativeWindow()) {
      ::ImmAssociateContextEx(view_hwnd, nullptr, flags);
    }
  }
}

void FlutterWindow::SetFullscreen(bool enabled) {
  HWND hwnd = GetHandle();
  if (!hwnd || is_fullscreen_ == enabled) return;

  if (enabled) {
    saved_window_style_ = ::GetWindowLongW(hwnd, GWL_STYLE);
    saved_window_ex_style_ = ::GetWindowLongW(hwnd, GWL_EXSTYLE);
    saved_placement_.length = sizeof(WINDOWPLACEMENT);
    ::GetWindowPlacement(hwnd, &saved_placement_);

    HMONITOR monitor = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (::GetMonitorInfoW(monitor, &mi)) {
      ::SetWindowLongW(
          hwnd, GWL_STYLE,
          (saved_window_style_ & ~WS_OVERLAPPEDWINDOW) | WS_POPUP | WS_VISIBLE);
      ::SetWindowLongW(
          hwnd, GWL_EXSTYLE,
          saved_window_ex_style_ & ~(WS_EX_DLGMODALFRAME | WS_EX_WINDOWEDGE |
                                     WS_EX_CLIENTEDGE | WS_EX_STATICEDGE));
      ::SetWindowPos(hwnd, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top,
                     mi.rcMonitor.right - mi.rcMonitor.left,
                     mi.rcMonitor.bottom - mi.rcMonitor.top,
                     SWP_NOOWNERZORDER | SWP_FRAMECHANGED | SWP_SHOWWINDOW);
      is_fullscreen_ = true;
    }
  } else {
    ::SetWindowLongW(hwnd, GWL_STYLE, saved_window_style_);
    ::SetWindowLongW(hwnd, GWL_EXSTYLE, saved_window_ex_style_);
    ::SetWindowPlacement(hwnd, &saved_placement_);
    ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                       SWP_FRAMECHANGED);
    is_fullscreen_ = false;
  }
  if (flutter_controller_) {
    flutter_controller_->ForceRedraw();
  }
}

void FlutterWindow::SetSystemKeyCapture(bool enabled) {
  system_key_capture_ = enabled;
  if (enabled) {
    if (!keyboard_hook_) {
      keyboard_hook_ = ::SetWindowsHookExW(
          WH_KEYBOARD_LL, LowLevelKeyboardProc, ::GetModuleHandleW(nullptr), 0);
    }
  } else {
    if (keyboard_hook_) {
      ::UnhookWindowsHookEx(keyboard_hook_);
      keyboard_hook_ = nullptr;
    }
  }
}

LRESULT CALLBACK FlutterWindow::LowLevelKeyboardProc(int nCode, WPARAM wParam,
                                                     LPARAM lParam) {
  if (nCode == HC_ACTION && g_active_flutter_window &&
      g_active_flutter_window->system_key_capture_) {
    const auto* kb = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lParam);
    if (kb && (kb->flags & LLKHF_INJECTED) == 0 &&
        (kb->vkCode == VK_LWIN || kb->vkCode == VK_RWIN)) {
      HWND self = g_active_flutter_window->GetHandle();
      HWND fg = ::GetForegroundWindow();
      if (self && (fg == self || (fg && ::IsChild(self, fg)))) {
        const bool is_down =
            (wParam == WM_KEYDOWN || wParam == WM_SYSKEYDOWN);
        ::PostMessageW(self, kWmCapturedKey, static_cast<WPARAM>(kb->vkCode),
                       static_cast<LPARAM>(is_down ? 1 : 0));
        // 拦截本地 Windows Shell 响应，使 Win 键及其组合键仅作用于远端被控电脑
        return 1;
      }
    }
  }
  return ::CallNextHookEx(nullptr, nCode, wParam, lParam);
}

void FlutterWindow::InitTrayIcon() {
  if (tray_added_) return;
  HWND hwnd = GetHandle();
  if (!hwnd) return;

  if (tray_icon_owned_ && tray_data_.hIcon) {
    ::DestroyIcon(tray_data_.hIcon);
    tray_data_.hIcon = nullptr;
    tray_icon_owned_ = false;
  }

  ZeroMemory(&tray_data_, sizeof(tray_data_));
  tray_data_.cbSize = sizeof(NOTIFYICONDATAW);
  tray_data_.hWnd = hwnd;
  tray_data_.uID = kTrayIconId;
  tray_data_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_data_.uCallbackMessage = kWmTrayIcon;
  tray_data_.hIcon = static_cast<HICON>(LoadImageW(
      GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON),
      LR_DEFAULTCOLOR));
  if (tray_data_.hIcon) {
    tray_icon_owned_ = true;
  } else {
    tray_data_.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
    tray_icon_owned_ = false;
  }
  wcsncpy_s(tray_data_.szTip, L"DeskLink 远程控制", _TRUNCATE);

  if (Shell_NotifyIconW(NIM_ADD, &tray_data_)) {
    tray_added_ = true;
  } else if (tray_icon_owned_ && tray_data_.hIcon) {
    ::DestroyIcon(tray_data_.hIcon);
    tray_data_.hIcon = nullptr;
    tray_icon_owned_ = false;
  }
}

void FlutterWindow::RemoveTrayIcon() {
  if (tray_added_) {
    Shell_NotifyIconW(NIM_DELETE, &tray_data_);
    tray_added_ = false;
  }
  if (tray_icon_owned_ && tray_data_.hIcon) {
    ::DestroyIcon(tray_data_.hIcon);
    tray_data_.hIcon = nullptr;
    tray_icon_owned_ = false;
  }
}

void FlutterWindow::RestoreFromTray() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  // 临时置顶再取消置顶，确保从后台托盘或二次启动唤醒时可靠切到最前
  ::SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
  ::SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
  ::BringWindowToTop(hwnd);
  ::SetForegroundWindow(hwnd);
  if (flutter_controller_) {
    flutter_controller_->ForceRedraw();
  }
}

void FlutterWindow::ShowTrayContextMenu() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;

  HMENU menu = CreatePopupMenu();
  if (!menu) return;

  AppendMenuW(menu, MF_STRING, kMenuIdShow, L"显示 DeskLink 主窗口");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuIdExit, L"退出 DeskLink");

  POINT pt;
  GetCursorPos(&pt);
  // Win32 托盘菜单规范：先置前窗口，点击菜单外部才能正确自动关闭菜单
  SetForegroundWindow(hwnd);
  UINT cmd = TrackPopupMenuEx(
      menu, TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY, pt.x, pt.y, hwnd,
      nullptr);
  PostMessageW(hwnd, WM_NULL, 0, 0);
  DestroyMenu(menu);

  if (cmd == kMenuIdShow) {
    RestoreFromTray();
  } else if (cmd == kMenuIdExit) {
    force_exit_ = true;
    RemoveTrayIcon();
    DestroyWindow(hwnd);
  }
}

void FlutterWindow::OnDestroy() {
  SetSystemKeyCapture(false);
  if (is_fullscreen_) {
    SetFullscreen(false);
  }
  RemoveTrayIcon();
  tray_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // 远控会话中点击窗口右上角最大化按钮（或双击标题栏）时，自动进入真全屏压住本地任务栏
  if (message == WM_SYSCOMMAND && remote_session_active_ && !is_fullscreen_ &&
      (wparam & 0xFFF0) == SC_MAXIMIZE) {
    SetFullscreen(true);
    if (tray_channel_) {
      tray_channel_->InvokeMethod(
          "onFullscreenChanged",
          std::make_unique<flutter::EncodableValue>(true));
    }
    return 0;
  }

  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (activate_instance_message_ != 0 &&
      message == activate_instance_message_) {
    RestoreFromTray();
    return 0;
  }

  if (taskbar_created_message_ != 0 && message == taskbar_created_message_) {
    // Explorer 重启后自动重新注册唯一托盘图标，避免托盘丢失
    tray_added_ = false;
    InitTrayIcon();
    return 0;
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_ENDSESSION:
      if (wparam) {
        force_exit_ = true;
        RemoveTrayIcon();
      }
      break;
    case WM_CLOSE:
      if (minimize_to_tray_ && !force_exit_) {
        InitTrayIcon();
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      RemoveTrayIcon();
      break;
    case kWmCapturedKey: {
      if (tray_channel_) {
        const std::string code =
            (wparam == VK_RWIN) ? "MetaRight" : "MetaLeft";
        const bool is_down = (lparam != 0);
        flutter::EncodableMap args;
        args[flutter::EncodableValue("code")] = flutter::EncodableValue(code);
        args[flutter::EncodableValue("down")] =
            flutter::EncodableValue(is_down);
        tray_channel_->InvokeMethod(
            "onCapturedKey",
            std::make_unique<flutter::EncodableValue>(args));
      }
      return 0;
    }
    case kWmTrayIcon: {
      UINT event_msg = LOWORD(lparam);
      if (event_msg == WM_LBUTTONUP || event_msg == WM_LBUTTONDBLCLK) {
        RestoreFromTray();
        return 0;
      }
      if (event_msg == WM_RBUTTONUP || event_msg == WM_CONTEXTMENU) {
        ShowTrayContextMenu();
        return 0;
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <shellapi.h>

#include <memory>

#include "win32_window.h"

// A window that hosts a Flutter view with native Windows system tray support.
class FlutterWindow : public Win32Window {
 public:
  static constexpr const wchar_t kWindowTitle[] = L"DeskLink";
  static constexpr const wchar_t kSingleInstanceMutexName[] =
      L"Local\\com.desklink.client.single_instance";
  static constexpr const wchar_t kActivateInstanceMessageName[] =
      L"com.desklink.client.activate_instance";

  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  static LRESULT CALLBACK LowLevelKeyboardProc(int nCode, WPARAM wParam,
                                               LPARAM lParam);
  void SetupTrayChannel();
  void SetImeEnabled(bool enabled);
  void SetFullscreen(bool enabled);
  void SetSystemKeyCapture(bool enabled);
  void InitTrayIcon();
  void RemoveTrayIcon();
  void RestoreFromTray();
  void ShowTrayContextMenu();

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      tray_channel_;

  NOTIFYICONDATAW tray_data_{};
  bool tray_added_ = false;
  bool tray_icon_owned_ = false;
  bool minimize_to_tray_ = true;  // 默认最小化至托盘
  bool force_exit_ = false;
  bool is_fullscreen_ = false;
  bool remote_session_active_ = false;
  LONG saved_window_style_ = 0;
  LONG saved_window_ex_style_ = 0;
  WINDOWPLACEMENT saved_placement_{};
  bool system_key_capture_ = false;
  HHOOK keyboard_hook_ = nullptr;
  UINT activate_instance_message_ = 0;
  UINT taskbar_created_message_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_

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
  void SetupTrayChannel();
  void SetImeEnabled(bool enabled);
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
  UINT activate_instance_message_ = 0;
  UINT taskbar_created_message_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_

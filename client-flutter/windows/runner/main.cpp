#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

class ScopedHandle {
 public:
  explicit ScopedHandle(HANDLE handle) : handle_(handle) {}
  ~ScopedHandle() {
    if (handle_ != nullptr && handle_ != INVALID_HANDLE_VALUE) {
      ::CloseHandle(handle_);
    }
  }
  ScopedHandle(const ScopedHandle&) = delete;
  ScopedHandle& operator=(const ScopedHandle&) = delete;

 private:
  HANDLE handle_;
};

// 查找已运行的 DeskLink 主窗口并发送唤醒消息，将其从托盘/后台切到前台
void ActivateExistingInstance() {
  const UINT activate_msg =
      ::RegisterWindowMessageW(FlutterWindow::kActivateInstanceMessageName);
  HWND existing = nullptr;
  for (int attempt = 0; attempt < 10; ++attempt) {
    existing = ::FindWindowW(Win32Window::kWindowClassName, nullptr);
    if (!existing) {
      // 兼容旧版默认类名，防止升级过渡期漏唤醒
      existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW",
                               FlutterWindow::kWindowTitle);
    }
    if (existing != nullptr) {
      break;
    }
    ::Sleep(50);
  }

  if (existing == nullptr) {
    return;
  }

  DWORD existing_pid = 0;
  ::GetWindowThreadProcessId(existing, &existing_pid);
  if (existing_pid != 0) {
    ::AllowSetForegroundWindow(existing_pid);
  }

  if (activate_msg != 0) {
    ::PostMessageW(existing, activate_msg, 0, 0);
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // 单实例互斥锁：同一用户会话内只允许运行一个 DeskLink 客户端进程，
  // 再次启动时直接唤醒已有窗口，彻底避免重复后台进程与多个托盘图标。
  HANDLE raw_mutex = ::CreateMutexW(
      nullptr, FALSE, FlutterWindow::kSingleInstanceMutexName);
  const DWORD mutex_error = ::GetLastError();
  ScopedHandle single_instance_mutex(raw_mutex);

  if ((raw_mutex != nullptr && mutex_error == ERROR_ALREADY_EXISTS) ||
      (raw_mutex == nullptr && mutex_error == ERROR_ACCESS_DENIED)) {
    ActivateExistingInstance();
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(FlutterWindow::kWindowTitle, origin, size)) {
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}

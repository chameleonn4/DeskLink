#include <windows.h>

#include <string>

#include "delta_updater.h"

// 独立零外部 DLL 依赖的 Win32 原生增量更新器（desklink_updater.exe）
// 仅依赖 Windows 系统库（kernel32 / user32 / shell32 / advapi32），可复制到 %TEMP% 独立运行并安全覆盖整个安装目录。
int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t* command_line, _In_ int show_command) {
  std::wstring job_path;
  if (!desklink::ParseApplyDeltaCommandLine(command_line, &job_path)) {
    return 1;
  }
  return desklink::RunNativeDeltaUpdater(job_path);
}

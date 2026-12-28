#ifndef RUNNER_DELTA_UPDATER_H_
#define RUNNER_DELTA_UPDATER_H_

#include <windows.h>

#include <string>

namespace desklink {

// 检测命令行是否包含 --apply-delta <job_path>；若包含返回 true 并填入 job_path。
bool ParseApplyDeltaCommandLine(const wchar_t* command_line,
                                std::wstring* out_job_path);

// 以原生 Win32 C++ 执行增量文件覆盖、注册表版本刷新与降权拉起新版客户端（零 PowerShell）。
int RunNativeDeltaUpdater(const std::wstring& job_path);

// 从主客户端拉起临时副本 updater_exe 执行 --apply-delta；require_admin 时通过原生 UAC (runas) 提权。
// 成功返回 true，失败或用户取消 UAC 返回 false 并填充 out_error（UTF-8）。
bool LaunchNativeDeltaUpdater(const std::wstring& updater_exe_path,
                              const std::wstring& job_path,
                              bool require_admin,
                              std::string* out_error);

}  // namespace desklink

#endif  // RUNNER_DELTA_UPDATER_H_

#include "delta_updater.h"

#include <shellapi.h>
#include <shlobj.h>
#include <tlhelp32.h>

#include <algorithm>
#include <cstdio>
#include <cwctype>
#include <string>
#include <vector>

namespace desklink {

namespace {

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  int needed = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                     static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return {};
  std::wstring wide(static_cast<size_t>(needed), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        &wide[0], needed);
  return wide;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return {};
  int needed = ::WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                     static_cast<int>(wide.size()), nullptr, 0,
                                     nullptr, nullptr);
  if (needed <= 0) return {};
  std::string utf8(static_cast<size_t>(needed), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                        &utf8[0], needed, nullptr, nullptr);
  return utf8;
}

std::wstring ToLowerWide(std::wstring s) {
  std::transform(s.begin(), s.end(), s.begin(),
                 [](wchar_t c) { return static_cast<wchar_t>(towlower(c)); });
  return s;
}

std::wstring TrimCrLf(std::wstring s) {
  while (!s.empty() && (s.back() == L'\r' || s.back() == L'\n')) {
    s.pop_back();
  }
  return s;
}

void AppendLogLine(const std::wstring& log_path, const std::string& line) {
  if (log_path.empty()) return;
  HANDLE h = ::CreateFileW(log_path.c_str(), FILE_APPEND_DATA,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return;
  SYSTEMTIME st{};
  ::GetLocalTime(&st);
  char prefix[32];
  snprintf(prefix, sizeof(prefix), "[%02u:%02u:%02u] ", st.wHour, st.wMinute,
           st.wSecond);
  std::string full = std::string(prefix) + line + "\r\n";
  DWORD written = 0;
  ::WriteFile(h, full.data(), static_cast<DWORD>(full.size()), &written,
              nullptr);
  ::CloseHandle(h);
}

void ResetLogFile(const std::wstring& log_path) {
  if (log_path.empty()) return;
  HANDLE h = ::CreateFileW(log_path.c_str(), GENERIC_WRITE,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return;
  const unsigned char bom[3] = {0xEF, 0xBB, 0xBF};
  const char header[] = "=== DeskLink Native Win32 Delta Update ===\r\n";
  DWORD written = 0;
  ::WriteFile(h, bom, sizeof(bom), &written, nullptr);
  ::WriteFile(h, header, static_cast<DWORD>(sizeof(header) - 1), &written,
              nullptr);
  ::CloseHandle(h);
}

bool IsProcessNameRunning(const wchar_t* target_name_lower, DWORD skip_pid) {
  HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap == INVALID_HANDLE_VALUE) return false;
  PROCESSENTRY32W pe{};
  pe.dwSize = sizeof(pe);
  bool found = false;
  if (::Process32FirstW(snap, &pe)) {
    do {
      if (pe.th32ProcessID == skip_pid) continue;
      if (ToLowerWide(pe.szExeFile) == target_name_lower) {
        found = true;
        break;
      }
    } while (::Process32NextW(snap, &pe));
  }
  ::CloseHandle(snap);
  return found;
}

void TerminateProcessesByName(const wchar_t* target_name_lower,
                              DWORD skip_pid) {
  HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap == INVALID_HANDLE_VALUE) return;
  PROCESSENTRY32W pe{};
  pe.dwSize = sizeof(pe);
  if (::Process32FirstW(snap, &pe)) {
    do {
      if (pe.th32ProcessID == skip_pid) continue;
      if (ToLowerWide(pe.szExeFile) == target_name_lower) {
        HANDLE proc =
            ::OpenProcess(PROCESS_TERMINATE | SYNCHRONIZE, FALSE,
                          pe.th32ProcessID);
        if (proc) {
          ::TerminateProcess(proc, 0);
          ::WaitForSingleObject(proc, 2000);
          ::CloseHandle(proc);
        }
      }
    } while (::Process32NextW(snap, &pe));
  }
  ::CloseHandle(snap);
}

void EnsureParentDirectories(const std::wstring& file_path) {
  size_t slash = file_path.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return;
  std::wstring dir = file_path.substr(0, slash);
  ::SHCreateDirectoryExW(nullptr, dir.c_str(), nullptr);
}

void RemoveDirectoryRecursive(const std::wstring& dir_path) {
  if (dir_path.empty()) return;
  WIN32_FIND_DATAW fd{};
  std::wstring pattern = dir_path + L"\\*";
  HANDLE hFind = ::FindFirstFileW(pattern.c_str(), &fd);
  if (hFind == INVALID_HANDLE_VALUE) return;
  do {
    if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) {
      continue;
    }
    std::wstring child = dir_path + L"\\" + fd.cFileName;
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      RemoveDirectoryRecursive(child);
    } else {
      ::SetFileAttributesW(child.c_str(), FILE_ATTRIBUTE_NORMAL);
      ::DeleteFileW(child.c_str());
    }
  } while (::FindNextFileW(hFind, &fd));
  ::FindClose(hFind);
  ::RemoveDirectoryW(dir_path.c_str());
}

void UpdateUninstallRegistryVersion(const std::wstring& version) {
  if (version.empty()) return;
  constexpr const wchar_t* kSubKey =
      L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\"
      L"{8E2D7D5B-9A41-4F2A-B73E-6B1C45F1D902}_is1";
  std::wstring display_name = L"DeskLink 远程控制 (" + version + L")";

  for (HKEY root : {HKEY_LOCAL_MACHINE, HKEY_CURRENT_USER}) {
    HKEY key = nullptr;
    if (::RegOpenKeyExW(root, kSubKey, 0, KEY_SET_VALUE, &key) ==
        ERROR_SUCCESS) {
      ::RegSetValueExW(
          key, L"DisplayVersion", 0, REG_SZ,
          reinterpret_cast<const BYTE*>(version.c_str()),
          static_cast<DWORD>((version.size() + 1) * sizeof(wchar_t)));
      ::RegSetValueExW(
          key, L"DisplayName", 0, REG_SZ,
          reinterpret_cast<const BYTE*>(display_name.c_str()),
          static_cast<DWORD>((display_name.size() + 1) * sizeof(wchar_t)));
      ::RegCloseKey(key);
    }
  }
}

// 尝试借用桌面 Shell (explorer.exe) 令牌以原登录用户（非提权）身份启动新版客户端，
// 避免 UAC 提权后子进程无法弹到前台或落入管理员配置目录。
bool LaunchViaDesktopShellToken(const std::wstring& exe_path,
                                const std::wstring& work_dir,
                                const std::wstring& log_path) {
  HWND shell_wnd = ::GetShellWindow();
  if (!shell_wnd) return false;
  DWORD shell_pid = 0;
  ::GetWindowThreadProcessId(shell_wnd, &shell_pid);
  if (shell_pid == 0) return false;

  HANDLE shell_proc =
      ::OpenProcess(PROCESS_QUERY_INFORMATION, FALSE, shell_pid);
  if (!shell_proc) {
    shell_proc =
        ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, shell_pid);
  }
  if (!shell_proc) return false;

  HANDLE shell_token = nullptr;
  BOOL ok = ::OpenProcessToken(shell_proc, TOKEN_DUPLICATE, &shell_token);
  ::CloseHandle(shell_proc);
  if (!ok || !shell_token) return false;

  HANDLE primary_token = nullptr;
  ok = ::DuplicateTokenEx(
      shell_token,
      TOKEN_QUERY | TOKEN_ASSIGN_PRIMARY | TOKEN_DUPLICATE |
          TOKEN_ADJUST_DEFAULT | TOKEN_ADJUST_SESSIONID,
      nullptr, SecurityImpersonation, TokenPrimary, &primary_token);
  ::CloseHandle(shell_token);
  if (!ok || !primary_token) return false;

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = SW_SHOWNORMAL;
  PROCESS_INFORMATION pi{};
  std::wstring cmd_line = L"\"" + exe_path + L"\"";

  BOOL created = ::CreateProcessWithTokenW(
      primary_token, LOGON_WITH_PROFILE, exe_path.c_str(), &cmd_line[0],
      CREATE_NEW_PROCESS_GROUP, nullptr, work_dir.c_str(), &si, &pi);
  DWORD err = ::GetLastError();
  ::CloseHandle(primary_token);

  if (created) {
    AppendLogLine(log_path, "relaunched via CreateProcessWithTokenW (pid=" +
                                std::to_string(pi.dwProcessId) + ")");
    ::CloseHandle(pi.hThread);
    ::CloseHandle(pi.hProcess);
    return true;
  }
  AppendLogLine(log_path, "CreateProcessWithTokenW fallback (err=" +
                              std::to_string(err) + ")");
  return false;
}

bool LaunchClientReliably(const std::wstring& exe_path,
                          const std::wstring& work_dir,
                          const std::wstring& log_path) {
  if (LaunchViaDesktopShellToken(exe_path, work_dir, log_path)) {
    return true;
  }

  // 回退 1：ShellExecuteW(open)
  HINSTANCE res = ::ShellExecuteW(nullptr, L"open", exe_path.c_str(), nullptr,
                                  work_dir.c_str(), SW_SHOWNORMAL);
  if (reinterpret_cast<INT_PTR>(res) > 32) {
    AppendLogLine(log_path, "relaunched via ShellExecuteW");
    return true;
  }

  // 回退 2：直接 CreateProcessW
  STARTUPINFOW si{};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = SW_SHOWNORMAL;
  PROCESS_INFORMATION pi{};
  std::wstring cmd_line = L"\"" + exe_path + L"\"";
  if (::CreateProcessW(exe_path.c_str(), &cmd_line[0], nullptr, nullptr, FALSE,
                       CREATE_NEW_PROCESS_GROUP, nullptr, work_dir.c_str(), &si,
                       &pi)) {
    AppendLogLine(log_path, "relaunched via CreateProcessW (pid=" +
                                std::to_string(pi.dwProcessId) + ")");
    ::CloseHandle(pi.hThread);
    ::CloseHandle(pi.hProcess);
    return true;
  }
  AppendLogLine(log_path, "all relaunch methods failed (err=" +
                              std::to_string(::GetLastError()) + ")");
  return false;
}

struct DeltaUpdateJob {
  DWORD client_pid = 0;
  std::wstring install_dir;
  std::wstring stage_dir;
  std::wstring log_path;
  std::wstring version;
  bool relaunch = true;
  std::vector<std::wstring> files;
};

bool LoadJobFile(const std::wstring& job_path, DeltaUpdateJob* out_job) {
  HANDLE h = ::CreateFileW(job_path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                           nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                           nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER size{};
  if (!::GetFileSizeEx(h, &size) || size.QuadPart <= 0 ||
      size.QuadPart > 4 * 1024 * 1024) {
    ::CloseHandle(h);
    return false;
  }
  std::string raw(static_cast<size_t>(size.QuadPart), '\0');
  DWORD read_bytes = 0;
  BOOL ok = ::ReadFile(h, &raw[0], static_cast<DWORD>(raw.size()), &read_bytes,
                       nullptr);
  ::CloseHandle(h);
  if (!ok) return false;
  raw.resize(read_bytes);

  // 跳过可选 UTF-8 BOM
  size_t pos = 0;
  if (raw.size() >= 3 && static_cast<unsigned char>(raw[0]) == 0xEF &&
      static_cast<unsigned char>(raw[1]) == 0xBB &&
      static_cast<unsigned char>(raw[2]) == 0xBF) {
    pos = 3;
  }

  while (pos < raw.size()) {
    size_t nl = raw.find('\n', pos);
    std::string line = (nl == std::string::npos) ? raw.substr(pos)
                                                 : raw.substr(pos, nl - pos);
    pos = (nl == std::string::npos) ? raw.size() : nl + 1;
    std::wstring wline = TrimCrLf(Utf8ToWide(line));
    if (wline.empty()) continue;

    size_t eq = wline.find(L'=');
    if (eq == std::wstring::npos) continue;
    std::wstring key = wline.substr(0, eq);
    std::wstring val = wline.substr(eq + 1);

    if (key == L"pid") {
      out_job->client_pid = static_cast<DWORD>(_wtoi(val.c_str()));
    } else if (key == L"installDir") {
      out_job->install_dir = val;
    } else if (key == L"stageDir") {
      out_job->stage_dir = val;
    } else if (key == L"logPath") {
      out_job->log_path = val;
    } else if (key == L"version") {
      out_job->version = val;
    } else if (key == L"relaunch") {
      out_job->relaunch = (val != L"0" && val != L"false");
    } else if (key == L"file") {
      if (!val.empty()) {
        out_job->files.push_back(val);
      }
    }
  }
  return !out_job->install_dir.empty() && !out_job->stage_dir.empty();
}

}  // namespace

bool ParseApplyDeltaCommandLine(const wchar_t* command_line,
                                std::wstring* out_job_path) {
  if (!command_line || !out_job_path) return false;
  int argc = 0;
  LPWSTR* argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (!argv) return false;
  bool found = false;
  for (int i = 1; i + 1 < argc; ++i) {
    if (wcscmp(argv[i], L"--apply-delta") == 0) {
      *out_job_path = argv[i + 1];
      found = !out_job_path->empty();
      break;
    }
  }
  ::LocalFree(argv);
  return found;
}

int RunNativeDeltaUpdater(const std::wstring& job_path) {
  DeltaUpdateJob job;
  if (!LoadJobFile(job_path, &job)) {
    return 1;
  }

  ResetLogFile(job.log_path);
  AppendLogLine(job.log_path,
                "installDir=" + WideToUtf8(job.install_dir) +
                    " version=" + WideToUtf8(job.version) +
                    " files=" + std::to_string(job.files.size()));

  const DWORD self_pid = ::GetCurrentProcessId();

  // 1. 等待主客户端进程平滑退出
  if (job.client_pid != 0 && job.client_pid != self_pid) {
    HANDLE old_proc = ::OpenProcess(SYNCHRONIZE, FALSE, job.client_pid);
    if (old_proc) {
      AppendLogLine(job.log_path,
                    "waiting for old pid=" + std::to_string(job.client_pid));
      ::WaitForSingleObject(old_proc, 10000);
      ::CloseHandle(old_proc);
    }
  }

  // 2. 确保所有占用目标目录文件的旧进程均已彻底退出（跳过自身）
  if (job.relaunch) {
    TerminateProcessesByName(L"desklink_client.exe", self_pid);
    TerminateProcessesByName(L"desklink-host.exe", self_pid);
    TerminateProcessesByName(L"ffmpeg.exe", self_pid);
    for (int i = 0; i < 20; ++i) {
      if (!IsProcessNameRunning(L"desklink_client.exe", self_pid)) break;
      ::Sleep(200);
    }
    ::Sleep(300);
  }

  // 3. 逐个复制新版本差异文件（带重试，防止防病毒扫描或句柄释放延迟）
  for (const auto& rel : job.files) {
    std::wstring rel_win = rel;
    std::replace(rel_win.begin(), rel_win.end(), L'/', L'\\');
    std::wstring src = job.stage_dir + L"\\" + rel_win;
    std::wstring dst = job.install_dir + L"\\" + rel_win;

    if (::GetFileAttributesW(src.c_str()) == INVALID_FILE_ATTRIBUTES) {
      AppendLogLine(job.log_path, "WARN missing staged file: " + WideToUtf8(rel_win));
      continue;
    }

    EnsureParentDirectories(dst);
    bool copied = false;
    DWORD last_err = 0;
    for (int attempt = 0; attempt < 20; ++attempt) {
      ::SetFileAttributesW(dst.c_str(), FILE_ATTRIBUTE_NORMAL);
      if (::CopyFileW(src.c_str(), dst.c_str(), FALSE)) {
        copied = true;
        break;
      }
      last_err = ::GetLastError();
      ::Sleep(250);
    }
    if (!copied) {
      AppendLogLine(job.log_path, "ERROR copy failed: " + WideToUtf8(rel_win) +
                                      " err=" + std::to_string(last_err));
      return 2;
    }
    AppendLogLine(job.log_path, "updated " + WideToUtf8(rel_win));
  }

  // 4. 更新 Windows「应用与功能」版本号
  if (job.relaunch) {
    UpdateUninstallRegistryVersion(job.version);
  }

  // 5. 清理临时解压目录（保留日志供排查）
  RemoveDirectoryRecursive(job.stage_dir);

  // 6. 自动降权拉起新版客户端
  if (job.relaunch) {
    std::wstring client_exe = job.install_dir + L"\\desklink_client.exe";
    if (::GetFileAttributesW(client_exe.c_str()) != INVALID_FILE_ATTRIBUTES) {
      ::Sleep(300);
      LaunchClientReliably(client_exe, job.install_dir, job.log_path);
    } else {
      AppendLogLine(job.log_path, "ERROR client exe missing after update");
    }
  }

  AppendLogLine(job.log_path, "DONE");
  return 0;
}

bool LaunchNativeDeltaUpdater(const std::wstring& updater_exe_path,
                              const std::wstring& job_path,
                              bool require_admin,
                              std::string* out_error) {
  std::wstring params = L"--apply-delta \"" + job_path + L"\"";
  size_t slash = updater_exe_path.find_last_of(L"\\/");
  std::wstring work_dir = (slash == std::wstring::npos)
                              ? L""
                              : updater_exe_path.substr(0, slash);

  if (require_admin) {
    SHELLEXECUTEINFOW sei{};
    sei.cbSize = sizeof(sei);
    sei.fMask = SEE_MASK_NOCLOSEPROCESS;
    sei.lpVerb = L"runas";
    sei.lpFile = updater_exe_path.c_str();
    sei.lpParameters = params.c_str();
    sei.lpDirectory = work_dir.empty() ? nullptr : work_dir.c_str();
    sei.nShow = SW_HIDE;

    if (!::ShellExecuteExW(&sei)) {
      DWORD err = ::GetLastError();
      if (out_error) {
        if (err == ERROR_CANCELLED) {
          *out_error = "未授予管理员权限（已取消 UAC），无法覆盖安装目录文件";
        } else {
          *out_error =
              "拉起原生提权更新器失败（Win32 错误码 " + std::to_string(err) + "）";
        }
      }
      return false;
    }
    if (sei.hProcess) {
      ::CloseHandle(sei.hProcess);
    }
    return true;
  }

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = SW_HIDE;
  PROCESS_INFORMATION pi{};
  std::wstring cmd_line = L"\"" + updater_exe_path + L"\" " + params;

  if (!::CreateProcessW(updater_exe_path.c_str(), &cmd_line[0], nullptr,
                        nullptr, FALSE, CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW,
                        nullptr, work_dir.empty() ? nullptr : work_dir.c_str(),
                        &si, &pi)) {
    DWORD err = ::GetLastError();
    if (out_error) {
      *out_error =
          "拉起原生更新器失败（Win32 错误码 " + std::to_string(err) + "）";
    }
    return false;
  }
  ::CloseHandle(pi.hThread);
  ::CloseHandle(pi.hProcess);
  return true;
}

}  // namespace desklink

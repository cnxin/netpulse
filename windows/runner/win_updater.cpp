#include "win_updater.h"

#include <shellapi.h>

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

#include "utils.h"

namespace {

std::wstring Utf8ToWideLocal(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  const int needed = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(needed), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        out.data(), needed);
  return out;
}

std::wstring TrimTrailingSlashes(const std::wstring& path) {
  std::wstring s = path;
  while (s.size() > 3 && (s.back() == L'\\' || s.back() == L'/')) {
    s.pop_back();
  }
  return s;
}

std::wstring JoinPathW(const std::wstring& base, const std::wstring& child) {
  if (base.empty()) return child;
  if (child.empty()) return base;
  if (base.back() == L'\\' || base.back() == L'/') {
    return base + child;
  }
  return base + L"\\" + child;
}

std::wstring ParentDirW(const std::wstring& path) {
  std::wstring s = TrimTrailingSlashes(path);
  const size_t pos = s.find_last_of(L"\\/");
  if (pos == std::wstring::npos) return std::wstring();
  if (pos <= 2 && s.size() >= 2 && s[1] == L':') {
    return s.substr(0, pos + 1);
  }
  return s.substr(0, pos);
}

bool DirectoryExistsW(const std::wstring& path) {
  const DWORD attr = ::GetFileAttributesW(path.c_str());
  return attr != INVALID_FILE_ATTRIBUTES &&
         (attr & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

bool FileExistsW(const std::wstring& path) {
  const DWORD attr = ::GetFileAttributesW(path.c_str());
  return attr != INVALID_FILE_ATTRIBUTES &&
         (attr & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

bool EnsureDirectoriesW(const std::wstring& dir) {
  std::wstring clean = TrimTrailingSlashes(dir);
  if (clean.empty()) return false;
  if (DirectoryExistsW(clean)) return true;

  const std::wstring parent = ParentDirW(clean);
  if (!parent.empty() && parent != clean && !DirectoryExistsW(parent)) {
    EnsureDirectoriesW(parent);
  }
  if (::CreateDirectoryW(clean.c_str(), nullptr)) {
    return true;
  }
  return ::GetLastError() == ERROR_ALREADY_EXISTS && DirectoryExistsW(clean);
}

std::string FormatTimestampUtcOrLocal() {
  SYSTEMTIME st = {};
  ::GetLocalTime(&st);
  char buf[64] = {};
  std::snprintf(buf, sizeof(buf), "%04u-%02u-%02u %02u:%02u:%02u.%03u",
                static_cast<unsigned>(st.wYear),
                static_cast<unsigned>(st.wMonth),
                static_cast<unsigned>(st.wDay),
                static_cast<unsigned>(st.wHour),
                static_cast<unsigned>(st.wMinute),
                static_cast<unsigned>(st.wSecond),
                static_cast<unsigned>(st.wMilliseconds));
  return std::string(buf);
}

void AppendLogLine(const std::wstring& log_file, const std::string& msg) {
  if (log_file.empty()) return;
  const std::wstring parent = ParentDirW(log_file);
  if (!parent.empty()) {
    EnsureDirectoriesW(parent);
  }
  HANDLE h = ::CreateFileW(log_file.c_str(), FILE_APPEND_DATA,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return;
  const std::string line = "[" + FormatTimestampUtcOrLocal() + "] " + msg + "\r\n";
  DWORD written = 0;
  ::WriteFile(h, line.data(), static_cast<DWORD>(line.size()), &written, nullptr);
  ::FlushFileBuffers(h);
  ::CloseHandle(h);
}

void TruncateLogFile(const std::wstring& log_file) {
  if (log_file.empty()) return;
  const std::wstring parent = ParentDirW(log_file);
  if (!parent.empty()) {
    EnsureDirectoriesW(parent);
  }
  HANDLE h = ::CreateFileW(log_file.c_str(), GENERIC_WRITE,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h != INVALID_HANDLE_VALUE) {
    ::CloseHandle(h);
  }
}

bool ReadFileUtf8(const std::wstring& path, std::string* out) {
  if (!out) return false;
  out->clear();
  HANDLE h = ::CreateFileW(path.c_str(), GENERIC_READ,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;

  LARGE_INTEGER size = {};
  if (!::GetFileSizeEx(h, &size) || size.QuadPart < 0 ||
      size.QuadPart > 1024 * 1024) {
    ::CloseHandle(h);
    return false;
  }
  const size_t total = static_cast<size_t>(size.QuadPart);
  out->resize(total);
  size_t offset = 0;
  while (offset < total) {
    DWORD chunk = 0;
    const DWORD to_read = static_cast<DWORD>(total - offset);
    if (!::ReadFile(h, out->data() + offset, to_read, &chunk, nullptr) ||
        chunk == 0) {
      ::CloseHandle(h);
      return false;
    }
    offset += static_cast<size_t>(chunk);
  }
  ::CloseHandle(h);
  // Strip optional UTF-8 BOM.
  if (out->size() >= 3 && static_cast<unsigned char>((*out)[0]) == 0xEF &&
      static_cast<unsigned char>((*out)[1]) == 0xBB &&
      static_cast<unsigned char>((*out)[2]) == 0xBF) {
    out->erase(0, 3);
  }
  return true;
}

bool ParseDword(const std::string& raw, DWORD* out) {
  if (!out || raw.empty()) return false;
  unsigned long long val = 0;
  for (char c : raw) {
    if (c < '0' || c > '9') return false;
    val = val * 10ULL + static_cast<unsigned long long>(c - '0');
    if (val > 0xFFFFFFFFULL) return false;
  }
  *out = static_cast<DWORD>(val);
  return true;
}

std::unordered_map<std::string, std::string> ParseJobFile(
    const std::string& raw) {
  std::unordered_map<std::string, std::string> kv;
  size_t start = 0;
  while (start < raw.size()) {
    size_t end = raw.find('\n', start);
    if (end == std::string::npos) end = raw.size();
    std::string line = raw.substr(start, end - start);
    if (!line.empty() && line.back() == '\r') line.pop_back();
    const size_t eq = line.find('=');
    if (eq != std::string::npos && eq > 0) {
      kv[line.substr(0, eq)] = line.substr(eq + 1);
    }
    start = end + 1;
  }
  return kv;
}

void ClearReadOnlyAttrW(const std::wstring& path) {
  const DWORD attr = ::GetFileAttributesW(path.c_str());
  if (attr != INVALID_FILE_ATTRIBUTES &&
      (attr & FILE_ATTRIBUTE_READONLY) != 0) {
    ::SetFileAttributesW(path.c_str(), attr & ~FILE_ATTRIBUTE_READONLY);
  }
}

bool DeleteDirectoryRecursiveW(const std::wstring& dir_path) {
  std::wstring clean = TrimTrailingSlashes(dir_path);
  if (clean.empty()) return true;
  const DWORD attr = ::GetFileAttributesW(clean.c_str());
  if (attr == INVALID_FILE_ATTRIBUTES) return true;
  if ((attr & FILE_ATTRIBUTE_DIRECTORY) == 0) {
    ClearReadOnlyAttrW(clean);
    return ::DeleteFileW(clean.c_str()) != FALSE;
  }
  // Never traverse junctions/symlinks.
  if ((attr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
    return ::RemoveDirectoryW(clean.c_str()) != FALSE;
  }

  WIN32_FIND_DATAW fd = {};
  const std::wstring pattern = JoinPathW(clean, L"*");
  HANDLE h = ::FindFirstFileW(pattern.c_str(), &fd);
  if (h != INVALID_HANDLE_VALUE) {
    do {
      const std::wstring name(fd.cFileName);
      if (name == L"." || name == L"..") continue;
      const std::wstring child = JoinPathW(clean, name);
      if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
        DeleteDirectoryRecursiveW(child);
      } else {
        ClearReadOnlyAttrW(child);
        ::DeleteFileW(child.c_str());
      }
    } while (::FindNextFileW(h, &fd));
    ::FindClose(h);
  }
  ClearReadOnlyAttrW(clean);
  return ::RemoveDirectoryW(clean.c_str()) != FALSE;
}

bool WaitFilesUnlockedW(const std::wstring& target_dir,
                        const std::wstring& log_file,
                        int max_attempts,
                        DWORD delay_ms) {
  const std::wstring probes[] = {
      L"netpulse.exe",
      L"flutter_windows.dll",
      L"data\\app.so",
  };
  for (int attempt = 1; attempt <= max_attempts; ++attempt) {
    std::string locked_msg;
    for (const auto& rel : probes) {
      const std::wstring fp = JoinPathW(target_dir, rel);
      if (!FileExistsW(fp)) continue;
      ClearReadOnlyAttrW(fp);
      HANDLE h = ::CreateFileW(fp.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
                               nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                               nullptr);
      if (h == INVALID_HANDLE_VALUE) {
        const DWORD err = ::GetLastError();
        locked_msg = Utf8FromUtf16(rel.c_str()) + " (Win32 error=" +
                     std::to_string(err) + ")";
        break;
      }
      ::CloseHandle(h);
    }
    if (locked_msg.empty()) {
      AppendLogLine(log_file, "Target binaries unlocked (attempt " +
                                  std::to_string(attempt) + ").");
      return true;
    }
    if (attempt == 1 || (attempt % 5) == 0 || attempt == max_attempts) {
      AppendLogLine(log_file, "Waiting for file unlock (attempt " +
                                  std::to_string(attempt) + "/" +
                                  std::to_string(max_attempts) + "): " +
                                  locked_msg);
    }
    ::Sleep(delay_ms);
  }
  return false;
}

bool CopyFileWithRetryW(const std::wstring& src,
                        const std::wstring& dst,
                        std::string* error_out) {
  const std::wstring parent = ParentDirW(dst);
  if (!parent.empty()) {
    EnsureDirectoriesW(parent);
  }
  DWORD last_err = 0;
  for (int i = 1; i <= 16; ++i) {
    ClearReadOnlyAttrW(dst);
    if (::CopyFileW(src.c_str(), dst.c_str(), FALSE)) {
      return true;
    }
    last_err = ::GetLastError();
    if (i < 16) {
      ::Sleep(400);
    }
  }
  if (error_out) {
    *error_out = "CopyFileW failed for '" + Utf8FromUtf16(dst.c_str()) +
                 "' (Win32 error=" + std::to_string(last_err) + ")";
  }
  return false;
}

bool CopyTreeWithRetryW(const std::wstring& src_dir,
                        const std::wstring& dst_dir,
                        std::string* error_out) {
  const std::wstring src_clean = TrimTrailingSlashes(src_dir);
  const std::wstring dst_clean = TrimTrailingSlashes(dst_dir);
  if (!EnsureDirectoriesW(dst_clean)) {
    if (error_out) {
      *error_out = "CreateDirectoryW failed for '" +
                   Utf8FromUtf16(dst_clean.c_str()) + "'";
    }
    return false;
  }

  WIN32_FIND_DATAW fd = {};
  const std::wstring pattern = JoinPathW(src_clean, L"*");
  HANDLE h = ::FindFirstFileW(pattern.c_str(), &fd);
  if (h == INVALID_HANDLE_VALUE) {
    const DWORD err = ::GetLastError();
    if (err == ERROR_FILE_NOT_FOUND) return true;
    if (error_out) {
      *error_out = "FindFirstFileW failed for '" +
                   Utf8FromUtf16(src_clean.c_str()) + "' (Win32 error=" +
                   std::to_string(err) + ")";
    }
    return false;
  }

  bool ok = true;
  do {
    const std::wstring name(fd.cFileName);
    if (name == L"." || name == L"..") continue;
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) continue;
    const std::wstring src_child = JoinPathW(src_clean, name);
    const std::wstring dst_child = JoinPathW(dst_clean, name);
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      if (!CopyTreeWithRetryW(src_child, dst_child, error_out)) {
        ok = false;
        break;
      }
    } else {
      if (!CopyFileWithRetryW(src_child, dst_child, error_out)) {
        ok = false;
        break;
      }
    }
  } while (::FindNextFileW(h, &fd));
  ::FindClose(h);
  return ok;
}

void CleanupStaleFilesInSubtreeW(const std::wstring& payload_sub,
                                 const std::wstring& target_sub) {
  if (!DirectoryExistsW(payload_sub) || !DirectoryExistsW(target_sub)) return;
  WIN32_FIND_DATAW fd = {};
  const std::wstring pattern = JoinPathW(target_sub, L"*");
  HANDLE h = ::FindFirstFileW(pattern.c_str(), &fd);
  if (h == INVALID_HANDLE_VALUE) return;
  do {
    const std::wstring name(fd.cFileName);
    if (name == L"." || name == L"..") continue;
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) continue;
    const std::wstring p_child = JoinPathW(payload_sub, name);
    const std::wstring t_child = JoinPathW(target_sub, name);
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      CleanupStaleFilesInSubtreeW(p_child, t_child);
    } else if (!FileExistsW(p_child)) {
      ClearReadOnlyAttrW(t_child);
      ::DeleteFileW(t_child.c_str());
    }
  } while (::FindNextFileW(h, &fd));
  ::FindClose(h);
}

bool GetFileSize64W(const std::wstring& path, int64_t* size_out) {
  if (!size_out) return false;
  HANDLE h = ::CreateFileW(path.c_str(), GENERIC_READ,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER li = {};
  const BOOL ok = ::GetFileSizeEx(h, &li);
  ::CloseHandle(h);
  if (!ok) return false;
  *size_out = static_cast<int64_t>(li.QuadPart);
  return true;
}

bool LaunchProcessWithCommandLineW(const std::wstring& exe_path,
                                   const std::wstring& cmd_line,
                                   const std::wstring& work_dir,
                                   DWORD primary_flags,
                                   DWORD fallback_flags,
                                   WORD show_window,
                                   PROCESS_INFORMATION* out_pi,
                                   DWORD* err_out) {
  STARTUPINFOW si = {};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = show_window;

  PROCESS_INFORMATION pi = {};
  std::vector<wchar_t> cmd_buf(cmd_line.begin(), cmd_line.end());
  cmd_buf.push_back(L'\0');

  BOOL ok = ::CreateProcessW(
      exe_path.c_str(), cmd_buf.data(), nullptr, nullptr, FALSE, primary_flags,
      nullptr, work_dir.empty() ? nullptr : work_dir.c_str(), &si, &pi);
  if (!ok && fallback_flags != primary_flags) {
    cmd_buf.assign(cmd_line.begin(), cmd_line.end());
    cmd_buf.push_back(L'\0');
    ok = ::CreateProcessW(
        exe_path.c_str(), cmd_buf.data(), nullptr, nullptr, FALSE,
        fallback_flags, nullptr, work_dir.empty() ? nullptr : work_dir.c_str(),
        &si, &pi);
  }
  if (!ok) {
    if (err_out) *err_out = ::GetLastError();
    return false;
  }
  if (out_pi) {
    *out_pi = pi;
  } else {
    ::CloseHandle(pi.hThread);
    ::CloseHandle(pi.hProcess);
  }
  return true;
}

std::wstring BuildTargetRelaunchCommandW(const std::wstring& target_exe,
                                         const std::wstring& stage_root,
                                         DWORD self_pid) {
  std::wstring cmd = L"\"" + target_exe + L"\"";
  if (!stage_root.empty()) {
    cmd += L" --np-cleanup-stage \"" + stage_root + L"\" --np-cleanup-pid " +
           std::to_wstring(self_pid);
  }
  return cmd;
}

int RunNativeUpdaterJob(const std::wstring& job_path) {
  std::string raw;
  if (!ReadFileUtf8(job_path, &raw)) {
    return 2;
  }
  const auto kv = ParseJobFile(raw);
  auto get = [&](const char* key) -> std::string {
    auto it = kv.find(key);
    return it == kv.end() ? std::string() : it->second;
  };

  DWORD old_pid = 0;
  ParseDword(get("pid"), &old_pid);
  const std::wstring payload = TrimTrailingSlashes(Utf8ToWideLocal(get("payload")));
  const std::wstring target = TrimTrailingSlashes(Utf8ToWideLocal(get("target")));
  const std::wstring stage_root =
      TrimTrailingSlashes(Utf8ToWideLocal(get("stage_root")));
  const std::wstring backup =
      get("backup").empty()
          ? JoinPathW(stage_root, L"backup")
          : TrimTrailingSlashes(Utf8ToWideLocal(get("backup")));
  const std::wstring zip_file = Utf8ToWideLocal(get("zip_file"));
  const std::wstring log_file = Utf8ToWideLocal(get("log_file"));
  const std::string target_version = get("target_version");
  const DWORD self_pid = ::GetCurrentProcessId();

  TruncateLogFile(log_file);
  AppendLogLine(log_file, "STATUS=LAUNCHED Native Win32 updater started. OldPID=" +
                              std::to_string(old_pid) + " SelfPID=" +
                              std::to_string(self_pid) + " TARGET_VERSION=" +
                              target_version);
  AppendLogLine(log_file, "Target=" + Utf8FromUtf16(target.c_str()));
  AppendLogLine(log_file, "Payload=" + Utf8FromUtf16(payload.c_str()));

  bool target_modified = false;

  auto rollback_and_exit = [&](const std::string& reason) -> int {
    AppendLogLine(log_file, "STATUS=FAILED: " + reason);
    if (target_modified && DirectoryExistsW(backup)) {
      WaitFilesUnlockedW(target, log_file, 12, 400);
      std::string rb_err;
      if (CopyTreeWithRetryW(backup, target, &rb_err)) {
        AppendLogLine(log_file, "Rollback restored original files successfully.");
      } else {
        AppendLogLine(log_file, "Rollback restore error: " + rb_err);
      }
    }
    const std::wstring rb_target_exe = JoinPathW(target, L"netpulse.exe");
    if (FileExistsW(rb_target_exe)) {
      const std::wstring cmd =
          BuildTargetRelaunchCommandW(rb_target_exe, stage_root, self_pid);
      DWORD launch_err = 0;
      if (LaunchProcessWithCommandLineW(
              rb_target_exe, cmd, target,
              CREATE_NEW_PROCESS_GROUP | CREATE_BREAKAWAY_FROM_JOB,
              CREATE_NEW_PROCESS_GROUP, SW_SHOWNORMAL, nullptr, &launch_err)) {
        AppendLogLine(log_file, "Relaunched original application after rollback.");
      } else {
        AppendLogLine(log_file, "Rollback relaunch failed (Win32 error=" +
                                    std::to_string(launch_err) + ")");
      }
    }
    return 1;
  };

  if (old_pid != 0 && old_pid != self_pid) {
    HANDLE h_old = ::OpenProcess(SYNCHRONIZE, FALSE, old_pid);
    if (h_old != nullptr) {
      AppendLogLine(log_file, "Waiting for old PID " + std::to_string(old_pid) +
                                  " to exit...");
      ::WaitForSingleObject(h_old, 30000);
      ::CloseHandle(h_old);
    }
  }
  ::Sleep(450);

  if (!DirectoryExistsW(payload)) {
    return rollback_and_exit("Payload directory missing");
  }
  if (!DirectoryExistsW(target)) {
    return rollback_and_exit("Target directory missing");
  }
  if (!WaitFilesUnlockedW(target, log_file, 30, 500)) {
    return rollback_and_exit(
        "目标目录程序文件仍被占用（请关闭其他正在运行的 NetPulse 窗口或稍后重试）");
  }

  if (DirectoryExistsW(backup)) {
    DeleteDirectoryRecursiveW(backup);
  }
  AppendLogLine(log_file, "Backing up current installation to " +
                              Utf8FromUtf16(backup.c_str()));
  std::string copy_err;
  if (!CopyTreeWithRetryW(target, backup, &copy_err)) {
    return rollback_and_exit("备份原安装目录失败：" + copy_err);
  }

  AppendLogLine(log_file, "Applying updated files to target directory...");
  target_modified = true;
  if (!CopyTreeWithRetryW(payload, target, &copy_err)) {
    return rollback_and_exit("覆盖新版本文件失败：" + copy_err);
  }

  const std::wstring payload_exe = JoinPathW(payload, L"netpulse.exe");
  const std::wstring target_exe = JoinPathW(target, L"netpulse.exe");
  int64_t expected_len = -1;
  int64_t actual_len = -1;
  if (!GetFileSize64W(payload_exe, &expected_len) ||
      !GetFileSize64W(target_exe, &actual_len) || expected_len <= 0 ||
      expected_len != actual_len) {
    return rollback_and_exit("覆盖后的 netpulse.exe 体积校验不一致");
  }

  // Best-effort cleanup of stale asset files under target\data.
  CleanupStaleFilesInSubtreeW(JoinPathW(payload, L"data"),
                              JoinPathW(target, L"data"));

  AppendLogLine(log_file, "Launching updated binary: " +
                              Utf8FromUtf16(target_exe.c_str()));
  const std::wstring launch_cmd =
      BuildTargetRelaunchCommandW(target_exe, stage_root, self_pid);
  PROCESS_INFORMATION new_pi = {};
  DWORD launch_err = 0;
  if (!LaunchProcessWithCommandLineW(
          target_exe, launch_cmd, target,
          CREATE_NEW_PROCESS_GROUP | CREATE_BREAKAWAY_FROM_JOB,
          CREATE_NEW_PROCESS_GROUP, SW_SHOWNORMAL, &new_pi, &launch_err)) {
    return rollback_and_exit("无法拉起新版本 netpulse.exe（Win32 error=" +
                             std::to_string(launch_err) + "）");
  }

  const DWORD wait_rc = ::WaitForSingleObject(new_pi.hProcess, 3000);
  if (wait_rc == WAIT_OBJECT_0) {
    DWORD exit_code = 0;
    ::GetExitCodeProcess(new_pi.hProcess, &exit_code);
    ::CloseHandle(new_pi.hThread);
    ::CloseHandle(new_pi.hProcess);
    return rollback_and_exit("新版本启动后异常退出（ExitCode=" +
                             std::to_string(exit_code) + "）");
  }

  const DWORD new_pid = new_pi.dwProcessId;
  ::CloseHandle(new_pi.hThread);
  ::CloseHandle(new_pi.hProcess);

  AppendLogLine(log_file, "STATUS=SUCCESS NewPID=" + std::to_string(new_pid));

  // Clean up verified zip archive and backup directory immediately on success.
  if (!zip_file.empty()) {
    ClearReadOnlyAttrW(zip_file);
    ::DeleteFileW(zip_file.c_str());
  }
  if (DirectoryExistsW(backup)) {
    DeleteDirectoryRecursiveW(backup);
  }
  return 0;
}

void ScheduleBackgroundStageCleanup(std::wstring stage_dir, DWORD updater_pid) {
  std::thread([stage_dir = std::move(stage_dir), updater_pid]() {
    if (updater_pid != 0) {
      HANDLE h = ::OpenProcess(SYNCHRONIZE, FALSE, updater_pid);
      if (h != nullptr) {
        ::WaitForSingleObject(h, 15000);
        ::CloseHandle(h);
      }
    }
    ::Sleep(350);
    for (int i = 0; i < 6; ++i) {
      if (DeleteDirectoryRecursiveW(stage_dir) || !DirectoryExistsW(stage_dir)) {
        break;
      }
      ::Sleep(500);
    }
  }).detach();
}

}  // namespace

bool HandleWindowsUpdaterStartupArgs(int* exit_code) {
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (!argv) return false;

  std::wstring apply_job_path;
  std::wstring cleanup_stage_path;
  DWORD cleanup_pid = 0;

  for (int i = 1; i < argc; ++i) {
    const std::wstring arg(argv[i]);
    if (arg == L"--np-apply-update" && i + 1 < argc) {
      apply_job_path = argv[++i];
    } else if (arg == L"--np-cleanup-stage" && i + 1 < argc) {
      cleanup_stage_path = argv[++i];
    } else if (arg == L"--np-cleanup-pid" && i + 1 < argc) {
      ParseDword(Utf8FromUtf16(argv[++i]), &cleanup_pid);
    }
  }
  ::LocalFree(argv);

  if (!apply_job_path.empty()) {
    const int rc = RunNativeUpdaterJob(apply_job_path);
    if (exit_code) *exit_code = rc;
    return true;
  }

  if (!cleanup_stage_path.empty()) {
    ScheduleBackgroundStageCleanup(cleanup_stage_path, cleanup_pid);
  }
  return false;
}

bool LaunchNativeWindowsUpdater(const std::wstring& staged_exe_path,
                                const std::wstring& job_file_path,
                                DWORD* out_pid,
                                std::string* error_out) {
  if (!FileExistsW(staged_exe_path)) {
    if (error_out) *error_out = "Staged netpulse.exe not found";
    return false;
  }
  const std::wstring work_dir = ParentDirW(staged_exe_path);
  const std::wstring cmd = L"\"" + staged_exe_path + L"\" --np-apply-update \"" +
                           job_file_path + L"\"";
  PROCESS_INFORMATION pi = {};
  DWORD err = 0;
  if (!LaunchProcessWithCommandLineW(
          staged_exe_path, cmd, work_dir,
          DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP |
              CREATE_BREAKAWAY_FROM_JOB,
          DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP, SW_HIDE, &pi, &err)) {
    if (error_out) {
      *error_out = "CreateProcessW failed (Win32 error=" +
                   std::to_string(err) + ")";
    }
    return false;
  }
  if (out_pid) *out_pid = pi.dwProcessId;
  ::CloseHandle(pi.hThread);
  ::CloseHandle(pi.hProcess);
  return true;
}

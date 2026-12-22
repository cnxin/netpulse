#ifndef RUNNER_WIN_UPDATER_H_
#define RUNNER_WIN_UPDATER_H_

#include <windows.h>

#include <string>

// Checks command-line arguments at process startup:
// 1. If `--np-apply-update <job_file>` is present, executes the native Win32
//    file-replacement, health-check, and rollback flow synchronously, sets
//    |exit_code|, and returns true (caller should exit immediately without
//    initializing Flutter).
// 2. If `--np-cleanup-stage <stage_dir>` (and optional `--np-cleanup-pid <pid>`)
//    is present, schedules background cleanup of the temporary staging folder
//    and returns false so normal GUI startup continues immediately.
bool HandleWindowsUpdaterStartupArgs(int* exit_code);

// Launches `<staged_exe> --np-apply-update <job_file>` as a fully detached
// Win32 process (breaking away from any parent Job Object when permitted).
bool LaunchNativeWindowsUpdater(const std::wstring& staged_exe_path,
                                const std::wstring& job_file_path,
                                DWORD* out_pid,
                                std::string* error_out);

#endif  // RUNNER_WIN_UPDATER_H_

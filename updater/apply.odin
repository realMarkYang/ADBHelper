package updater

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import w "core:sys/windows"

// The same executable serves as the application and the update helper.
// Only --apply-update prevents the application window from opening.
handle_arguments :: proc(args: []string, current_version, base_url: string) -> (exit_app: bool, message: string) {
    if len(args) < 2 {return}

    switch args[1] {
    case "--apply-update":
        return true, apply_update(args, current_version, base_url)
    case "--update-cleanup":
        cleanup_update(args)
    }
    return
}

// Copy the running executable so the helper can replace the original after it exits.
start_update :: proc(hwnd: w.HWND, release: Release) -> string {
    target := executable_path()
    if target == "" {return "无法获取当前程序路径"}

    pid := w.GetCurrentProcessId()
    helper := fmt.tprintf("%s.update-%d.exe", target, pid)
    if !w.CopyFileW(wide(target), wide(helper), true) {
        return "无法创建更新程序，请检查安装目录权限"
    }

    args := fmt.tprintf("--apply-update \"%s\" %d %d %s %s",
        target, pid, uintptr(hwnd), release.version, release.sha256)
    if !spawn(helper, args) {
        os.remove(helper)
        return "无法启动更新程序"
    }
    return ""
}

@(private)
apply_update :: proc(args: []string, current_version, base_url: string) -> string {
    if len(args) != 7 {return "更新参数无效"}

    target := args[2]
    pid, pid_ok := parse_pid(args[3])
    hwnd_value, hwnd_ok := strconv.parse_u64(args[4], 10)
    version := args[5]
    hash := args[6]
    if !pid_ok || !hwnd_ok || hwnd_value == 0 {return "更新参数无效"}

    // Check that the HWND belongs to the original process and that we are its helper.
    hwnd := w.HWND(uintptr(hwnd_value))
    window_pid: u32
    w.GetWindowThreadProcessId(hwnd, &window_pid)
    if window_pid != pid || executable_path() != fmt.tprintf("%s.update-%d.exe", target, pid) {
        return "无法确认待更新窗口"
    }

    // Keep the process handle open while downloading, so we wait for the correct process.
    parent := w.OpenProcess(w.SYNCHRONIZE, false, pid)
    if parent == nil {return "无法等待原程序退出"}
    defer w.CloseHandle(parent)

    if !is_newer(version, current_version) {return "更新版本无效"}
    bytes := download_executable(base_url, hash)
    if len(bytes) == 0 {return "下载失败或更新文件校验不通过"}

    staged := fmt.tprintf("%s.update-%d.part", target, pid)
    backup := fmt.tprintf("%s.update-%d.bak", target, pid)
    defer os.remove(staged)
    if os.write_entire_file(staged, bytes) != nil {
        return "无法写入更新文件"
    }

    // Ask the UI to close only after the new executable has passed verification.
    if !w.PostMessageW(hwnd, CLOSE_MESSAGE, 0, 0) {
        return "原程序仍在使用，已取消更新，请空闲时重试"
    }
    if w.WaitForSingleObject(parent, 30000) != w.WAIT_OBJECT_0 {
        return "原程序仍在使用，已取消更新，请空闲时重试"
    }

    restart_args := fmt.tprintf("--update-cleanup %d %d", pid, w.GetCurrentProcessId())
    return replace_executable(target, staged, backup, restart_args)
}

// Keep the backup until the new process has successfully started.
@(private)
replace_executable :: proc(target, staged, backup, restart_args: string) -> string {
    if !w.CopyFileW(wide(target), wide(backup), true) {
        return "无法备份原程序"
    }

    flags: u32 = w.MOVEFILE_REPLACE_EXISTING | w.MOVEFILE_WRITE_THROUGH
    if !w.MoveFileExW(wide(staged), wide(target), flags) {
        os.remove(backup)
        return "无法替换原程序，请检查是否还有 ADBHelper 在运行"
    }

    if spawn(target, restart_args) {
        os.remove(backup)
        return ""
    }

    // CreateProcessW failed: restore the old executable before trying to restart it.
    if !w.MoveFileExW(wide(backup), wide(target), flags) {
        return fmt.tprintf("新版启动失败，备份保留在 %s", backup)
    }
    spawn(target, restart_args)
    return "新版启动失败，已恢复旧版"
}

// The restarted application removes the helper after that process has exited.
@(private)
cleanup_update :: proc(args: []string) {
    if len(args) != 4 {return}

    original_pid, original_ok := parse_pid(args[2])
    helper_pid, helper_ok := parse_pid(args[3])
    if !original_ok || !helper_ok {return}

    helper := w.OpenProcess(w.SYNCHRONIZE, false, helper_pid)
    if helper != nil {
        w.WaitForSingleObject(helper, 2000)
        w.CloseHandle(helper)
    }

    target := executable_path()
    if target != "" {
        os.remove(fmt.tprintf("%s.update-%d.exe", target, original_pid))
    }
}

@(private)
parse_pid :: proc(text: string) -> (u32, bool) {
    number, ok := strconv.parse_u64(text, 10)
    if !ok || number == 0 || number > u64(max(u32)) {return 0, false}
    return u32(number), true
}

@(private)
executable_path :: proc() -> string {
    path: [32768]u16
    n := w.GetModuleFileNameW(nil, &path[0], len(path))
    if n == 0 || n >= len(path) {return ""}

    result, _ := w.utf16_to_utf8(path[:n], context.temp_allocator)
    return result
}

@(private)
spawn :: proc(exe, args: string) -> bool {
    if exe == "" || strings.contains(exe, "\"") {return false}

    line := fmt.tprintf("\"%s\" %s", exe, args)
    startup := w.STARTUPINFOW{cb = size_of(w.STARTUPINFOW)}
    process: w.PROCESS_INFORMATION
    if !w.CreateProcessW(wide(exe), wide(line), nil, nil, false, w.CREATE_NO_WINDOW, nil, nil, &startup, &process) {
        return false
    }

    // We only need to start the process, not wait for it here.
    w.CloseHandle(process.hThread)
    w.CloseHandle(process.hProcess)
    return true
}

@(private)
wide :: proc(s: string) -> cstring16 {
    return w.utf8_to_wstring(s)
}

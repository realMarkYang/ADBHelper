package main

import w "core:sys/windows"
import "core:crypto/sha2"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:thread"

update_base_url: string
UPDATE_MAX_EXE :: 64*1024*1024

Update_Release :: struct {
    version, sha256: string,
}

update_thread: ^thread.Thread
update_release: Update_Release

version_numbers :: proc(version: string) -> (numbers: [4]u32, ok: bool) {
    parts := strings.split(version, ".", context.temp_allocator)
    if len(parts) < 2 || len(parts) > len(numbers) {return}
    for part, i in parts {
        if len(part) == 0 || len(part) > 9 {return}
        for c in part {if c < '0' || c > '9' {return}}
        n, valid := strconv.parse_u64(part, 10)
        if !valid {return}
        numbers[i] = u32(n)
    }
    return numbers, true
}

update_is_newer :: proc(version: string) -> bool {
    remote, ok := version_numbers(version)
    local, valid := version_numbers(APP_VERSION)
    if !ok || !valid {return false}
    for n, i in remote {
        if n != local[i] {return n > local[i]}
    }
    return false
}

check_update :: proc() {
    defer free_all(context.temp_allocator)
    data, ok := update_get(update_base_url, "latest.json", 4096)
    if !ok {trace("update", "Cannot download latest.json"); return}
    release: Update_Release
    if json.unmarshal(data, &release, allocator = context.temp_allocator) != nil ||
       !update_is_newer(release.version) {return}
    digest, err := hex.decode(transmute([]byte)release.sha256, context.temp_allocator)
    if err != nil || len(digest) != 32 {return}
    update_release = {strings.clone(release.version), strings.clone(release.sha256)}
}

executable_path :: proc() -> string {
    path: [32768]u16
    n := w.GetModuleFileNameW(nil, &path[0], len(path))
    if n == 0 || n >= len(path) {return ""}
    result, _ := w.utf16_to_utf8(path[:n], context.temp_allocator)
    return result
}

update_spawn :: proc(exe, args: string) -> bool {
    if exe == "" || strings.contains(exe, "\"") {return false}
    line := fmt.tprintf("\"%s\" %s", exe, args)
    si := w.STARTUPINFOW{cb = size_of(w.STARTUPINFOW)}
    pi: w.PROCESS_INFORMATION
    if !w.CreateProcessW(wide(exe), wide(line), nil, nil, false, w.CREATE_NO_WINDOW, nil, nil, &si, &pi) {return false}
    w.CloseHandle(pi.hThread)
    w.CloseHandle(pi.hProcess)
    return true
}

poll_update :: proc(hwnd: w.HWND) {
    if update_thread == nil || !thread.is_done(update_thread) {return}
    // 安装、采集或录屏时延后询问，避免更新打断工作。
    if !closing && (choosing_apk || task.kind != .Idle || video.phase != .Idle || capture.worker != nil) {return}
    thread.join(update_thread)
    thread.destroy(update_thread)
    update_thread = nil
    release := update_release
    defer delete(release.version)
    defer delete(release.sha256)
    if closing || release.version == "" {return}
    prompt := fmt.tprintf("发现新版 %s，是否下载并重启更新？", release.version)
    if w.MessageBoxW(hwnd, wide(prompt), wide(APP_NAME), w.MB_YESNO | w.MB_DEFBUTTON2 | w.MB_ICONQUESTION) != w.IDYES {return}

    target := executable_path()
    if target == "" {show_error("无法获取当前程序路径"); return}
    pid := w.GetCurrentProcessId()
    helper := fmt.tprintf("%s.update-%d.exe", target, pid)
    // 辅助进程用旧版本的副本运行，本体退出后才能替换。
    if !w.CopyFileW(wide(target), wide(helper), true) {
        show_error("无法创建更新程序，请检查安装目录权限")
        return
    }
    args := fmt.tprintf("--apply-update \"%s\" %d %d %s %s", target, pid, uintptr(hwnd), release.version, release.sha256)
    if !update_spawn(helper, args) {
        os.remove(helper)
        show_error("无法启动更新程序")
        return
    }
    show_status("正在后台下载更新…")
}

verified_update :: proc(version, hash: string) -> []byte {
    if !update_is_newer(version) {return nil}
    expected, err := hex.decode(transmute([]byte)hash, context.temp_allocator)
    if err != nil || len(expected) != 32 {return nil}
    bytes, ok := update_get(update_base_url, "ADBHelper.exe", UPDATE_MAX_EXE)
    if !ok || len(bytes) < 2 || bytes[0] != 'M' || bytes[1] != 'Z' {return nil}
    h: sha2.Context_256
    digest: [32]byte
    sha2.init_256(&h)
    sha2.update(&h, bytes)
    sha2.final(&h, digest[:])
    for b, i in digest {if b != expected[i] {return nil}}
    return bytes
}

// 先留备份，再用同目录的文件替换目标。启动新版失败时恢复备份。
replace_update :: proc(target, staged, backup, restart_args: string) -> string {
    if !w.CopyFileW(wide(target), wide(backup), true) {return "无法备份原程序"}
    if !w.MoveFileExW(wide(staged), wide(target), w.MOVEFILE_REPLACE_EXISTING | w.MOVEFILE_WRITE_THROUGH) {
        os.remove(backup)
        return "无法替换原程序，请检查是否还有 ADBHelper 在运行"
    }
    if !update_spawn(target, restart_args) {
        if !w.MoveFileExW(wide(backup), wide(target), w.MOVEFILE_REPLACE_EXISTING | w.MOVEFILE_WRITE_THROUGH) {
            return fmt.tprintf("新版启动失败，备份保留在 %s", backup)
        }
        update_spawn(target, restart_args)
        return "新版启动失败，已恢复旧版"
    }
    os.remove(backup)
    return ""
}

apply_update :: proc(args: []string) -> string {
    if len(args) != 7 {return "更新参数无效"}
    target, version, hash := args[2], args[5], args[6]
    pid, pid_ok := strconv.parse_u64(args[3], 10)
    hwnd_value, hwnd_ok := strconv.parse_u64(args[4], 10)
    if !pid_ok || pid == 0 || pid > u64(max(u32)) || !hwnd_ok || hwnd_value == 0 {return "更新参数无效"}
    hwnd := w.HWND(uintptr(hwnd_value))
    window_pid: u32
    w.GetWindowThreadProcessId(hwnd, &window_pid)
    if window_pid != u32(pid) || executable_path() != fmt.tprintf("%s.update-%d.exe", target, pid) {
        return "无法确认待更新窗口"
    }
    parent := w.OpenProcess(w.SYNCHRONIZE, false, u32(pid))
    if parent == nil {return "无法等待原程序退出"}
    defer w.CloseHandle(parent)

    bytes := verified_update(version, hash)
    if len(bytes) == 0 {return "下载失败或更新文件校验不通过"}
    staged := fmt.tprintf("%s.update-%d.part", target, pid)
    backup := fmt.tprintf("%s.update-%d.bak", target, pid)
    defer os.remove(staged)
    if os.write_entire_file(staged, bytes) != nil {return "无法写入更新文件"}

    if !w.PostMessageW(hwnd, w.WM_APP + 1, 0, 0) || w.WaitForSingleObject(parent, 30000) != w.WAIT_OBJECT_0 {
        return "原程序仍在使用，已取消更新，请空闲时重试"
    }
    return replace_update(target, staged, backup, fmt.tprintf("--update-cleanup %d %d", pid, w.GetCurrentProcessId()))
}

// 由重启后的程序移除已退出的临时辅助进程。路径从本程序位置和旧 PID 推导。
cleanup_update :: proc(args: []string) {
    if len(args) != 4 {return}
    original, ok := strconv.parse_u64(args[2], 10)
    helper_pid, valid := strconv.parse_u64(args[3], 10)
    if !ok || !valid || original == 0 || original > u64(max(u32)) || helper_pid == 0 || helper_pid > u64(max(u32)) {return}
    helper := w.OpenProcess(w.SYNCHRONIZE, false, u32(helper_pid))
    if helper != nil {
        w.WaitForSingleObject(helper, 2000)
        w.CloseHandle(helper)
    }
    target := executable_path()
    if target != "" {os.remove(fmt.tprintf("%s.update-%d.exe", target, original))}
}


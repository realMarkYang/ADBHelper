package main

import w "core:sys/windows"
import "core:strings"
import "core:fmt"
import "core:time"

install_time: time.Tick
last_second: int

install_apk :: proc(path: string) {
    if !device_ready() {
        show_status("Connect and authorize a device first.")
        return
    }
    if !strings.has_suffix(strings.to_lower(path, context.temp_allocator), ".apk") {
        show_status("Choose a single APK file.")
        return
    }
    // Finish the transfer before opening a package installer session.
    if start_task(.Install, "install", "--no-streaming", "-r", path) {
        install_time = time.tick_now()
        last_second = 0
        set_text(browse, "Cancel")
        show_status("Sending APK... Keep the phone connected.")
        update_controls()
    } else {
        show_status("Invalid device or APK path.")
    }
}

choose_apk :: proc(hwnd: w.HWND) {
    // A common dialog runs its own message loop. Freeze selection until it returns.
    choosing_apk = true
    defer choosing_apk = false
    path: [32768]u16
    // 过滤器由显示名和匹配模式成对组成，每段用零分隔，末尾用双零结束。
    // nMaxFile 以 UTF-16 代码单元计数，不能传以字节为单位的缓冲区大小。
    dialog := w.OPENFILENAMEW{
        lStructSize = size_of(w.OPENFILENAMEW), hwndOwner = hwnd,
        lpstrFilter = wide("Android packages (*.apk)\x00*.apk\x00\x00"),
        lpstrFile = &path[0], nMaxFile = len(path),
        Flags = w.OFN_FILEMUSTEXIST | w.OFN_NOCHANGEDIR | w.OFN_PATHMUSTEXIST,
    }
    if w.GetOpenFileNameW(&dialog) {
        name, _ := w.wstring_to_utf8(cast(cstring16)rawptr(&path[0]))
        install_apk(name)
    }
}

drop_apk :: proc(drop: w.HDROP) {
    // WM_DROPFILES 转交的 HDROP 需要调用 DragFinish 释放，拒绝拖入时也要执行。
    // DragQueryFileW 的索引 0xffffffff 表示查询文件总数，索引 0 才是第一条路径。
    defer w.DragFinish(drop)
    if closing || task.kind != .Idle || choosing_apk {return}
    if w.DragQueryFileW(drop, 0xffffffff, nil, 0) != 1 {
        show_status("Drop one APK at a time.")
        return
    }
    path: [32768]u16
    n := w.DragQueryFileW(drop, 0, &path[0], len(path))
    name, _ := w.utf16_to_utf8(path[:n])
    install_apk(name)
}

show_install_progress :: proc() {
    seconds := int(time.tick_since(install_time)/time.Second)
    if seconds == last_second {return}
    last_second = seconds
    set_text(status, fmt.tprintf("Sending or installing APK   %02d:%02d\nKeep the phone unlocked and check for prompts.",
                                 seconds/60, seconds%60))
}

finish_install :: proc(result: string) {
    set_text(browse, "Browse...")
    if task.disconnected {
        show_status("Device disconnected. Check the installation on the phone.")
    } else if task.success && strings.contains(result, "Success") && !strings.contains(result, "Failure [") {
        show_status("APK installed successfully.")
    } else if task.stop {
        show_status("Stopped waiting. Check the phone before trying again.")
    } else if strings.contains(result, "INSTALL_FAILED_USER_RESTRICTED") {
        show_status("Installation blocked. Check USB installation settings on the phone.")
    } else if strings.contains(result, "failed to stat") || strings.contains(result, "cannot stat") {
        show_status("Cannot read the APK. Check its location and permissions.")
    } else if strings.contains(result, "UPDATE_INCOMPATIBLE") {
        show_status("Signature mismatch. Ask for a build signed with the same key.")
    } else if strings.contains(result, "VERSION_DOWNGRADE") {
        show_status("A newer version is installed. Choose a newer APK.")
    } else if strings.contains(result, "INSUFFICIENT_STORAGE") {
        show_status("Free up space on the phone and try again.")
    } else {
        show_status("Install failed. Check the APK and allow installation on the phone.")
    }
}

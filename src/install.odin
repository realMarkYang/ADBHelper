package main

import w "core:sys/windows"
import "core:strings"
import "core:fmt"
import "core:time"

install_time: time.Tick
last_second: int

install_apk :: proc(path: string) {
    if !device_ready() {
        show_error("请先连接设备并允许 USB 调试")
        return
    }
    if !strings.has_suffix(strings.to_lower(path, context.temp_allocator), ".apk") {
        show_error("请选择 APK 文件")
        return
    }
    // Finish the transfer before opening a package installer session.
    if start_task(.Install, "install", "--no-streaming", "-r", path) {
        install_time = time.tick_now()
        last_second = 0
        set_text(browse, "取消安装")
        show_status("正在传输安装包，请保持手机连接")
        update_controls()
    } else {
        show_error("设备或安装包路径无效")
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
        lpstrFilter = wide("安卓安装包 (*.apk)\x00*.apk\x00\x00"),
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
        show_error("一次只能拖入一个安装包")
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
    set_text(hint, fmt.tprintf("正在安装  %02d:%02d，请留意手机提示",
                                 seconds/60, seconds%60))
}

finish_install :: proc(result: string) {
    set_text(hint, "将 APK 文件拖到窗口即可安装")
    set_text(browse, "选择安装包")
    if task.disconnected {
        show_error("设备已断开，请在手机上确认安装结果")
    } else if task.success && strings.contains(result, "Success") && !strings.contains(result, "Failure [") {
        show_status("应用安装成功")
    } else if task.stop {
        show_error("已停止等待，请在手机上确认安装结果")
    } else if strings.contains(result, "INSTALL_FAILED_USER_RESTRICTED") {
        show_error("安装被阻止，请检查手机的 USB 安装权限")
    } else if strings.contains(result, "failed to stat") || strings.contains(result, "cannot stat") {
        show_error("无法读取安装包，请检查路径和权限")
    } else if strings.contains(result, "UPDATE_INCOMPATIBLE") {
        show_error("应用签名不一致，请使用相同签名的安装包")
    } else if strings.contains(result, "VERSION_DOWNGRADE") {
        show_error("手机已安装更高版本，请更换安装包")
    } else if strings.contains(result, "INSUFFICIENT_STORAGE") {
        show_error("手机存储空间不足，请清理后重试")
    } else {
        show_error("安装失败，请检查安装包和手机安装权限")
    }
}

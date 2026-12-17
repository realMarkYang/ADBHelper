package main

import w "core:sys/windows"
import "core:strings"
import "core:sync"
import "core:time"

package_hint :: "展开列表可筛选前台应用"
packages: Command
packages_started: time.Tick
refreshing_list, query_pending: bool

cancel_package_query :: proc() {
    query_pending = false
    if packages.worker != nil {sync.atomic_store(&packages.stop, true)}
    set_text(filter_hint, package_hint)
}

add_package :: proc(name: string) {
    // CB_ADDSTRING 同步复制文本，返回后控件不依赖临时 UTF-16 缓冲区。
    w.SendMessageW(package_picker, w.CB_ADDSTRING, 0, w.LPARAM(uintptr(rawptr(wide(name)))))
}

reset_packages :: proc() {
    // 切换设备后丢弃旧查询，即使工作线程已经返回也不能复用它的结果。
    cancel_package_query()
    w.SendMessageW(package_picker, w.CB_RESETCONTENT, 0, 0)
    add_package("全部应用")
    w.SendMessageW(package_picker, w.CB_SETCURSEL, 0, 0)
}

selected_package :: proc() -> string {
    // 索引 0 固定为 全部应用。CB_ERR 为 -1，表示当前没有选择。
    if w.SendMessageW(package_picker, w.CB_GETCURSEL, 0, 0) <= 0 {return ""}
    buf: [257]u16
    n := w.GetWindowTextW(package_picker, &buf[0], len(buf))
    name, _ := w.utf16_to_utf8(buf[:n])
    return name
}

query_packages :: proc() {
    if closing || task.kind != .Idle || !device_ready() {return}
    // 快速收起再展开时，先等上一条命令退出，不能覆盖仍在使用的 Command。
    if packages.worker != nil {
        query_pending = sync.atomic_load(&packages.stop)
        return
    }
    packages_started = time.tick_now()
    // 只查询前台 Activity，不枚举后台进程或服务。
    query :: "dumpsys activity activities | grep -E '^[[:space:]]*(mFocusedApp|topResumedActivity|mResumedActivity|ResumedActivity)[:=]'"
    if start(&packages, "packages", adb_path, "-s", devices[selected].serial, "shell", query) {
        set_text(filter_hint, "正在查询前台应用…")
    } else {
        show_error("无法查询前台应用，请重新展开列表")
    }
}

// 分屏时可能有多个 resumed Activity，优先采用获得焦点的那个。
// 组件格式为 package/class，Unity 的 Activity 类名可能与实际包名完全不同。
foreground_package :: proc(output: string) -> string {
    lines := strings.split_lines(output, context.temp_allocator)
    keys :: [?]string{"mFocusedApp", "topResumedActivity", "mResumedActivity", "ResumedActivity"}
    for key in keys {
        for raw in lines {
            line := strings.trim_space(raw)
            if !strings.has_prefix(line, key) {continue}
            for field in strings.fields(line, context.temp_allocator) {
                slash := strings.index_byte(field, '/')
                if slash > 0 && slash <= 256 {return field[:slash]}
            }
        }
    }
    return ""
}

poll_packages :: proc() {
    if packages.worker == nil do return
    if !join_if_done(&packages) {
        if time.tick_since(packages_started) > 12*time.Second {sync.atomic_store(&packages.stop, true)}
        return
    }
    opened := w.SendMessageW(package_picker, w.CB_GETDROPPEDSTATE, 0, 0) != 0
    if closing || packages.stop || !opened {
        packages = {}
        retry := query_pending
        query_pending = false
        if !closing && opened {
            if retry {query_packages()} else {set_text(filter_hint, "查询超时，请重新展开")}
        }
        return
    }
    defer packages = {}
    name := ""
    if packages.success && !packages.overflow {
        name = foreground_package(string(packages.output[:packages.count]))
    }
    trace("packages", "Foreground: %s", name)
    current := selected_package()
    // 重算列表高度会同步触发 CLOSEUP 和 DROPDOWN，不能当作用户操作。
    refreshing_list = true
    defer refreshing_list = false
    w.SendMessageW(package_picker, w.CB_SHOWDROPDOWN, 0, 0)
    w.SendMessageW(package_picker, w.CB_RESETCONTENT, 0, 0)
    add_package("全部应用")
    if name != "" {add_package(name)}
    keep := current != "" && current == name
    w.SendMessageW(package_picker, w.CB_SETCURSEL, 1 if keep else 0, 0)
    set_text(filter_hint, package_hint if name != "" else "未找到前台应用，请重新展开")
    if current != "" && !keep {show_status("前台应用已切换，已选择全部应用")}
    // 重新展开让 Win32 按新条目数计算高度。
    w.SendMessageW(package_picker, w.CB_SHOWDROPDOWN, 1, 0)
}

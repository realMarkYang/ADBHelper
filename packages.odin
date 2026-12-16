package main

import w "core:sys/windows"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

package_hint :: "Package filter"
packages: Command
packages_started: time.Tick

add_package :: proc(name: string) {
    w.SendMessageW(package_input, w.CB_ADDSTRING, 0, w.LPARAM(uintptr(rawptr(wide(name)))))
}

reset_packages :: proc() {
    // 切换设备后丢弃旧查询，即使工作线程已经返回也不能复用它的结果。
    if packages.worker != nil {sync.atomic_store(&packages.stop, true)}
    w.SendMessageW(package_input, w.CB_RESETCONTENT, 0, 0)
    add_package("All packages")
    w.SendMessageW(package_input, w.CB_SETCURSEL, 0, 0)
    set_text(filter_hint, package_hint)
}

selected_package :: proc() -> string {
    if w.SendMessageW(package_input, w.CB_GETCURSEL, 0, 0) <= 0 {return ""}
    buf: [257]u16
    n := w.GetWindowTextW(package_input, &buf[0], len(buf))
    name, _ := w.utf16_to_utf8(buf[:n])
    return name
}

query_packages :: proc() {
    if packages.worker != nil || task.worker != nil || selected < 0 || devices[selected].state != "device" {return}
    packages_started = time.tick_now()
    // 只查询前台 Activity，不枚举后台进程或服务。
    query :: "dumpsys activity activities | grep -E '^[[:space:]]*(mFocusedApp|topResumedActivity|mResumedActivity|ResumedActivity)[:=]'"
    if start(&packages, adb_path, "-s", devices[selected].serial, "shell", query) {
        set_text(filter_hint, "Package filter  (loading...)")
    } else {
        set_text(filter_hint, "Cannot load packages. Reopen to retry.")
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
    if packages.worker == nil {return}
    if !thread.is_done(packages.worker) {
        if time.tick_since(packages_started) > 12*time.Second {sync.atomic_store(&packages.stop, true)}
        return
    }
    thread.join(packages.worker)
    thread.destroy(packages.worker)
    defer packages = {}
    if closing {return}
    name := ""
    if !packages.stop && packages.success && !packages.overflow {
        name = foreground_package(string(packages.output[:packages.count]))
    }
    trace("packages", "Foreground: %s", name)
    current := selected_package()
    opened := w.SendMessageW(package_input, w.CB_GETDROPPEDSTATE, 0, 0) != 0
    if opened {w.SendMessageW(package_input, w.CB_SHOWDROPDOWN, 0, 0)}
    w.SendMessageW(package_input, w.CB_RESETCONTENT, 0, 0)
    add_package("All packages")
    if name != "" {add_package(name)}
    keep := current != "" && current == name
    w.SendMessageW(package_input, w.CB_SETCURSEL, 1 if keep else 0, 0)
    set_text(filter_hint, package_hint if name != "" else "No foreground app found. Reopen to retry.")
    if current != "" && !keep {set_text(status, "Foreground app changed. All packages selected.")}
    // 重新展开让 Win32 按新条目数计算高度。
    if opened {w.SendMessageW(package_input, w.CB_SHOWDROPDOWN, 1, 0)}
}

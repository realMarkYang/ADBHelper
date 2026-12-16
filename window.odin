package main

import w "core:sys/windows"
import "core:strings"
import "core:fmt"
import "core:time"
import "core:sync"
import "core:thread"

background :: w.COLORREF(0xf9f6f4)
font, heading, symbols, small: w.HFONT
version_label: w.HWND
icons: [3]w.HWND
hint, filter_hint, saved_link: w.HWND
connected: bool
dpi: i32

px :: proc(value: i32) -> i32 {
    return (value*dpi + 48)/96
}

paint_background :: proc(dc: w.HDC, area: ^w.RECT) {
    brush := w.GetStockObject(w.DC_BRUSH)
    w.SetDCBrushColor(dc, background)
    w.FillRect(dc, area, w.HBRUSH(brush))
    old_brush := w.SelectObject(dc, brush)
    old_pen := w.SelectObject(dc, w.GetStockObject(w.DC_PEN))
    w.SetDCBrushColor(dc, 0xffffff)
    w.SetDCPenColor(dc, 0xe9e4e0)
    panels := [3][2]i32{{16,112}, {124,212}, {224,420}}
    for panel in panels {
        w.RoundRect(dc, px(16), px(panel[0]), px(504), px(panel[1]), px(16), px(16))
    }
    if connected {
        w.SelectObject(dc, w.GetStockObject(w.NULL_PEN))
        w.SetDCBrushColor(dc, 0x50af20)
        w.Ellipse(dc, px(36), px(78), px(47), px(89))
    }
    w.SelectObject(dc, old_pen)
    w.SelectObject(dc, old_brush)
}

label_colors :: proc(dc: w.HDC, child: w.HWND) -> w.LRESULT {
    color: w.COLORREF = 0x29231e
    surface: w.COLORREF = 0xffffff
    if child == status || child == saved_link {surface = background}
    if child == version_label {
        surface = background
        color = 0x625950
    }
    if child == hint || child == filter_hint || child == connection {color = 0x6e6056}
    if child == connection && connected {color = 0x437610}
    if child == icons[0] || child == icons[1] || child == icons[2] {color = 0xb46100}
    w.SetTextColor(dc, color)
    w.SetBkColor(dc, surface)
    w.SetDCBrushColor(dc, surface)
    return w.LRESULT(uintptr(w.GetStockObject(w.DC_BRUSH)))
}

create_controls :: proc(hwnd: w.HWND, style: u32) {
    dpi = i32(w.GetDpiForWindow(hwnd))
    rect := w.RECT{0, 0, px(520), px(546)}
    w.AdjustWindowRect(&rect, style, false)
    w.SetWindowPos(hwnd, nil, 0, 0, rect.right-rect.left, rect.bottom-rect.top, w.SWP_NOMOVE | w.SWP_NOZORDER)
    caption := background
    w.DwmSetWindowAttribute(hwnd, u32(w.DWMWINDOWATTRIBUTE.DWMWA_CAPTION_COLOR), &caption, size_of(caption))
    font = w.CreateFontW(-px(14), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 0, 0, wide("Segoe UI"))
    small = w.CreateFontW(-px(12), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 0, 0, wide("Segoe UI"))
    heading = w.CreateFontW(-px(18), 0, 0, 0, 600, 0, 0, 0, 1, 0, 0, 0, 0, wide("Segoe UI"))
    symbols = w.CreateFontW(-px(21), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 0, 0, wide("Segoe MDL2 Assets"))

    control :: proc(parent: w.HWND, class, label: string, flags: u32, x,y,width,height: i32, face: w.HFONT = nil) -> w.HWND {
        child := w.CreateWindowExW(0, wide(class), wide(label), w.WS_CHILD | w.WS_VISIBLE | flags,
            px(x), px(y), px(width), px(height), parent, nil, nil, nil)
        w.SendMessageW(child, w.WM_SETFONT, w.WPARAM(uintptr(face if face != nil else font)), 1)
        return child
    }
    icons[0] = control(hwnd, "STATIC", "\ue1c9", w.SS_CENTERIMAGE, 36, 32, 28, 30, symbols)
    control(hwnd, "STATIC", "Device", w.SS_CENTERIMAGE, 70, 32, 84, 30, heading)
    combo = control(hwnd, "COMBOBOX", "", w.CBS_DROPDOWNLIST | w.WS_VSCROLL | w.WS_TABSTOP, 158, 32, 326, 250)
    w.SendMessageW(combo, w.CB_SETITEMHEIGHT, ~w.WPARAM(0), w.LPARAM(px(24)))
    connection = control(hwnd, "STATIC", "Checking devices...", 0, 36, 74, 448, 24)

    icons[1] = control(hwnd, "STATIC", "\ue896", w.SS_CENTERIMAGE, 36, 140, 28, 30, symbols)
    control(hwnd, "STATIC", "Install APK", w.SS_CENTERIMAGE, 70, 140, 212, 30, heading)
    hint = control(hwnd, "STATIC", "Drop an APK here or browse for a file.", 0, 70, 173, 280, 24)
    browse = control(hwnd, "BUTTON", "Browse...", w.WS_TABSTOP, 360, 150, 124, 36)

    icons[2] = control(hwnd, "STATIC", "\ue8fd", w.SS_CENTERIMAGE, 36, 242, 28, 30, symbols)
    control(hwnd, "STATIC", "Device logs", w.SS_CENTERIMAGE, 70, 242, 205, 30, heading)
    folder_button = control(hwnd, "BUTTON", "Open Logs Folder", w.WS_TABSTOP, 328, 240, 156, 34)
    filter_hint = control(hwnd, "STATIC", package_hint, 0, 36, 286, 448, 22)
    package_input = control(hwnd, "COMBOBOX", "", w.CBS_DROPDOWNLIST | w.WS_VSCROLL | w.WS_TABSTOP, 36, 311, 448, 300)
    w.SendMessageW(package_input, w.CB_SETITEMHEIGHT, ~w.WPARAM(0), w.LPARAM(px(24)))
    reset_packages()
    record = control(hwnd, "BUTTON", "Start Recording", w.WS_TABSTOP | w.BS_DEFPUSHBUTTON, 36, 360, 448, 40)
    status = control(hwnd, "STATIC", "Ready", w.SS_NOPREFIX, 26, 434, 468, 64)
    // SysLink 仅在成功保存时替换状态文本，支持 Tab 和 Enter。
    saved_link = control(hwnd, "SysLink", "", w.WS_TABSTOP, 26, 434, 468, 64)
    w.ShowWindow(saved_link, w.SW_HIDE)
    // 从应用清单读取版本，避免界面与发布版本分开维护。
    manifest :: #load("app.manifest", string)
    _, _, identity := strings.partition(manifest, "<assemblyIdentity ")
    _, _, version := strings.partition(identity, `version="`)
    app_version, _, _ := strings.partition(version, `"`)
    compiler :: #config(COMPILER_VERSION, ODIN_VERSION)
    // 日志区下沿为 498，版本信息独占下方两行，与日志区右边缘对齐。
    footer := fmt.tprintf("Android Test Tool v%s  (%s)\r\nOdin %s", app_version, "Debug" if ODIN_DEBUG else "Release", compiler)
    version_label = control(hwnd, "STATIC", footer, w.SS_RIGHT | w.SS_NOPREFIX, 26, 504, 468, 34, small)
    w.DragAcceptFiles(hwnd, true)
    update_controls()
}

folder_button, package_input: w.HWND
install_time: time.Tick
last_second: int

install_apk :: proc(path: string) {
    if selected < 0 || devices[selected].state != "device" {
        set_text(status, "Connect and authorize a device first.")
        return
    }
    if !strings.has_suffix(strings.to_lower(path, context.temp_allocator), ".apk") {
        set_text(status, "Choose a single APK file.")
        return
    }
    // Finish the transfer before opening a package installer session.
    if start(&task, adb_path, "-s", devices[selected].serial, "install", "--no-streaming", "-r", path) {
        install_time = time.tick_now()
        last_second = 0
        set_text(browse, "Cancel")
        set_text(status, "Sending APK... Keep the phone connected.")
        update_controls()
    } else {
        set_text(status, "Invalid device or APK path.")
    }
}

choose_apk :: proc(hwnd: w.HWND) {
    // A common dialog runs its own message loop. Freeze selection until it returns.
    locked = true
    defer locked = false
    path: [32768]u16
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
    defer w.DragFinish(drop)
    if closing || task.worker != nil || locked {return}
    if w.DragQueryFileW(drop, 0xffffffff, nil, 0) != 1 {
        set_text(status, "Drop one APK at a time.")
        return
    }
    path: [32768]u16
    n := w.DragQueryFileW(drop, 0, &path[0], len(path))
    name, _ := w.utf16_to_utf8(path[:n])
    install_apk(name)
}

poll_task :: proc() {
    if task.worker == nil {return}
    if !thread.is_done(task.worker) {
        if task.lookup != "" {return}
        if task.file != nil {show_duration()}
        if task.file == nil && !sync.atomic_load(&task.stop) {
            seconds := int(time.tick_since(install_time)/time.Second)
            if seconds != last_second {
                last_second = seconds
                set_text(status, fmt.tprintf("Sending or installing APK   %02d:%02d\nKeep the phone unlocked and check for prompts.", seconds/60, seconds%60))
            }
        }
        return
    }
    // join 后才能读取结果。包名查询可能立即复用 task 启动 logcat。
    thread.join(task.worker)
    thread.destroy(task.worker)
    result := string(task.output[:task.count])
    if task.lookup != "" {
        finish_lookup(result)
        return
    }
    if task.file == nil {set_text(browse, "Browse...")}
    if task.file != nil {
        finish_log()
    } else if disconnected {
        set_text(status, "Device disconnected. Check the installation on the phone.")
    } else if task.success && strings.contains(result, "Success") && !strings.contains(result, "Failure [") {
        set_text(status, "APK installed successfully.")
    } else if task.stop {
        set_text(status, "Stopped waiting. Check the phone before trying again.")
    } else if strings.contains(result, "INSTALL_FAILED_USER_RESTRICTED") {
        set_text(status, "Installation blocked. Check USB installation settings on the phone.")
    } else if strings.contains(result, "failed to stat") || strings.contains(result, "cannot stat") {
        set_text(status, "Cannot read the APK. Check its location and permissions.")
    } else if strings.contains(result, "UPDATE_INCOMPATIBLE") {
        set_text(status, "Signature mismatch. Ask for a build signed with the same key.")
    } else if strings.contains(result, "VERSION_DOWNGRADE") {
        set_text(status, "A newer version is installed. Choose a newer APK.")
    } else if strings.contains(result, "INSUFFICIENT_STORAGE") {
        set_text(status, "Free up space on the phone and try again.")
    } else {
        set_text(status, "Install failed. Check the APK and allow installation on the phone.")
    }
    task = {}
    if disconnected && scan.worker == nil {scan_time = {}}
    disconnected = false
    update_controls()
}


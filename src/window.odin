package main

import w "core:sys/windows"
import "core:fmt"
import "core:sync"

device_picker, connection, status, browse, record: w.HWND
folder_button, package_picker: w.HWND

background :: w.COLORREF(0xf9f6f4)
font, heading, symbols, small: w.HFONT
version_label: w.HWND
icons: [3]w.HWND
hint, filter_hint, saved_link: w.HWND
connected: bool
dpi: i32

// 布局单位按 Windows 的 100% 缩放定义，正坐标转换为像素时四舍五入。
DEFAULT_DPI :: 96
px :: proc(value: i32) -> i32 {
    return (value*dpi + DEFAULT_DPI/2)/DEFAULT_DPI
}

paint_background :: proc(dc: w.HDC, area: ^w.RECT) {
    brush := w.GetStockObject(w.DC_BRUSH)
    w.SetDCBrushColor(dc, background)
    w.FillRect(dc, area, w.HBRUSH(brush))
    // 画刷负责填充，画笔负责轮廓。SelectObject 返回之前的对象，退出前要恢复，
    // 因为 WM_PRINTCLIENT 传入的 DC 可能还要交给其他控件使用。
    old_brush := w.SelectObject(dc, brush)
    old_pen := w.SelectObject(dc, w.GetStockObject(w.DC_PEN))
    w.SetDCBrushColor(dc, 0xffffff)
    w.SetDCPenColor(dc, 0xe9e4e0)
    panels := [3][2]i32{{16,112}, {124,212}, {224,420}}
    for panel in panels {
        w.RoundRect(dc, px(16), px(panel[0]), px(504), px(panel[1]), px(16), px(16))
    }
    if connected {
        // 使用空画笔去掉圆点轮廓。这里用的都是系统库存对象，无需 DeleteObject。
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

// 子控件坐标相对父窗口客户区，销毁父窗口时 Windows 会一并销毁子控件。
control :: proc(parent: w.HWND, class, label: string, flags: u32,
                x, y, width, height: i32, face: w.HFONT = nil) -> w.HWND {
    child := w.CreateWindowExW(0, wide(class), wide(label), w.WS_CHILD | w.WS_VISIBLE | flags,
                               px(x), px(y), px(width), px(height), parent, nil, nil, nil)
    selected_font := face if face != nil else font
    w.SendMessageW(child, w.WM_SETFONT, w.WPARAM(uintptr(selected_font)), 1)
    return child
}

create_controls :: proc(hwnd: w.HWND, style: u32) {
    dpi = i32(w.GetDpiForWindow(hwnd))
    rect := w.RECT{0, 0, px(520), px(546)}
    // 设计尺寸指客户区。先加上标题栏和边框，再设置外框尺寸，确保底部版本信息有足够空间。
    w.AdjustWindowRect(&rect, style, false)
    width  := rect.right - rect.left
    height := rect.bottom - rect.top

    // 首次显示前按所在显示器的工作区居中，避开任务栏。查询失败时沿用系统默认位置。
    monitor := w.MonitorFromWindow(hwnd, .MONITOR_DEFAULTTONEAREST)
    info := w.MONITORINFO{cbSize = size_of(w.MONITORINFO)}
    if w.GetMonitorInfoW(monitor, &info) {
        area := info.rcWork
        x := area.left + max(0, (area.right - area.left - width) / 2)
        y := area.top + max(0, (area.bottom - area.top - height) / 2)
        w.SetWindowPos(hwnd, nil, x, y, width, height, w.SWP_NOZORDER)
    } else {
        w.SetWindowPos(hwnd, nil, 0, 0, width, height, w.SWP_NOMOVE | w.SWP_NOZORDER)
    }

    caption := background
    w.DwmSetWindowAttribute(hwnd, u32(w.DWMWINDOWATTRIBUTE.DWMWA_CAPTION_COLOR), &caption, size_of(caption))
    // 负高度指定字符高度，单位为设备像素。图标控件单独使用 Segoe MDL2 Assets。
    font = w.CreateFontW(-px(14), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 0, 0, wide("Segoe UI"))
    small = w.CreateFontW(-px(12), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 0, 0, wide("Segoe UI"))
    heading = w.CreateFontW(-px(18), 0, 0, 0, 600, 0, 0, 0, 1, 0, 0, 0, 0, wide("Segoe UI"))
    symbols = w.CreateFontW(-px(21), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 0, 0, wide("Segoe MDL2 Assets"))

    icons[0] = control(hwnd, "STATIC", "\ue1c9", w.SS_CENTERIMAGE, 36, 32, 28, 30, symbols)
    control(hwnd, "STATIC", "Device", w.SS_CENTERIMAGE, 70, 32, 84, 30, heading)
    device_picker = control(hwnd, "COMBOBOX", "", w.CBS_DROPDOWNLIST | w.WS_VSCROLL | w.WS_TABSTOP, 158, 32, 326, 250)
    // WPARAM 的全 1 表示索引 -1，设置收起时的选择框高度。创建时的高度还包括下拉列表。
    w.SendMessageW(device_picker, w.CB_SETITEMHEIGHT, ~w.WPARAM(0), w.LPARAM(px(24)))
    connection = control(hwnd, "STATIC", "Checking devices...", 0, 36, 74, 448, 24)

    icons[1] = control(hwnd, "STATIC", "\ue896", w.SS_CENTERIMAGE, 36, 140, 28, 30, symbols)
    control(hwnd, "STATIC", "Install APK", w.SS_CENTERIMAGE, 70, 140, 212, 30, heading)
    hint = control(hwnd, "STATIC", "Drop an APK here or browse for a file.", 0, 70, 173, 280, 24)
    browse = control(hwnd, "BUTTON", "Browse...", w.WS_TABSTOP, 360, 150, 124, 36)

    icons[2] = control(hwnd, "STATIC", "\ue8fd", w.SS_CENTERIMAGE, 36, 242, 28, 30, symbols)
    control(hwnd, "STATIC", "Device logs", w.SS_CENTERIMAGE, 70, 242, 205, 30, heading)
    folder_button = control(hwnd, "BUTTON", "Open Logs Folder", w.WS_TABSTOP, 328, 240, 156, 34)
    filter_hint = control(hwnd, "STATIC", package_hint, 0, 36, 286, 448, 22)
    package_picker = control(hwnd, "COMBOBOX", "", w.CBS_DROPDOWNLIST | w.WS_VSCROLL | w.WS_TABSTOP, 36, 311, 448, 300)
    w.SendMessageW(package_picker, w.CB_SETITEMHEIGHT, ~w.WPARAM(0), w.LPARAM(px(24)))
    reset_packages()
    record = control(hwnd, "BUTTON", "Start Recording", w.WS_TABSTOP | w.BS_DEFPUSHBUTTON, 36, 360, 448, 40)
    status = control(hwnd, "STATIC", "Ready", w.SS_NOPREFIX, 26, 434, 468, 64)
    // SysLink 仅在成功保存时替换状态文本，支持 Tab 和 Enter。
    saved_link = control(hwnd, "SysLink", "", w.WS_TABSTOP, 26, 434, 468, 64)
    w.ShowWindow(saved_link, w.SW_HIDE)
    compiler :: #config(COMPILER_VERSION, ODIN_VERSION)

    // 日志区下沿为 498，版本信息独占下方两行，与日志区右边缘对齐。
    footer := fmt.tprintf("%s v%s - %s\r\nOdin %s", APP_NAME, APP_VERSION, "Debug" if ODIN_DEBUG else "Release", compiler)
    version_label = control(hwnd, "STATIC", footer, w.SS_RIGHT | w.SS_NOPREFIX, 26, 504, 468, 34, small)
    w.DragAcceptFiles(hwnd, true)
    update_controls()
}

set_text :: proc(control: w.HWND, label: string) {
    w.SetWindowTextW(control, wide(label))
}

show_status :: proc(message: string) {
    trace("ui", "%s", message)
    if saved_link != nil {
        w.ShowWindow(saved_link, w.SW_HIDE)
        w.ShowWindow(status, w.SW_SHOWNA)
    }
    set_text(status, message)
}

update_controls :: proc() {
    ready := device_ready()
    idle := task.kind == .Idle
    stopping := sync.atomic_load(&task.stop)
    can_install := ready && idle || task.kind == .Install && !stopping
    can_record := ready && idle || task.kind == .Record && !stopping

    if connected != ready {
        connected = ready
        x: i32 = 54 if ready else 36
        w.MoveWindow(connection, px(x), px(74), px(484-x), px(24), true)
        area := w.RECT{px(35), px(74), px(54), px(98)}
        // 移动文字控件后只标记圆点区域需要重绘。实际绘制在 WM_PAINT 中完成，断开时由背景覆盖旧圆点。
        w.InvalidateRect(w.GetParent(connection), &area, false)
    }
    w.EnableWindow(device_picker, w.BOOL(!choosing_apk && idle))
    w.EnableWindow(package_picker, w.BOOL(!choosing_apk && ready && idle))
    w.EnableWindow(browse, w.BOOL(!choosing_apk && can_install))
    w.EnableWindow(record, w.BOOL(!choosing_apk && can_record))

    if selected < 0 {
        set_text(connection, "No device. Connect a phone and enable USB debugging.")
        return
    }
    switch devices[selected].state {
    case "device":       set_text(connection, "Connected")
    case "unauthorized": set_text(connection, "Unlock the phone and allow USB debugging.")
    case "offline":      set_text(connection, "Offline. Reconnect the USB cable.")
    case:                set_text(connection, "Unavailable. Reconnect the device.")
    }
}

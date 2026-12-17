package main

import w "core:sys/windows"
import "core:fmt"
import "core:sync"

device_picker, connection, status, browse, record: w.HWND
capture_button, image_folder, tap_box, retry_taps: w.HWND
video_button, video_folder, video_status, native_quality: w.HWND
folder_button, package_picker: w.HWND

background :: w.COLORREF(0xf9f7f5)
font, heading, symbols, small, link_font: w.HFONT
version_label: w.HWND
icons: [4]w.HWND
hint, filter_hint, saved_link: w.HWND
connected, warning, keyboard_focus: bool
log_info: w.HWND
dpi: i32
STATUS_Y :: 540
STATUS_HEIGHT :: 28
CLIENT_HEIGHT :: STATUS_Y + STATUS_HEIGHT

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

    panels := [4][2]i32{{16,88}, {100,174}, {186,300}, {312,454}}
    for panel in panels {
        w.RoundRect(dc, px(16), px(panel[0]), px(504), px(panel[1]), px(18), px(18))
    }
    w.SelectObject(dc, w.GetStockObject(w.NULL_PEN))
    w.SetDCBrushColor(dc, 0x88929c)
    if connected {w.SetDCBrushColor(dc, 0x51851a)}
    w.Ellipse(dc, px(36), px(47), px(46), px(57))
    bar := w.RECT{0,px(STATUS_Y),px(520),px(CLIENT_HEIGHT)}
    w.SetDCBrushColor(dc, status_color())
    w.FillRect(dc, &bar, w.HBRUSH(brush))
    w.SelectObject(dc, old_pen)
    w.SelectObject(dc, old_brush)
}

// Win32 COLORREF 按 BGR 排列。异常优先，其余状态由设备连接决定。
status_color :: proc() -> w.COLORREF {
    if warning {return 0x65bdf9}
    return 0x51851a if connected else 0x706961
}

label_colors :: proc(dc: w.HDC, child: w.HWND) -> w.LRESULT {
    color: w.COLORREF = 0x29231e
    surface: w.COLORREF = 0xffffff
    if child == status {
        surface = status_color()
        color = 0x142636 if warning else 0xffffff
    }
    if child == icons[0] {surface = background}
    if child == version_label {
        surface = background
        color = 0x625950
    }
    if child == video_status || child == log_info || child == hint || child == filter_hint || child == connection {color = 0x6e6056}
    if child == connection && connected {color = 0x51851a}
    if child == icons[0] || child == icons[1] || child == icons[2] || child == icons[3] {color = 0xb46100}
    if child == update_background || child == update_label {
        surface = UPDATE_BAR_COLOR
        color = 0xffffff
    }
    w.SetTextColor(dc, color)
    w.SetBkColor(dc, surface)
    w.SetDCBrushColor(dc, surface)
    return w.LRESULT(uintptr(w.GetStockObject(w.DC_BRUSH)))
}

// 子控件坐标相对父窗口客户区，销毁父窗口时 Windows 会一并销毁子控件。
control :: proc(parent: w.HWND, class, label: string, flags: u32,
                x, y, width, height: i32, face: w.HFONT = nil) -> w.HWND {
    child := w.CreateWindowExW(0, wide(class), wide(label), w.WS_CHILD | w.WS_VISIBLE | w.WS_CLIPSIBLINGS | flags,
                               px(x), px(y), px(width), px(height), parent, nil, nil, nil)
    selected_font := face if face != nil else font
    w.SendMessageW(child, w.WM_SETFONT, w.WPARAM(uintptr(selected_font)), 1)
    return child
}

create_controls :: proc(hwnd: w.HWND, style: u32) {
    dpi = i32(w.GetDpiForWindow(hwnd))
    rect := w.RECT{0, 0, px(520), px(CLIENT_HEIGHT)}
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
    font = w.CreateFontW(-px(14), 0, 0, 0, 400, 0, 0, 0, 134, 0, 0, 5, 0, wide("Microsoft YaHei UI"))
    // 下划线随字形缩放，与目录名称等宽。
    link_font = w.CreateFontW(-px(14), 0, 0, 0, 400, 0, 1, 0, 134, 0, 0, 5, 0, wide("Microsoft YaHei UI"))
    small = w.CreateFontW(-px(12), 0, 0, 0, 400, 0, 0, 0, 134, 0, 0, 5, 0, wide("Microsoft YaHei UI"))
    heading = w.CreateFontW(-px(18), 0, 0, 0, 600, 0, 0, 0, 134, 0, 0, 5, 0, wide("Microsoft YaHei UI"))
    symbols = w.CreateFontW(-px(21), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, wide("Segoe MDL2 Assets"))

    connection = control(hwnd, "STATIC", "未连接", w.SS_CENTERIMAGE, 56, 36, 92, 32, heading)
    combo :: w.CBS_DROPDOWNLIST | w.WS_VSCROLL | w.WS_TABSTOP
    device_picker = control(hwnd, "COMBOBOX", "", combo, 154, 36, 330, 250)
    w.SendMessageW(device_picker, w.CB_SETITEMHEIGHT, ~w.WPARAM(0), w.LPARAM(px(26)))

    icons[1] = control(hwnd, "STATIC", "\ue896", w.SS_CENTERIMAGE, 36, 112, 26, 28, symbols)
    control(hwnd, "STATIC", "安装应用", w.SS_CENTERIMAGE, 68, 112, 180, 28, heading)
    hint = control(hwnd, "STATIC", "将 APK 文件拖到窗口即可安装", 0, 68, 141, 240, 22)
    browse = action(hwnd, "选择安装包", 348, 118, 136)

    icons[2] = control(hwnd, "STATIC", "\ue722", w.SS_CENTERIMAGE, 36, 200, 26, 28, symbols)
    control(hwnd, "STATIC", "屏幕采集", w.SS_CENTERIMAGE, 68, 200, 126, 28, heading)
    native_quality = control(hwnd, "BUTTON", "原生码率", w.WS_TABSTOP | w.BS_AUTOCHECKBOX, 268, 200, 102, 28)
    tap_box = control(hwnd, "BUTTON", "显示触点", w.WS_TABSTOP | w.BS_AUTOCHECKBOX, 382, 200, 102, 28)
    retry_taps = action(hwnd, "重新查询", 382, 195, 102)
    w.ShowWindow(retry_taps, w.SW_HIDE)
    video_status = control(hwnd, "STATIC", "无声录屏 · 最长 3 分钟", w.SS_CENTERIMAGE, 36, 245, 200, 36)
    capture_button = action(hwnd, "截屏", 246, 244, 92)
    video_button = action(hwnd, "开始录屏", 348, 244, 136)

    icons[3] = control(hwnd, "STATIC", "\ue8fd", w.SS_CENTERIMAGE, 36, 325, 26, 28, symbols)
    control(hwnd, "STATIC", "设备日志", w.SS_CENTERIMAGE, 68, 325, 130, 28, heading)
    filter_hint = control(hwnd, "STATIC", package_hint, w.SS_RIGHT | w.SS_CENTERIMAGE, 202, 325, 282, 28)
    package_picker = control(hwnd, "COMBOBOX", "", combo, 36, 368, 302, 300)
    w.SendMessageW(package_picker, w.CB_SETITEMHEIGHT, ~w.WPARAM(0), w.LPARAM(px(28)))
    reset_packages()
    record = action(hwnd, "开始采集", 348, 365, 136)
    log_info = control(hwnd, "STATIC", "日志将实时写入电脑", w.SS_NOPREFIX, 36, 413, 448, 36, small)
    saved_link = control(hwnd, "SysLink", "", w.WS_TABSTOP, 36, 410, 448, 40)
    w.ShowWindow(saved_link, w.SW_HIDE)

    // 目录入口集中在同一行，避免被误认为另一组采集操作。
    icons[0] = control(hwnd, "STATIC", "\ue8da", w.SS_CENTERIMAGE, 26, 467, 28, 34, symbols)
    image_folder = action(hwnd, "截图目录", 56, 466, 92)
    video_folder = action(hwnd, "视频目录", 152, 466, 92)
    folder_button = action(hwnd, "日志目录", 248, 466, 92)
    compiler :: #config(COMPILER_VERSION, ODIN_VERSION)
    footer := fmt.tprintf("%s v%s · %s\r\nCompiler:%s", APP_NAME, APP_VERSION, "debug" if ODIN_DEBUG else "release", compiler)
    version_label = control(hwnd, "STATIC", footer, w.SS_RIGHT | w.SS_NOPREFIX, 20, 504, 478, 34, small)
    status = control(hwnd, "STATIC", "未连接设备，请连接手机并开启 USB 调试", w.SS_NOPREFIX | w.SS_CENTERIMAGE, 20, STATUS_Y, 480, STATUS_HEIGHT)
    create_update_bar(hwnd)
    w.DragAcceptFiles(hwnd, true)
    update_controls()
}

set_text :: proc(control: w.HWND, label: string) {
    if control == nil {return}
    w.SetWindowTextW(control, wide(label))
    w.InvalidateRect(control, nil, true)
}

show_status :: proc(message: string, error := false) {
    trace("ui", "%s", message)
    warning = error
    set_text(status, message)
    area := w.RECT{0, px(STATUS_Y), px(520), px(CLIENT_HEIGHT)}
    w.InvalidateRect(w.GetParent(status), &area, false)
    w.InvalidateRect(status, nil, true)
}

show_error :: proc(message: string) {show_status(message, true)}

update_controls :: proc() {
    ready := device_ready()
    idle := task.kind == .Idle
    stopping := sync.atomic_load(&task.stop)
    can_install := ready && idle || task.kind == .Install && !stopping
    can_record := ready && idle || task.kind == .Record && !stopping

    sync_device()
    if connected != ready {
        connected = ready
        w.InvalidateRect(w.GetParent(connection), nil, false)
    }
    w.EnableWindow(native_quality, w.BOOL(video.phase == .Idle && !choosing_apk))
    w.EnableWindow(tap_box, w.BOOL(ready && taps.known && taps.command.worker == nil && !choosing_apk))
    w.EnableWindow(retry_taps, w.BOOL(ready && taps.command.worker == nil && !choosing_apk))
    w.EnableWindow(device_picker, w.BOOL(!choosing_apk && idle && video.phase == .Idle))
    w.EnableWindow(package_picker, w.BOOL(!choosing_apk && ready && idle))
    w.EnableWindow(browse, w.BOOL(!choosing_apk && can_install))
    can_video := video.phase == .Recording || video.phase == .Idle && ready
    w.EnableWindow(video_button, w.BOOL(can_video && !choosing_apk))
    w.EnableWindow(capture_button, w.BOOL(ready && capture.worker == nil && !choosing_apk))
    w.EnableWindow(record, w.BOOL(!choosing_apk && can_record))

    set_text(connection, "已连接" if ready else "未连接")
}

// 保留原生按钮的焦点、键盘和辅助功能，WM_DRAWITEM 只接管外观。
action :: proc(hwnd: w.HWND, title: string, x, y, width: i32) -> w.HWND {
    return control(hwnd, "BUTTON", title, w.WS_TABSTOP | w.BS_OWNERDRAW, x, y, width, 38)
}

Draw_Item :: struct {
    kind, id, index, action, state: u32,
    child: w.HWND,
    dc: w.HDC,
    rect: w.RECT,
    data: uintptr,
}

draw_button :: proc(item: ^Draw_Item) {
    dc, child := item.dc, item.child
    if child == update_download || child == update_close {
        draw_update_button(item)
        return
    }
    folder := child == image_folder || child == video_folder || child == folder_button
    primary := child == video_button || child == record || child == browse
    fill, ink := w.COLORREF(0xf9eee3), w.COLORREF(0x95531d)
    if primary {fill, ink = 0x9b5521, 0xffffff}
    if folder {fill = background}
    if (child == video_button && video.phase == .Recording) || (child == record && task.kind == .Record) || (child == browse && task.kind == .Install) {
        fill, ink = 0x4134b3, 0xffffff
    }
    if item.state & 4 != 0 {fill, ink = 0xf4f1ee, 0x938678}
    brush := w.HBRUSH(w.GetStockObject(w.DC_BRUSH))
    face := w.SelectObject(dc, w.HGDIOBJ(link_font if folder else font))
    w.SetDCBrushColor(dc, fill)
    w.FillRect(dc, &item.rect, brush)

    // 按下时用两层窄边模拟内阴影，文字和主体色保持不变。
    if item.state & 1 != 0 {
        shades :: [?]u32{216, 238}
        for shade, i in shades {
            rgb := u32(fill)
            shadow := ((rgb & 0xff)*shade >> 8) |
                      (((rgb >> 8 & 0xff)*shade >> 8) << 8) |
                      (((rgb >> 16 & 0xff)*shade >> 8) << 16)
            w.SetDCBrushColor(dc, w.COLORREF(shadow))
            a, b := px(i32(i)), px(i32(i+1))
            top := w.RECT{a, a, item.rect.right, b}
            left := w.RECT{a, b, b, item.rect.bottom}
            w.FillRect(dc, &top, brush)
            w.FillRect(dc, &left, brush)
        }
    }
    w.SetTextColor(dc, ink)
    w.SetBkColor(dc, fill)
    label: [64]u16
    n := w.GetWindowTextW(child, &label[0], len(label))
    // 水平居中、垂直居中、单行绘制。
    w.DrawTextW(dc, cast(cstring16)rawptr(&label[0]), n, &item.rect, w.DrawTextFormat(0x25))
    // 鼠标松开后按钮仍有焦点。只在键盘导航时绘制内框，避免留下横线。
    if keyboard_focus && item.state & 0x10 != 0 {
        w.SetDCBrushColor(dc, ink)
        pad := px(3)
        frame := w.RECT{pad, pad, item.rect.right-pad, item.rect.bottom-pad}
        w.FrameRect(dc, &frame, brush)
    }
    w.SelectObject(dc, face)
}

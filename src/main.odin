package main

import w "core:sys/windows"
import "base:runtime"
import "core:os"
import "core:fmt"
import "core:sync"

APP_NAME    :: "ADBHelper"
APP_VERSION :: "0.1.1.2"

choosing_apk, closing: bool

workers_idle :: proc() -> bool {
    return task.worker == nil && scan.worker == nil && packages.worker == nil
}

main :: proc() {
    trace("app", "Starting, embedded ADB=%t", embed_adb)
    defer trace("app", "Exited")
    hwnd := create_window()
    if hwnd == nil {return}
    // 子控件只借用 WM_SETFONT 传入的字体。等窗口销毁后，由创建字体的程序统一释放。
    defer w.DeleteObject(w.HGDIOBJ(font))
    defer w.DeleteObject(w.HGDIOBJ(small))
    defer w.DeleteObject(w.HGDIOBJ(heading))
    defer w.DeleteObject(w.HGDIOBJ(symbols))

    local := os.get_env("LOCALAPPDATA", context.temp_allocator)
    if local != "" {logs = fmt.aprintf("%s\\AndroidTestTool\\Logs", local)}
    defer delete(logs)
    defer delete(log_path)
    defer delete(devices)
    defer delete(listing)

    adb_path = prepare_adb(local)
    defer delete(adb_path)
    trace("app", "ADB path: %s", adb_path)
    if adb_path == "" || !os.is_file(adb_path) {
        set_text(connection, "Device tools missing. Ask for the complete build.")
        show_status("Check the tool files and folder permissions, then restart.")
    } else if w.SetTimer(hwnd, 1, 100, nil) == 0 {
        show_status("Could not start device checks. Restart the tool.")
    }

    w.ShowWindow(hwnd, w.SW_SHOW)
    msg: w.MSG
    for w.GetMessageW(&msg, nil, 0, 0) > 0 {
        free_all(context.temp_allocator)
        // 让系统先处理 Tab 焦点切换等导航键。已经消费的消息不能再次 Dispatch。
        if w.IsDialogMessageW(hwnd, &msg) {continue}
        w.TranslateMessage(&msg)
        w.DispatchMessageW(&msg)
    }
}

create_window :: proc() -> w.HWND {
    w.SetProcessDPIAware()      //设置DPI感知, 自行处理DPI缩放
    // ICC_LINK_CLASS 注册保存日志时使用的 SysLink。
    controls := w.INITCOMMONCONTROLSEX{size_of(w.INITCOMMONCONTROLSEX), w.ICC_STANDARD_CLASSES | w.ICC_LINK_CLASS}
    w.InitCommonControlsEx(&controls)
    instance := w.HINSTANCE(w.GetModuleHandleW(nil))
    title := wide(APP_NAME)
    icon_id := uintptr(101) // app.rc
    class := w.WNDCLASSW {
        hInstance = instance, lpfnWndProc = window_proc, lpszClassName = title,
        hIcon = w.LoadIconW(instance, cstring16(rawptr(icon_id))),
        hCursor = w.LoadCursorW(nil, cstring16(w._IDC_ARROW)),
    }
    if w.RegisterClassW(&class) == 0 {return nil}
    // WS_CLIPCHILDREN 让父窗口绘制背景时避开子控件，减少重绘时的覆盖和闪烁。
    style: u32 = w.WS_CAPTION | w.WS_SYSMENU | w.WS_MINIMIZEBOX | w.WS_CLIPCHILDREN
    hwnd := w.CreateWindowExW(0, title, title, style,w.CW_USEDEFAULT, w.CW_USEDEFAULT, 500, 360, nil, nil, instance, nil)
    if hwnd == nil {return nil}
    create_controls(hwnd, style)
    return hwnd
}

// UTF-16 缓冲由临时分配器管理，不能跨消息保存。
wide :: proc(s: string) -> cstring16 {
    return w.utf8_to_wstring(s)
}

// Windows 按系统调用约定回调窗口过程，不会传入 Odin 的隐式 context。
// 进入回调先恢复默认上下文，后面才能使用分配器、字符串和日志函数。
window_proc :: proc "system" (hwnd: w.HWND, msg: u32, wp: w.WPARAM, lp: w.LPARAM) -> w.LRESULT {
    context = runtime.default_context()
    switch msg {
    case w.WM_PAINT:
        // BeginPaint 取得裁剪到待更新区域的设备上下文（DC）。即使只画背景，
        // 也要配对 EndPaint 完成本次重绘，不能在这里自行释放 DC。
        paint: w.PAINTSTRUCT
        dc := w.BeginPaint(hwnd, &paint)
        paint_background(dc, &paint.rcPaint)
        w.EndPaint(hwnd, &paint)
        return 0
    case w.WM_PRINTCLIENT:
        // WM_PRINTCLIENT 由调用者提供 DC，直接复用绘制逻辑，不调用 BeginPaint。
        area: w.RECT
        w.GetClientRect(hwnd, &area)
        paint_background(w.HDC(wp), &area)
        return 0
    case w.WM_CTLCOLORSTATIC:
        // 静态控件绘制前向父窗口询问颜色。wp 是目标 DC，lp 是控件 HWND，
        // 返回值必须是用于填充背景的画刷句柄。
        return label_colors(w.HDC(wp), w.HWND(uintptr(lp)))
    case w.WM_NOTIFY:
        // SysLink 的通知由 WM_NOTIFY 送达。lp 指向以 NMHDR 开头的通知结构，
        // 只在处理这次消息期间借用它。鼠标单击和键盘回车共用打开逻辑。
        header := cast(^w.NMHDR)uintptr(lp)
        if header != nil && header.hwndFrom == saved_link && !closing && !choosing_apk {
            // NMHDR.code 在 64 位 Windows 上仍是 32 位。
            if header.code == u32(w.NM_CLICK & 0xffffffff) || header.code == u32(w.NM_RETURN & 0xffffffff) {
                open_logs(hwnd)
                return 0
            }
        }
    case w.WM_TIMER:
        // 下拉列表展开时暂缓刷新，关闭时等待所有线程释放句柄。
        if choosing_apk {return 0}
        // 100 ms 定时器负责收取后台结果。设备扫描的实际间隔由 poll_devices 控制，
        // 不能在这里同步等待 adb，否则拖动窗口、按停止按钮都会卡住。
        poll_packages()
        if closing || w.SendMessageW(device_picker, w.CB_GETDROPPEDSTATE, 0, 0) == 0 {
            poll_devices()
        }
        poll_task()
        if closing && workers_idle() {w.DestroyWindow(hwnd)}
        return 0

    case w.WM_DROPFILES:
        drop_apk(w.HDROP(wp))
        return 0
    case w.WM_COMMAND:
        if closing || choosing_apk || lp == 0 {return 0}
        // 控件通知的 lp 是发送者 HWND，wp 高 16 位是通知码，低 16 位是控件 ID。
        // 本窗口创建控件时没有分配 ID，所以先按句柄区分来源，再检查通知码。
        handle_control(hwnd, w.HWND(uintptr(lp)), wp >> 16)
        return 0

    case w.WM_CLOSE:
        trace("app", "Closing")
        // 拦截默认的关窗行为。先禁止新操作并向线程发停止信号，保留定时器，
        // 直到最后一个线程退出、日志刷盘完成后再 DestroyWindow。
        closing = true
        w.EnableWindow(hwnd, false)
        if packages.worker != nil {sync.atomic_store(&packages.stop, true)}
        if scan.worker != nil {sync.atomic_store(&scan.stop, true)}
        if task.worker != nil {sync.atomic_store(&task.stop, true)}
        if workers_idle() {w.DestroyWindow(hwnd)}
        return 0
    case w.WM_DESTROY:
        // WM_DESTROY 表示窗口已销毁。投递 WM_QUIT 才会让 GetMessageW 返回 0，
        // 随后 main 退出并执行清理资源的 defer。
        w.PostQuitMessage(0)
        return 0
    }
    //let system to do some default things
    return w.DefWindowProcW(hwnd, msg, wp, lp)
}

handle_control :: proc(hwnd, source: w.HWND, notification: w.WPARAM) {
    switch source {
    case device_picker:
        if notification != w.CBN_SELCHANGE || task.kind != .Idle {return}
        reset_packages()
        selected = int(w.SendMessageW(device_picker, w.CB_GETCURSEL, 0, 0))
        if selected >= 0 {trace("ui", "Selected %s", devices[selected].serial)}
        update_controls()

    case package_picker:
        if notification == w.CBN_DROPDOWN {query_packages()}

    case folder_button:
        open_logs(hwnd)

    case browse:
        if task.kind == .Install {
            sync.atomic_store(&task.stop, true)
            show_status("Cancelling... Check the phone for the final result.")
        } else if task.kind == .Idle && device_ready() {
            choose_apk(hwnd)
        }
        update_controls()

    case record:
        if task.kind == .Record {
            sync.atomic_store(&task.stop, true)
            show_status("Stopping recording...")
            update_controls()
        } else if task.kind == .Idle && device_ready() {
            request_log()
        }
    }
}

package main

import w "core:sys/windows"
import "base:runtime"
import "core:os"
import "core:fmt"
import "core:sync"
import "core:strings"
import "../updater"

APP_NAME    :: "ADBHelper"
APP_VERSION: string

choosing_apk, closing, adb_available: bool

workers_idle :: proc() -> bool {
    return taps.command.worker == nil && video.phase == .Idle && capture.worker == nil && task.worker == nil && scan.worker == nil && packages.worker == nil
}

main :: proc() {
    update := updater.read_config()
    APP_VERSION = strings.clone(update.version)
    defer delete(APP_VERSION)
    base_url := strings.clone(update.base_url)
    defer delete(base_url)

    exit_app, message := updater.handle_arguments(os.args, APP_VERSION, base_url)
    if exit_app {
        if message != "" do w.MessageBoxW(nil, wide(message), wide("ADBHelper 更新"), w.MB_ICONERROR)
        return
    }

    trace("app", "Starting, embedded ADB=%t", embed_adb)
    defer trace("app", "Exited")
    //创建一个父窗口, 按照windows的惯例，若是我们想创建一个带有按钮的窗口之类的控件
    //我们得先创建一个父窗口然后在父窗口里面创建一个子窗口，没错button也是一个窗口:)
    //我们可以拿到一个窗口的句柄，别忘了校验句柄的有效性
    hwnd := create_window() 
    if hwnd == nil do return
    
    defer updater.free_release(pending_update)
    //销毁字体
    defer w.DeleteObject(w.HGDIOBJ(font))
    defer w.DeleteObject(w.HGDIOBJ(link_font))
    defer w.DeleteObject(w.HGDIOBJ(small))
    defer w.DeleteObject(w.HGDIOBJ(heading))
    defer w.DeleteObject(w.HGDIOBJ(symbols))

    //创建我们程序的工作目录
    local := os.get_env("LOCALAPPDATA", context.temp_allocator)
    if local == "" 
    {
        trace("app", "local path is not avaliable")
        return
    }

    logs = fmt.aprintf("%s\\ADBHelper\\Logs", local)
    images = fmt.aprintf("%s\\ADBHelper\\Image", local)
    videos = fmt.aprintf("%s\\ADBHelper\\Video", local)

    defer delete(taps.serial)
    defer delete(taps.state)
    defer delete(videos)
    defer delete(images)
    defer delete(logs)
    defer delete(log_path)
    defer delete(devices)
    defer delete(listing)

    adb_path = prepare_adb(local)
    defer delete(adb_path)
    trace("app", "ADB path: %s", adb_path)
    adb_available = adb_path != "" && os.is_file(adb_path)
    if !adb_available {
        show_error("未找到 ADB，请检查工具文件和目录权限")
    }
    if w.SetTimer(hwnd, 1, 100, nil) == 0 {
        show_error("无法启动设备检测，请重新启动程序")
    }

    if !updater.start_check(APP_VERSION, base_url) {
        trace("update", "Cannot start update check")
    }
    w.ShowWindow(hwnd, w.SW_SHOW)
    msg: w.MSG
    for w.GetMessageW(&msg, nil, 0, 0) > 0 {
        free_all(context.temp_allocator)
        // 让系统先处理 Tab 焦点切换等导航键。已经消费的消息不能再次 Dispatch。
        if msg.message == w.WM_LBUTTONDOWN {keyboard_focus = false}
        if msg.message == w.WM_KEYDOWN {keyboard_focus = true}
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
    if w.RegisterClassW(&class) == 0 do return nil
    // WS_CLIPCHILDREN 让父窗口绘制背景时避开子控件，减少重绘时的覆盖和闪烁。
    style: u32 = w.WS_CAPTION | w.WS_SYSMENU | w.WS_MINIMIZEBOX | w.WS_CLIPCHILDREN
    hwnd := w.CreateWindowExW(0, title, title, style,w.CW_USEDEFAULT, w.CW_USEDEFAULT, 500, 360, nil, nil, instance, nil)
    if hwnd == nil do return nil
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
    case w.WM_DRAWITEM:
        draw_button(cast(^Draw_Item)uintptr(lp))
        return 1
    case w.WM_SETCURSOR:
        child := w.HWND(wp)
        if child == update_download || child == update_close {
            w.SetCursor(w.LoadCursorW(nil, cstring16(w._IDC_HAND)))
            return 1
        }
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
        poll_update(hwnd)
        if !adb_available {return 0}
        poll_video()
        poll_taps()
        if choosing_apk do return 0
        // 100 ms 定时器负责收取后台结果。设备扫描的实际间隔由 poll_devices 控制，
        // 不能在这里同步等待 adb，否则拖动窗口、按停止按钮都会卡住。
        poll_capture()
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

    case updater.CLOSE_MESSAGE:
        if can_update() {
            w.PostMessageW(hwnd, w.WM_CLOSE, 0, 0)
        }
        return 0
    case w.WM_CLOSE:
        trace("app", "Closing")
        // 拦截默认的关窗行为。先禁止新操作并向线程发停止信号，保留定时器，
        // 直到最后一个线程退出、日志刷盘完成后再 DestroyWindow。
        closing = true
        if taps.command.worker != nil {sync.atomic_store(&taps.command.stop, true)}
        stop_video()
        w.EnableWindow(hwnd, false)
        if capture.worker != nil {sync.atomic_store(&capture.stop, true)}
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
    case update_download:
        if notification == 0 {download_update(hwnd)}
    case update_close:
        if notification == 0 {dismiss_update(hwnd)}
    case device_picker:
        if notification != w.CBN_SELCHANGE || task.kind != .Idle {return}
        reset_packages()
        selected = int(w.SendMessageW(device_picker, w.CB_GETCURSEL, 0, 0))
        
        if selected >= 0 do trace("ui", "Selected %s", devices[selected].serial)
        update_controls()

    case package_picker:
        if refreshing_list do return
        if notification == w.CBN_DROPDOWN do query_packages()
        if notification == w.CBN_CLOSEUP do cancel_package_query()

    case tap_box:
        if notification == 0 && taps.known {request_taps(true)}
    case retry_taps:
        show_status("正在重新查询触点设置…")
        request_taps(false)
    case video_button:
        if video.phase == .Recording {stop_video()} else {start_video()}

    case video_folder:
        if !show_folder(videos, "") {
            show_error("无法打开视频目录，请检查路径和权限")
        }

    case capture_button:
        if device_ready() && capture.worker == nil do take_screenshot()

    case image_folder:
        if !show_folder(images, "") do show_error("无法打开截图目录，请检查路径和权限")

    case folder_button:
        open_logs(hwnd)
    case browse:
        if task.kind == .Install {
            sync.atomic_store(&task.stop, true)
            show_status("正在取消，请在手机上确认安装结果")
        } else if task.kind == .Idle && device_ready() {
            choose_apk(hwnd)
        }
        update_controls()

    case record:
        if task.kind == .Record {
            sync.atomic_store(&task.stop, true)
            show_status("正在停止日志采集…")
            update_controls()
        } else if task.kind == .Idle && device_ready() {
            request_log()
        }
    }
}

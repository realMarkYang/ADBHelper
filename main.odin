package main

import w "core:sys/windows"
import "base:runtime"
import "core:os"
import "core:fmt"
import "core:sync"

wide :: proc(s: string) -> cstring16 {
    return w.utf8_to_wstring(s)
}

window_proc :: proc "system" (hwnd: w.HWND, msg: u32, wp: w.WPARAM, lp: w.LPARAM) -> w.LRESULT {
    context = runtime.default_context()
    switch msg {
    case w.WM_PAINT:
        paint: w.PAINTSTRUCT
        dc := w.BeginPaint(hwnd, &paint)
        paint_background(dc, &paint.rcPaint)
        w.EndPaint(hwnd, &paint)
        return 0
    case w.WM_PRINTCLIENT:
        area: w.RECT
        w.GetClientRect(hwnd, &area)
        paint_background(w.HDC(wp), &area)
        return 0
    case w.WM_CTLCOLORSTATIC:
        return label_colors(w.HDC(wp), w.HWND(uintptr(lp)))
    case w.WM_NOTIFY:
        header := cast(^w.NMHDR)uintptr(lp)
        if header != nil && header.hwndFrom == saved_link && !closing && !locked {
            // NMHDR.code 在 64 位 Windows 上仍是 32 位。
            if header.code == u32(w.NM_CLICK & 0xffffffff) || header.code == u32(w.NM_RETURN & 0xffffffff) {
                open_logs(hwnd)
                return 0
            }
        }
    case w.WM_TIMER:
        // 下拉列表展开时暂缓刷新，关闭时等待两个线程释放句柄。
        if locked {return 0}
        poll_packages()
        if closing {
            poll_task()
            poll_devices()
            if task.worker == nil && scan.worker == nil && packages.worker == nil {w.DestroyWindow(hwnd)}
        } else {
            if w.SendMessageW(combo, w.CB_GETDROPPEDSTATE, 0, 0) == 0 {poll_devices()}
            poll_task()
        }
        return 0
    case w.WM_DROPFILES:
        drop_apk(w.HDROP(wp))
        return 0
    case w.WM_COMMAND:
        if closing || locked || lp == 0 {return 0}
        source := w.HWND(uintptr(lp))
        if source == combo && wp >> 16 == w.CBN_SELCHANGE && task.worker == nil {
            reset_packages()
            selected = int(w.SendMessageW(combo, w.CB_GETCURSEL, 0, 0))
            if selected >= 0 {trace("ui", "Selected %s", devices[selected].serial)}
            update_controls()
        } else if source == package_input && wp >> 16 == w.CBN_DROPDOWN {
            query_packages()
        } else if source == folder_button {
            open_logs(hwnd)
        } else if source == browse && task.worker != nil && task.lookup == "" && task.file == nil {
            sync.atomic_store(&task.stop, true)
            set_text(status, "Cancelling... Check the phone for the final result.")
            update_controls()
        } else if source == record && task.file != nil {
            sync.atomic_store(&task.stop, true)
            set_text(status, "Stopping recording...")
            update_controls()
        } else if task.worker == nil && selected >= 0 && devices[selected].state == "device" {
            if source == browse {
                choose_apk(hwnd)
                update_controls()
            } else if source == record {
                request_log()
            }
        }
        return 0
    case w.WM_CLOSE:
        trace("app", "Closing")
        closing = true
        w.EnableWindow(hwnd, false)
        if packages.worker != nil {sync.atomic_store(&packages.stop, true)}
        if scan.worker != nil {sync.atomic_store(&scan.stop, true)}
        if task.worker != nil {sync.atomic_store(&task.stop, true)}
        if task.worker == nil && scan.worker == nil && packages.worker == nil {w.DestroyWindow(hwnd)}
        return 0
    case w.WM_DESTROY:
        w.PostQuitMessage(0)
        return 0
    }
    return w.DefWindowProcW(hwnd, msg, wp, lp)
}

main :: proc() {
    trace("app", "Starting, embedded ADB=%t", embed_adb)
    defer trace("app", "Exited")
    w.SetProcessDPIAware()
    controls := w.INITCOMMONCONTROLSEX{size_of(w.INITCOMMONCONTROLSEX), w.ICC_STANDARD_CLASSES | w.ICC_LINK_CLASS}
    w.InitCommonControlsEx(&controls)
    instance := w.HINSTANCE(w.GetModuleHandleW(nil))
    title := wide("Android Test Tool")
    class := w.WNDCLASSW {
        hInstance = instance, lpfnWndProc = window_proc, lpszClassName = title,
        hCursor = w.LoadCursorW(nil, cstring16(w._IDC_ARROW)),
    }
    if w.RegisterClassW(&class) == 0 {return}
    style: u32 = w.WS_CAPTION | w.WS_SYSMENU | w.WS_MINIMIZEBOX | w.WS_CLIPCHILDREN
    hwnd := w.CreateWindowExW(0, title, title, style,
        w.CW_USEDEFAULT, w.CW_USEDEFAULT, 500, 360, nil, nil, instance, nil)
    if hwnd == nil {return}
    create_controls(hwnd, style)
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
        set_text(status, "Check the tool files and folder permissions, then restart.")
    } else if w.SetTimer(hwnd, 1, 100, nil) == 0 {
        set_text(status, "Could not start device checks. Restart the tool.")
    }
    w.ShowWindow(hwnd, w.SW_SHOW)
    msg: w.MSG
    for w.GetMessageW(&msg, nil, 0, 0) > 0 {
        free_all(context.temp_allocator)
        if w.IsDialogMessageW(hwnd, &msg) {continue}
        w.TranslateMessage(&msg)
        w.DispatchMessageW(&msg)
    }
}

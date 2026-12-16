package main

import w "core:sys/windows"
import "core:fmt"
import "core:strings"
import "core:thread"
import "core:sync"
import "core:time"

Device :: struct {
    serial, model, state: string,
}

devices: [dynamic]Device
listing: string
selected := -1
scan, task: Command
scan_time: time.Tick
locked, closing, disconnected: bool
combo, connection, status, browse, record: w.HWND

set_text :: proc(control: w.HWND, label: string) {
    // 进度文字每秒重复刷新，控制台只保留操作和结果。
    when ODIN_DEBUG {
        if control == status && !strings.has_prefix(label, "Recording   ") &&
           !strings.has_prefix(label, "Sending or installing APK   ") {
            trace("ui", "%s", label)
        }
    }
    if control == status && saved_link != nil {
        w.ShowWindow(saved_link, w.SW_HIDE)
        w.ShowWindow(status, w.SW_SHOWNA)
    }
    w.SetWindowTextW(control, wide(label))
}

update_controls :: proc() {
    busy := task.worker != nil
    ready := selected >= 0 && devices[selected].state == "device"
    if connected != ready {
        connected = ready
        x: i32 = 54 if ready else 36
        w.MoveWindow(connection, px(x), px(74), px(484-x), px(24), true)
        area := w.RECT{px(35), px(74), px(54), px(98)}
        w.InvalidateRect(w.GetParent(connection), &area, false)
    }
    w.EnableWindow(combo, w.BOOL(!busy && !locked))
    w.EnableWindow(package_input, w.BOOL(ready && !busy && !locked))
    can_cancel := busy && task.lookup == "" && task.file == nil && !sync.atomic_load(&task.stop)
    w.EnableWindow(browse, w.BOOL(!locked && (ready && !busy || can_cancel)))
    can_stop := busy && task.file != nil && !sync.atomic_load(&task.stop)
    w.EnableWindow(record, w.BOOL(!locked && (ready && !busy || can_stop)))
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

refresh_devices :: proc(output: string, ok: bool) {
    if ok && output == listing && listing != "" && (selected >= 0 || len(devices) == 0) {return}
    old := ""
    if selected >= 0 {old = devices[selected].serial}
    // Device 的字段引用 listing，旧缓冲必须保留到序列号匹配结束。
    if ok {trace("scan", "%s", strings.trim_space(output))}
    previous := listing
    defer delete(previous)
    listing = strings.clone(output)
    clear(&devices)
    selected = -1
    w.SendMessageW(combo, w.CB_RESETCONTENT, 0, 0)
    available, first := 0, -1
    header := false
    for line in strings.split_lines(listing, context.temp_allocator) {
        if strings.has_prefix(line, "List of devices attached") {
            header = true
            continue
        }
        if !header {continue}
        fields := strings.fields(line, context.temp_allocator)
        if len(fields) < 2 || fields[0] == "*" {continue}
        d := Device{fields[0], "", fields[1]}
        for field in fields[2:] {
            if strings.has_prefix(field, "model:") {d.model = field[6:]}
        }
        if d.model == "" {d.model = "Android"}
        if d.serial == old {selected = len(devices)}
        if d.state == "device" {
            if first < 0 {first = len(devices)}
            available += 1
        }
        label := fmt.tprintf("%s  (%s)", d.model, d.serial)
        w.SendMessageW(combo, w.CB_ADDSTRING, 0, w.LPARAM(uintptr(rawptr(wide(label)))))
        append(&devices, d)
    }
    if task.worker == nil {
        if available == 1 || selected < 0 || devices[selected].state != "device" && first >= 0 {selected = first}
        if selected < 0 && len(devices) > 0 {selected = 0}
    } else if selected < 0 || devices[selected].state != "device" {
        // 任务绑定原设备，断线时不能切换到另一部手机。
        trace("scan", "Disconnected: %s", old)
        disconnected = true
        sync.atomic_store(&task.stop, true)
    }
    if selected < 0 || devices[selected].serial != old || devices[selected].state != "device" {
        reset_packages()
    }
    w.SendMessageW(combo, w.CB_SETCURSEL, w.WPARAM(selected), 0)
    update_controls()
    if !ok || !header {set_text(connection, "Device check failed. Check the tools and reconnect.")}
}

poll_devices :: proc() {
    if scan.worker != nil {
        if !thread.is_done(scan.worker) {
            if time.tick_since(scan_time) > 12*time.Second && !sync.atomic_load(&scan.stop) {
                trace("scan", "Timeout after 12s")
                sync.atomic_store(&scan.stop, true)
            }
            return
        }
        thread.join(scan.worker)
        thread.destroy(scan.worker)
        ok := scan.success && !scan.overflow
        if closing {scan = {}; return}
        if ok {
            refresh_devices(string(scan.output[:scan.count]), true)
        } else if task.worker == nil {
            refresh_devices("", false)
        } else {
            update_controls()
        }
        scan = {}
    }
    if !closing && (scan_time == {} || time.tick_since(scan_time) >= 2*time.Second) {
        scan_time = time.tick_now()
        start(&scan, adb_path, "devices", "-l")
    }
}

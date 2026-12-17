package main

import w "core:sys/windows"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"

Device :: struct {
    serial, 
    model,
    state: string,
}

devices: [dynamic]Device
listing: string
selected := -1
scan: Command
scan_time: time.Tick

device_ready :: proc() -> bool {
    return selected >= 0 && devices[selected].state == "device"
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
    w.SendMessageW(device_picker, w.CB_RESETCONTENT, 0, 0)
    first := -1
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
        if d.model == "" do d.model = "Android"
        if d.serial == old do selected = len(devices)

        if first < 0 && d.state == "device" {first = len(devices)}
        label := fmt.tprintf("%s  (%s)", d.model, d.serial)
        w.SendMessageW(device_picker, w.CB_ADDSTRING, 0, w.LPARAM(uintptr(rawptr(wide(label)))))
        append(&devices, d)
    }
    if task.kind == .Idle {
        // 保留原设备，只有它不可用时才选第一台在线设备。
        if !device_ready() && first >= 0 {selected = first}
        if selected < 0 && len(devices) > 0 {selected = 0}
    } else if !device_ready() {
        // 任务绑定原设备，断线时不能切换到另一部手机。
        trace("scan", "Disconnected: %s", old)
        task.disconnected = true
        sync.atomic_store(&task.stop, true)
    }
    if !device_ready() || devices[selected].serial != old {
        reset_packages()
    }
    w.SendMessageW(device_picker, w.CB_SETCURSEL, w.WPARAM(selected), 0)
    update_controls()
    
    if !ok || !header do show_error("设备检测失败，请检查 ADB 和 USB 连接")
}

poll_devices :: proc() {
    if scan.worker != nil {
        if !join_if_done(&scan) {
            if time.tick_since(scan_time) > 12*time.Second && !sync.atomic_load(&scan.stop) {
                trace("scan", "Timeout after 12s")
                sync.atomic_store(&scan.stop, true)
            }
            return
        }
        ok := scan.success && !scan.overflow
        if closing {
            scan = {}; 
            return
        }
        if ok {
            refresh_devices(string(scan.output[:scan.count]), true)
        } else if task.kind == .Idle {
            refresh_devices("", false)
        } else {
            update_controls()
        }
        scan = {}
    }
    if !closing && (scan_time == {} || time.tick_since(scan_time) >= 2*time.Second) {
        scan_time = time.tick_now()
        start(&scan, "scan", adb_path, "devices", "-l")
    }
}

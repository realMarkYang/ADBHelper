package main

import w "core:sys/windows"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"

// 连接、重连、切换设备只读设置。只有用户点击复选框才会写入。
// 写入后再次读取，防止厂商系统拒绝修改却返回成功退出码。
taps: struct {
    command: Command,
    serial, state: string,
    started: time.Tick,
    known, enabled, writing, wanted, stale: bool,
}

sync_device :: proc() {
    serial, state := "", ""
    if selected >= 0 {serial, state = devices[selected].serial, devices[selected].state}
    if serial == taps.serial && state == taps.state {return}
    delete(taps.serial)
    delete(taps.state)
    taps.serial, taps.state = strings.clone(serial), strings.clone(state)
    taps.known, taps.enabled = false, false
    w.ShowWindow(retry_taps, w.SW_HIDE)
    w.ShowWindow(tap_box, w.SW_SHOWNA)
    w.SendMessageW(tap_box, w.BM_SETCHECK, 0, 0)
    set_text(tap_box, "显示触点")
    if taps.command.worker != nil {
        taps.stale = true
        sync.atomic_store(&taps.command.stop, true)
    }
    switch state {
    case "device":
        show_status("设备已连接，正在读取触点设置…")
        if !taps.stale {request_taps(false)}
    case "unauthorized": show_error("设备未授权，请解锁手机并允许 USB 调试")
    case "offline": show_status("设备已离线，请重新连接 USB")
    case "": show_status("未连接设备，请连接手机并开启 USB 调试")
    case: show_error("设备不可用，请重新连接")
    }
}

request_taps :: proc(write: bool) {
    if !device_ready() || taps.command.worker != nil || closing {return}
    taps.writing = write
    taps.wanted = !taps.enabled
    taps.started = time.tick_now()
    read :: "settings --user current get system show_touches"
    line := string(read)
    if write {
        line = fmt.tprintf("settings --user current put system show_touches %d && " + read, int(taps.wanted))
    }
    w.ShowWindow(retry_taps, w.SW_HIDE)
    w.ShowWindow(tap_box, w.SW_SHOWNA)
    w.EnableWindow(tap_box, false)
    set_text(tap_box, "设置中…" if write else "读取中…")
    if !start(&taps.command, "taps", adb_path, "-s", taps.serial, "shell", line) {
        taps_failed("无法启动 ADB")
    }
}

taps_failed :: proc(reason: string) {
    taps.known = false
    w.SendMessageW(tap_box, w.BM_SETCHECK, 0, 0)
    w.ShowWindow(tap_box, w.SW_HIDE)
    w.ShowWindow(retry_taps, w.SW_SHOWNA)
    action := "设置触点失败" if taps.writing else "查询触点失败"
    show_error(fmt.tprintf("%s，%s", action, reason))
    update_controls()
}

poll_taps :: proc() {
    c := &taps.command
    if c.worker == nil {return}
    if !join_if_done(c) {
        if time.tick_since(taps.started) > 8*time.Second {sync.atomic_store(&c.stop, true)}
        return
    }
    result := strings.clone(strings.trim_space(string(c.output[:c.count])), context.temp_allocator)
    ok, timeout := c.success, c.stop
    taps.command = {}
    if closing {return}
    if taps.stale {
        taps.stale = false
        if device_ready() {request_taps(false)}
        return
    }
    if timeout {taps_failed("设备响应超时"); return}
    if !ok || (result != "1" && result != "0" && result != "null") {
        trace("taps", "%s", result)
        reason := "ADB 未返回设置值"
        if strings.contains(result, "SecurityException") || strings.contains(result, "denied") || strings.contains(result, "Permission") {
            reason = "系统拒绝访问，请检查 USB 调试权限"
        } else if strings.contains(result, "offline") || strings.contains(result, "device '") {
            reason = "设备已离线或连接中断"
        } else if strings.contains(result, "not found") || strings.contains(result, "Unknown") {
            reason = "设备不支持此设置命令"
        } else if strings.contains(result, "unauthorized") {
            reason = "设备尚未授权 USB 调试"
        } else if strings.contains(result, "Exception") {
            reason = "安卓设置服务异常，请稍后重试"
        } else if result != "" {
            reason = "系统返回了无法识别的设置值，请重新查询"
        }
        taps_failed(reason)
        return
    }
    // 未显式设置时 Android 返回 null，默认不显示触点。
    taps.enabled, taps.known = result == "1", true
    w.SendMessageW(tap_box, w.BM_SETCHECK, w.WPARAM(taps.enabled), 0)
    set_text(tap_box, "显示触点")
    if taps.writing {
        if taps.enabled != taps.wanted {show_error("触点设置未生效，已恢复为手机当前状态")}
        else {show_status("已开启触点显示" if taps.enabled else "已关闭触点显示")}
    } else if !warning {
        show_status("设备已连接，触点显示已开启" if taps.enabled else "设备已连接，触点显示已关闭")
    }
    update_controls()
}

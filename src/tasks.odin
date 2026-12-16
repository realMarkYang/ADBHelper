package main

import "core:sync"

// 安装和录制共用一个任务槽。设备扫描和前台包查询各有独立的 Command。
Task_Kind :: enum { Idle, Install, Lookup, Record }
Task :: struct {
    using command: Command,
    kind: Task_Kind,
    lookup: string,
    disconnected: bool,
}

task: Task

start_task :: proc(kind: Task_Kind, args: ..string) -> bool {
    assert(task.kind == .Idle && device_ready())
    command := make([dynamic]string, context.temp_allocator)
    append(&command, adb_path, "-s", devices[selected].serial)
    append(&command, ..args)
    if !start(&task.command, "task", ..command[:]) {return false}
    task.kind = kind
    return true
}

poll_task :: proc() {
    if task.kind == .Idle {return}
    if !join_if_done(&task.command) {
        if sync.atomic_load(&task.stop) {return}
        if task.kind == .Install {show_install_progress()}
        if task.kind == .Record  {show_recording_progress()}
        return
    }

    // 必须先读完输出再清空任务。只有 UID 查询成功才会接着启动录制。
    result := string(task.output[:task.count])
    uid := ""
    switch task.kind {
    case .Idle:    unreachable()
    case .Install: finish_install(result)
    case .Record:  finish_log()
    case .Lookup:  uid = finish_lookup(result)
    }

    if task.disconnected && scan.worker == nil {scan_time = {}}
    task = {}
    if uid != "" {start_log(uid)}
    update_controls()
}

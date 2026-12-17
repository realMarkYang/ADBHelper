package main

import w "core:sys/windows"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "core:sync"

logs, log_path: string
record_time: time.Tick

open_logs :: proc(hwnd: w.HWND) {
    if !show_folder(logs, log_path) {
        show_error("无法打开日志目录，请检查路径和权限")
    }
}

show_folder :: proc(folder, file: string) -> bool {
    if folder == "" || os.make_directory_all(folder) != nil do return false

    root := os.get_env("SystemRoot", context.temp_allocator)
    if root == "" {return false}
    explorer := fmt.tprintf("%s\\explorer.exe", root)
    target := fmt.tprintf("\"%s\"", folder)
    if file != "" && os.is_file(file) {
        // Explorer 用 /select, 让窗口打开目录并选中文件。文件已移动时退回打开目录。
        target = fmt.tprintf("/select,\"%s\"", file)
    }
    line := fmt.tprintf("\"%s\" %s", explorer, target)
    si := w.STARTUPINFOW{cb = size_of(w.STARTUPINFOW)}
    info: w.PROCESS_INFORMATION
    trace("ui", "%s", line)
    if !w.CreateProcessW(wide(explorer), wide(line), nil, nil, false, 0, nil, nil, &si, &info) {
        return false
    }
    // 这里不等待资源管理器退出。关闭句柄只释放本程序的引用，不会结束它的进程。
    w.CloseHandle(info.hThread)
    w.CloseHandle(info.hProcess)
    return true
}

request_log :: proc() {
    name := selected_package()
    if name == "" {
        start_log("")
        return
    }
    for r in name {
        if !('a' <= r && r <= 'z' || 'A' <= r && r <= 'Z' || '0' <= r && r <= '9' || r == '_' || r == '.') {
            show_error("应用包名无效，请刷新列表")
            return
        }
    }
    // 先查当前用户的 UID，成功后再建文件，避免包名错误留下空文件。
    task.lookup = strings.clone(name)
    if !start_task(.Lookup, "shell", "cmd", "package","list", "packages", "-U", "--user", "current", name) {
        delete(task.lookup)
        task = {}
        show_error("无法查询应用，请检查设备连接")
        return
    }
    show_status("正在检查所选应用…")
    update_controls()
}

finish_lookup :: proc(result: string) -> string {
    defer delete(task.lookup)
    if closing {return ""}
    if task.stop || task.disconnected {
        show_error("应用查询中断，请检查设备连接")
        return ""
    }

    // Android 按子串查询包名。只接受完全匹配的条目，避免录到另一个应用。
    if task.success && !task.overflow {
        expected := fmt.tprintf("package:%s", task.lookup)
        for line in strings.split_lines(result, context.temp_allocator) {
            fields := strings.fields(line, context.temp_allocator)
            if len(fields) != 2 || fields[0] != expected {continue}
            if !strings.has_prefix(fields[1], "uid:") || len(fields[1]) <= 4 {continue}
            // result 引用 task.output，下一步重置 task 时会被覆盖。
            return strings.clone(fields[1][4:], context.temp_allocator)
        }
    }
    show_error("未找到应用，请检查包名和所选设备")
    return ""
}

// threadtime,uid 的前三列依次是日期、时间和 UID。末尾半行留给下一次读取。
filter_log :: proc(data: []byte, uid: string) -> (matched, consumed: int) {
    for consumed < len(data) {
        end := strings.index_byte(string(data[consumed:]), '\n')
        if end < 0 {break}
        line := data[consumed:consumed+end+1]
        fields := string(line)
        _, _ = strings.fields_iterator(&fields)
        _, _ = strings.fields_iterator(&fields)
        owner, _ := strings.fields_iterator(&fields)
        // 原地压紧命中行。consumed 包括跳过的行，matched 只计待写字节。
        if owner == uid {matched += copy(data[matched:], line)}
        consumed += len(line)
    }
    return
}

log_prefix :: proc(folder: string) -> string {
    now := time.now()
    year, month, day := time.date(now)
    hour, minute, second := time.clock(now)
    return fmt.tprintf("%s\\%s_%04d%02d%02d_%02d%02d%02dZ", folder, device_filename(),
                          year, int(month), day, hour, minute, second)
}

start_log :: proc(uid: string) {
    if logs == "" || os.make_directory_all(logs) != nil {
        show_error("无法创建日志目录，请检查写入权限")
        return
    }
    prefix := log_prefix(logs)
    for i in 0..<100 {
        path := fmt.tprintf("%s_%02d.txt", prefix, i)
        // CREATE_NEW 保证同名文件不会被覆盖，遇到重名就尝试下一个序号。
        // FILE_SHARE_READ 允许测试人员在录制期间打开日志查看。
        file := w.CreateFileW(wide(path), w.GENERIC_WRITE, w.FILE_SHARE_READ, nil, w.CREATE_NEW, w.FILE_ATTRIBUTE_NORMAL, nil)
        if file == w.INVALID_HANDLE_VALUE {
            if w.GetLastError() == w.ERROR_FILE_EXISTS {continue}
            break
        }
        // start 成功后由工作线程负责刷盘和关闭。启动失败时仍由这里关闭句柄并删除空文件。
        task.file = file
        task.uid = strings.clone(uid)
        format := "threadtime,uid" if uid != "" else "threadtime"
        buffers := "main,system,crash" if uid != "" else "all"
        // 在手机上取时间，避免电脑时钟偏差。-T 从此刻跟踪，不清空缓冲。
        // shell 表达式只使用上面的固定选项，不拼入用户输入的包名。
        command := fmt.tprintf("exec logcat -b %s -v %s -T $(date +%%s.%%N)", buffers, format)
        trace("log", "File=%s UID=%s", path, uid)
        if !start_task(.Record, "shell", command) {
            w.CloseHandle(file)
            os.remove(path)
            delete(task.uid)
            task = {}
            break
        }
        delete(log_path)
        log_path = strings.clone(path)
        w.ShowWindow(saved_link, w.SW_HIDE)
        w.ShowWindow(log_info, w.SW_SHOWNA)
        set_text(log_info, "正在准备日志文件…")
        set_text(record, "停止采集")
        show_status("正在启动日志采集…")
        update_controls()
        return
    }
    show_error("无法创建日志文件，请检查空间和权限")
}

show_recording_progress :: proc() {
    if !sync.atomic_load(&task.started) || sync.atomic_load(&task.stop) {return}
    if record_time == {} {record_time = time.tick_now()}
    seconds := int(time.tick_since(record_time)/time.Second)
    size := sync.atomic_load(&task.bytes_written)
    file := log_path[strings.last_index(log_path, "\\")+1:]
    set_text(log_info, fmt.tprintf("采集中   %02d:%02d:%02d     %.1f KB\n%s",
        seconds/3600, seconds/60%60, seconds%60, f64(size)/1024, file))
}

finish_log :: proc() {
    filtered := task.uid != ""
    delete(task.uid)
    record_time = {}
    set_text(record, "开始采集")
    message := "日志已保存"
    if !task.started {
        message = "日志采集启动失败，请检查 ADB"
    } else if task.write_error {
        message = "日志写入失败，请检查磁盘空间"
    } else if task.disconnected || !task.stopped {
        message = "连接或采集中断，已保留部分日志"
    } else if filtered && !task.has_logs {
        message = "没有匹配的日志，请运行所选应用后重试"
    } else if saved_link != nil {
        trace("ui", "Log saved: %s", log_path)
        // 日志区只容纳两行，长路径优先显示文件名。定位始终使用完整的 log_path。
        label := log_path
        if len(label) > 80 {label = log_path[strings.last_index(log_path, "\\")+1:]}
        path, _ := strings.replace_all(label, "&", "&amp;", context.temp_allocator)
        set_text(saved_link, fmt.tprintf("<a>%s</a>", path))
        show_status(message)
        w.ShowWindow(log_info, w.SW_HIDE)
        w.ShowWindow(saved_link, w.SW_SHOWNA)
        return
    }
    set_text(log_info, message)
    show_error(message)
}

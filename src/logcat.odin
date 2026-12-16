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
    if !show_log() {
        w.MessageBoxW(hwnd, wide("Cannot open the logs folder."), wide(APP_NAME), w.MB_ICONERROR)
    }
}

show_log :: proc() -> bool {
    if logs == "" || os.make_directory_all(logs) != nil {return false}
    root := os.get_env("SystemRoot", context.temp_allocator)
    if root == "" {return false}
    explorer := fmt.tprintf("%s\\explorer.exe", root)
    target := fmt.tprintf("\"%s\"", logs)
    if log_path != "" && os.is_file(log_path) {
        // Explorer 的 /select, 参数让窗口打开父目录并选中该文件。文件已移走时沿用目录路径。
        target = fmt.tprintf("/select,\"%s\"", log_path)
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
            show_status("Invalid package. Refresh the list.")
            return
        }
    }
    // 先查当前用户的 UID，成功后再建文件，避免包名错误留下空文件。
    task.lookup = strings.clone(name)
    if !start_task(.Lookup, "shell", "cmd", "package","list", "packages", "-U", "--user", "current", name) {
        delete(task.lookup)
        task = {}
        show_status("Cannot check this package.")
        return
    }
    show_status("Checking package on device...")
    update_controls()
}

finish_lookup :: proc(result: string) -> string {
    defer delete(task.lookup)
    if closing {return ""}
    if task.stop || task.disconnected {
        show_status("Package check stopped. Check the connection.")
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
    show_status("Package not found. Check the name and selected device.")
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

start_log :: proc(uid: string) {
    if logs == "" || os.make_directory_all(logs) != nil {
        show_status("Cannot create the logs folder. Check folder permissions.")
        return
    }
    device := devices[selected]
    model := strings.builder_make(context.temp_allocator)
    for r, i in device.model {
        if i >= 64 {break}
        if r < 32 || strings.contains_rune("<>:\"/\\|?*", r) {
            strings.write_byte(&model, '_')
        } else {
            strings.write_rune(&model, r)
        }
    }
    now := time.now()
    year, month, day := time.date(now)
    hour, minute, second := time.clock(now)
    prefix := fmt.tprintf("%s\\%s_%04d%02d%02d_%02d%02d%02dZ", logs, strings.to_string(model),
                          year, int(month), day, hour, minute, second)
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
        set_text(folder_button, "Show in Explorer")
        set_text(record, "Stop Recording")
        show_status("Starting recording...")
        update_controls()
        return
    }
    show_status("Cannot create the log file. Check free space and permissions.")
}

show_recording_progress :: proc() {
    if !sync.atomic_load(&task.started) || sync.atomic_load(&task.stop) {return}
    if record_time == {} {record_time = time.tick_now()}
    seconds := int(time.tick_since(record_time)/time.Second)
    size := sync.atomic_load(&task.bytes_written)
    file := log_path[strings.last_index(log_path, "\\")+1:]
    set_text(status, fmt.tprintf("Recording   %02d:%02d:%02d     %.1f KB\n%s",
        seconds/3600, seconds/60%60, seconds%60, f64(size)/1024, file))
}

finish_log :: proc() {
    filtered := task.uid != ""
    delete(task.uid)
    record_time = {}
    set_text(record, "Start Recording")
    message := "Log saved"
    if !task.started {
        message = "Could not start logging. Check the tools. Empty file"
    } else if task.write_error {
        message = "Write failed. Check free space. Partial log"
    } else if task.disconnected || !task.stopped {
        message = "Connection lost or recording interrupted. Partial log"
    } else if filtered && !task.has_logs {
        message = "No matching logs. Run the app and try again. Empty file"
    } else if saved_link != nil {
        trace("ui", "Log saved: %s", log_path)
        // 底部只容纳三行，长路径优先显示文件名。定位始终使用完整的 log_path。
        label := log_path
        if len(label) > 96 {label = log_path[strings.last_index(log_path, "\\")+1:]}
        path, _ := strings.replace_all(label, "&", "&amp;", context.temp_allocator)
        set_text(saved_link, fmt.tprintf("<a>Log saved\n%s</a>", path))
        w.ShowWindow(status, w.SW_HIDE)
        w.ShowWindow(saved_link, w.SW_SHOWNA)
        return
    }
    show_status(fmt.tprintf("%s\n%s", message, log_path))
}

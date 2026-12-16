package main

import w "core:sys/windows"
import "core:strings"
import "core:fmt"
import "core:sync"
import "core:thread"
import "core:time"

// 多个工作线程可能同时输出，整条消息共用一把锁。Release 编译掉日志。
when ODIN_DEBUG {
    trace_lock: sync.Mutex
    foreign import kernel32 "system:kernel32.lib"
    @(default_calling_convention="system")
    foreign kernel32 {
        GetLocalTime :: proc(now: ^w.SYSTEMTIME) ---
    }
}

trace :: #force_inline proc(tag, format: string, args: ..any) {
    when ODIN_DEBUG {
        sync.mutex_lock(&trace_lock)
        defer sync.mutex_unlock(&trace_lock)
        now: w.SYSTEMTIME
        GetLocalTime(&now)
        fmt.printf("[%02d:%02d:%02d.%03d] [%s] ", now.hour, now.minute, now.second, now.milliseconds, tag)
        fmt.printfln(format, ..args)
    }
}

PIPE_SIZE :: 65536
adb_path: string
launch_lock: sync.Mutex

// 窗口线程持有 Command，工作线程结束前不能重置它。stop、started 和 bytes_written
// 通过原子操作交换，输出缓冲、退出状态等结果等 join 后再由窗口读取。
Command :: struct {
    worker: ^thread.Thread,
    tag, line: string,
    file: w.HANDLE,
    uid: string,
    stop, started: bool,
    success, stopped, write_error, overflow, has_logs: bool,
    output: [PIPE_SIZE]byte,
    count: int,
    bytes_written: u64,
}

start :: proc(c: ^Command, tag: string, args: ..string) -> bool {
    assert(c.worker == nil)
    b := strings.builder_make(context.temp_allocator)
    // 逐个参数添加双引号，拒绝内嵌引号和末尾反斜杠，避免破坏 Windows 参数边界。
    for arg in args {
        if arg == "" || strings.contains(arg, "\"") || strings.has_suffix(arg, "\\") {return false}
        if len(strings.to_string(b)) > 0 {strings.write_byte(&b, ' ')}
        strings.write_byte(&b, '"')
        strings.write_string(&b, arg)
        strings.write_byte(&b, '"')
    }
    command := strings.to_string(b)
    if len(command) >= 32767 {return false}
    // 消息循环会清空临时分配器，工作线程需要独立持有命令行。
    c.tag = tag
    c.line = strings.clone(command)
    c.worker = thread.create_and_start_with_poly_data(c, run)
    return true
}

// 只在工作线程已结束时回收它，窗口线程从不等待运行中的 ADB。
join_if_done :: proc(c: ^Command) -> bool {
    if c.worker == nil || !thread.is_done(c.worker) {return false}
    thread.join(c.worker)
    thread.destroy(c.worker)
    c.worker = nil
    return true
}

run :: proc(c: ^Command) {
    defer delete(c.line)
    defer free_all(context.temp_allocator)
    began: time.Tick
    code: u32
    have_code := false
    when ODIN_DEBUG {began = time.tick_now()}
    defer {
        when ODIN_DEBUG {
            if c.count > 0 && (c.tag == "task" || !c.success || c.overflow) {
                trace(c.tag, "%s", strings.trim_space(string(c.output[:c.count])))
            }
            elapsed := int(time.tick_since(began)/time.Millisecond)
            if have_code {
                trace(c.tag, "exit=%d elapsed=%dms", code, elapsed)
            } else {
                trace(c.tag, "No exit code (started=%t, stop requested=%t)", c.started, sync.atomic_load(&c.stop))
            }
            if c.stopped {trace(c.tag, "ADB client terminated")}
            if c.write_error {trace(c.tag, "Log write failed")}
            if c.overflow {trace(c.tag, "Output truncated at %d bytes", c.count)}
        }
    }
    defer {
        if c.file != nil {
            if !w.FlushFileBuffers(c.file) {c.write_error = true}
            w.CloseHandle(c.file)
        }
    }
    // 录制线程独占文件，停止时排空管道，再刷盘并关闭文件。
    process, reader := launch_adb(c)
    if process == nil {return}
    defer w.CloseHandle(process)
    defer w.CloseHandle(reader)
    sync.atomic_store(&c.started, true)

    if !drain_output(c, process, reader) {return}
    have_code = bool(w.GetExitCodeProcess(process, &code))
    c.success = have_code && code == 0
}

// 成功时只将进程句柄和管道读端交给调用者，其余句柄都在这里释放。
launch_adb :: proc(c: ^Command) -> (process, reader: w.HANDLE) {
    info: w.PROCESS_INFORMATION
    // CreateProcessW 的继承开关会影响所有可继承句柄。加锁范围从创建管道到关闭父进程的写端，
    // 防止并发启动的另一个 adb 也拿到写端。启动完成就解锁，命令本身仍可并行运行。
    sync.mutex_lock(&launch_lock)
    defer sync.mutex_unlock(&launch_lock)
    sa := w.SECURITY_ATTRIBUTES{nLength = size_of(w.SECURITY_ATTRIBUTES), bInheritHandle = true}
    // 用 NUL 作为子进程的标准输入，避免它从 Debug 控制台读取键盘输入。
    input := w.CreateFileW(wide("NUL"), w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, &sa, w.OPEN_EXISTING, 0, nil)
    if input == w.INVALID_HANDLE_VALUE {return}
    defer w.CloseHandle(input)
    writer: w.HANDLE
    if !w.CreatePipe(&reader, &writer, &sa, PIPE_SIZE) {return}
    defer w.CloseHandle(writer)
    // 启动失败由这个作用域关闭读端。启动成功则保留读端给下方循环，写端只留给子进程。
    defer if info.hProcess == nil {w.CloseHandle(reader)}
    // CreatePipe 的两个端点都继承了 sa 的属性。清除读端继承位，只让 adb 向管道写入。
    if !w.SetHandleInformation(reader, w.HANDLE_FLAG_INHERIT, 0) {return}
    // STARTF_USESTDHANDLES 要求显式提供三个标准句柄。普通命令合并 stdout 和 stderr，
    // 录制时只把 stdout 写入日志文件，stderr 另行处理。
    si := w.STARTUPINFOW{cb = size_of(w.STARTUPINFOW), dwFlags = w.STARTF_USESTDHANDLES,
                         hStdInput = input, hStdOutput = writer, hStdError = writer}
    if c.file != nil {
        si.hStdError = w.CreateFileW(wide("NUL"), w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, &sa, w.OPEN_EXISTING, 0, nil)
        if si.hStdError == w.INVALID_HANDLE_VALUE {return}
        // 独立转发错误，防止诊断文本混入手机日志。
        when ODIN_DEBUG {
            self := w.GetCurrentProcess()
            err: w.HANDLE
            if w.DuplicateHandle(self, w.GetStdHandle(w.STD_ERROR_HANDLE), self, &err, 0, true, w.DUPLICATE_SAME_ACCESS) {
                w.CloseHandle(si.hStdError)
                si.hStdError = err
            }
        }
    }
    defer if c.file != nil {w.CloseHandle(si.hStdError)}
    if sync.atomic_load(&c.stop) {return}
    trace(c.tag, "%s", c.line)
    // 第一个参数指定实际运行的磁盘文件。第二个参数包含 argv[0] 和参数，Windows 可能修改
    // 这段 UTF-16 缓冲，所以传入独立转换结果。CREATE_NO_WINDOW 避免每次轮询弹出控制台。
    if !w.CreateProcessW(wide(adb_path), wide(c.line), nil, nil, true,
                         w.CREATE_NO_WINDOW, nil, nil, &si, &info) {
        when ODIN_DEBUG {trace(c.tag, "CreateProcessW failed: %v", w.GetLastError())}
        return
    }
    // 创建成功后返回主线程和进程两个句柄。只需等待进程，因此立即释放主线程句柄。
    w.CloseHandle(info.hThread)
    return info.hProcess, reader
}

drain_output :: proc(c: ^Command, process, reader: w.HANDLE) -> bool {
    buf: [PIPE_SIZE]byte
    pending := 0
    wait_ms: u32 = 1
    last_flush := time.tick_now()
    total, flushed: u64
    for {
        if c.file != nil && total != flushed && time.tick_since(last_flush) >= time.Second {
            if !w.FlushFileBuffers(c.file) {
                c.write_error = true
                sync.atomic_store(&c.stop, true)
            }
            flushed = total
            last_flush = time.tick_now()
        }
        // 超时为 0 只检查退出状态。先阻塞等待退出可能死锁，因为管道写满后 adb 会等待父进程读取。
        exited := w.WaitForSingleObject(process, 0) == w.WAIT_OBJECT_0
        if !exited && !c.stopped && sync.atomic_load(&c.stop) {
            // 仅结束本次 adb 客户端，不能据此断言手机上的安装已撤销。终止请求后还要继续读取管道。
            c.stopped = bool(w.TerminateProcess(process, 1))
        }
        available, n: u32
        // 先查看可读字节数，避免 ReadFile 在没有新日志时阻塞，导致停止信号和定期刷盘得不到处理。
        // 即使子进程已经退出，仍需读完管道中的剩余数据。
        w.PeekNamedPipe(reader, nil, 0, nil, &available, nil)
        if available == 0 {
            if exited {break}
            // 空闲时降低轮询频率，有数据后立即恢复。
            w.WaitForSingleObject(process, wait_ms)
            wait_ms = min(wait_ms*2, 25)
            continue
        }
        wait_ms = 1
        if !w.ReadFile(reader, &buf[pending], min(available, u32(len(buf)-pending)), &n, nil) {
            when ODIN_DEBUG {trace(c.tag, "ReadFile failed: %v", w.GetLastError())}
            w.TerminateProcess(process, 1)
            w.WaitForSingleObject(process, w.INFINITE)
            return false
        }
        if c.file == nil {
            copied := copy(c.output[c.count:], buf[:n])
            c.count += copied
            if copied < int(n) {c.overflow = true}
            // 即使缓冲已满也要继续排空管道，否则子进程可能卡在写入。
            continue
        }

        pending = write_log_chunk(c, buf[:pending+int(n)], &total)
        if c.write_error {sync.atomic_store(&c.stop, true)}
    }
    return true
}

// data 包含上次留下的半行。返回需要保留到下一次读取的字节数。
write_log_chunk :: proc(c: ^Command, data: []byte, total: ^u64) -> int {
    count, consumed := len(data), len(data)
    if c.uid != "" {
        count, consumed = filter_log(data, c.uid)
        if consumed == 0 && len(data) == PIPE_SIZE {
            c.write_error = true
            return 0
        }
    }

    if count > 0 {
        written: u32
        if !w.WriteFile(c.file, raw_data(data), u32(count), &written, nil) || int(written) != count {
            c.write_error = true
            return 0
        }
        total^ += u64(written)
        sync.atomic_store(&c.bytes_written, total^)
        c.has_logs = true
    }
    return copy(data, data[consumed:])
}

package main

import w "core:sys/windows"
import "core:strings"
import "core:fmt"
import "core:sync"
import "core:thread"
import "core:time"


// 两个工作线程可能同时输出，整条消息共用一把锁。Release 编译掉日志。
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

adb_path: string
launch_lock: sync.Mutex

Command :: struct {
    worker: ^thread.Thread,
    line: string,
    file: w.HANDLE,
    lookup, uid: string,
    stop, started: bool,
    success, stopped, write_error, overflow, has_logs: bool,
    output: [65536]byte,
    count: int,
    bytes_written: u64,
}

start :: proc(c: ^Command, args: ..string) -> bool {
    assert(c.worker == nil)
    b := strings.builder_make(context.temp_allocator)
    // Every argument is a fixed option, serial or file name. Reject invalid
    // values so a trailing backslash cannot escape the closing quote.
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
    c.line = strings.clone(command)
    c.worker = thread.create_and_start_with_poly_data(c, run)
    return true
}

// Only the worker accesses the result fields until join. Stop and started
// are the two signals shared with the window while the process runs.
run :: proc(c: ^Command) {
    tag := "scan" if c == &scan else "packages" if c == &packages else "task"
    defer delete(c.line)
    defer free_all(context.temp_allocator)
    began: time.Tick
    code: u32
    have_code := false
    when ODIN_DEBUG {began = time.tick_now()}
    defer {
        when ODIN_DEBUG {
            if c.count > 0 && (c == &task || !c.success || c.overflow) {
                trace(tag, "%s", strings.trim_space(string(c.output[:c.count])))
            }
            elapsed := int(time.tick_since(began)/time.Millisecond)
            if have_code {
                trace(tag, "exit=%d elapsed=%dms", code, elapsed)
            } else {
                trace(tag, "No exit code (started=%t, stop requested=%t)", c.started, sync.atomic_load(&c.stop))
            }
            if c.stopped {trace(tag, "ADB client terminated")}
            if c.write_error {trace(tag, "Log write failed")}
            if c.overflow {trace(tag, "Output truncated at %d bytes", c.count)}
        }
    }
    defer {
        if c.file != nil {
            if !w.FlushFileBuffers(c.file) {c.write_error = true}
            w.CloseHandle(c.file)
        }
    }
    // 录制线程独占文件，停止时排空管道，再刷盘并关闭文件。
    info: w.PROCESS_INFORMATION
    reader: w.HANDLE
    {
        // A simultaneous device scan must never inherit another command's writers.
        sync.mutex_lock(&launch_lock)
        defer sync.mutex_unlock(&launch_lock)
        sa := w.SECURITY_ATTRIBUTES{nLength = size_of(w.SECURITY_ATTRIBUTES), bInheritHandle = true}
        input := w.CreateFileW(wide("NUL"), w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, &sa, w.OPEN_EXISTING, 0, nil)
        if input == w.INVALID_HANDLE_VALUE {return}
        defer w.CloseHandle(input)
        writer: w.HANDLE
        if !w.CreatePipe(&reader, &writer, &sa, 65536) {return}
        defer w.CloseHandle(writer)
        defer if info.hProcess == nil {w.CloseHandle(reader)}
        if !w.SetHandleInformation(reader, w.HANDLE_FLAG_INHERIT, 0) {return}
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
        trace(tag, "%s", c.line)
        if !w.CreateProcessW(wide(adb_path), wide(c.line), nil, nil, true,
                             w.CREATE_NO_WINDOW, nil, nil, &si, &info) {
            when ODIN_DEBUG {trace(tag, "CreateProcessW failed: %v", w.GetLastError())}
            return
        }
        w.CloseHandle(info.hThread)
    }
    defer w.CloseHandle(reader)
    defer w.CloseHandle(info.hProcess)
    sync.atomic_store(&c.started, true)
    buf: [65536]byte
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
        exited := w.WaitForSingleObject(info.hProcess, 0) == w.WAIT_OBJECT_0
        if !exited && !c.stopped && sync.atomic_load(&c.stop) {
            c.stopped = bool(w.TerminateProcess(info.hProcess, 1))
        }
        available, n: u32
        w.PeekNamedPipe(reader, nil, 0, nil, &available, nil)
        if available == 0 {
            if exited {break}
            // 空闲时降低轮询频率，有数据后立即恢复。
            w.WaitForSingleObject(info.hProcess, wait_ms)
            wait_ms = min(wait_ms*2, 25)
            continue
        }
        wait_ms = 1
        if !w.ReadFile(reader, &buf[pending], min(available, u32(len(buf)-pending)), &n, nil) {
            when ODIN_DEBUG {trace(tag, "ReadFile failed: %v", w.GetLastError())}
            w.TerminateProcess(info.hProcess, 1)
            w.WaitForSingleObject(info.hProcess, w.INFINITE)
            return
        }
        if c.file != nil {
            tail: []byte
            if c.uid != "" {
                size := pending + int(n)
                matched, consumed := filter_log(buf[:size], c.uid)
                if consumed == 0 && size == len(buf) {
                    c.write_error = true
                    sync.atomic_store(&c.stop, true)
                    pending = 0
                    continue
                }
                tail = buf[consumed:size]
                n = u32(matched)
            }
            written: u32
            if n > 0 && (!w.WriteFile(c.file, &buf, n, &written, nil) || written != n) {
                c.write_error = true
                sync.atomic_store(&c.stop, true)
            }
            if written > 0 {
                total += u64(written)
                sync.atomic_store(&c.bytes_written, total)
                c.has_logs = true
            }
            pending = copy(buf[:], tail)
        } else {
            copied := copy(c.output[c.count:], buf[:n])
            c.count += copied
            if copied < int(n) {c.overflow = true}
        }
    }
    have_code = bool(w.GetExitCodeProcess(info.hProcess, &code))
    c.success = have_code && code == 0
}

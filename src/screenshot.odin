package main

import w "core:sys/windows"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"

// 截屏使用独立的 ADB 客户端，不占用录制任务，也不改变日志链接。
capture: Command
capture_started: time.Tick
images, pending_image: string

take_screenshot :: proc() {
    if images == "" || os.make_directory_all(images) != nil {
        show_error("无法创建截图目录，请检查写入权限")
        return
    }

    prefix := media_prefix(images)
    for i in 0..<100 {
        path := media_path(prefix, "png", i)
        if os.exists(path) {continue}
        temp := fmt.tprintf("%s.part", path)
        file := w.CreateFileW(wide(temp), w.GENERIC_WRITE, 0, nil, w.CREATE_NEW, w.FILE_ATTRIBUTE_NORMAL, nil)
        if file == w.INVALID_HANDLE_VALUE {
            if w.GetLastError() == w.ERROR_FILE_EXISTS {continue}
            break
        }

        // exec-out 直接输出二进制。沿用文件写入管道，避免 64 KiB 文本缓冲截断 PNG。
        capture.file = file
        if !start(&capture, "screenshot", adb_path, "-s", devices[selected].serial, "exec-out", "screencap", "-p") {
            w.CloseHandle(file)
            os.remove(temp)
            capture = {}
            break
        }
        pending_image = strings.clone(path)
        capture_started = time.tick_now()
        show_status("正在截屏…")
        update_controls()
        return
    }
    show_error("无法创建截图文件，请检查目录权限")
}

poll_capture :: proc() {
    if capture.worker == nil {return}
    if !join_if_done(&capture) {
        if time.tick_since(capture_started) > 20*time.Second {sync.atomic_store(&capture.stop, true)}
        return
    }

    // adb 可能把设备端错误写到 stdout。检查 PNG 签名和 IEND 后才发布文件。
    temp := fmt.tprintf("%s.part", pending_image)
    saved := false
    if capture.success && !capture.stop && !capture.write_error {
        data, err := os.read_entire_file(temp, context.temp_allocator)
        if err == nil && strings.has_prefix(string(data), "\x89PNG\r\n\x1a\n") &&
           strings.has_suffix(string(data), "\x00\x00\x00\x00IEND\xae\x42\x60\x82") {
            saved = bool(w.MoveFileExW(wide(temp), wide(pending_image), 0))
        }
    }
    if !saved {os.remove(temp)}
    delete(pending_image)
    pending_image = ""
    capture = {}
    if closing {return}
    show_status("截图已保存到截图目录" if saved else "截屏失败，请检查设备连接和磁盘空间", !saved)
    update_controls()
}

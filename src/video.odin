package main

import w "core:sys/windows"
import "core:fmt"
import "core:encoding/endian"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
videos: string
video: struct {
    phase: enum {Idle, Recording, Stopping, Checking, Downloading, Cleaning},
    serial, model, remote, path: string,
    started, phase_time: time.Tick,
    command, interrupt: Command,
    failure_hint: string,
}

// 约 4.9 MB / 分钟。实际体积由手机的编码器和画面内容决定。
COMPACT_VIDEO_BITRATE :: 650_000

start_video :: proc() {
    if !device_ready() || video.phase != .Idle {return}
    if videos == "" || os.make_directory_all(videos) != nil {
        show_error("无法创建视频目录，请检查写入权限")
        return
    }
    serial := devices[selected].serial
    video.model = strings.clone(devices[selected].model)
    video.serial = strings.clone(serial)
    id := time.to_unix_nanoseconds(time.now())
    video.remote = fmt.aprintf("/sdcard/ADBHelper_%d.mp4", id)
    prefix := media_prefix(videos)
    for i in 0..<100 {
        path := media_path(prefix, "mp4", i)
        if os.exists(path) || os.exists(fmt.tprintf("%s.part", path)) {continue}
        video.path = strings.clone(path)
        break
    }
    if video.path == "" {
        finish_video("视频文件重名，请稍后重试")
        return
    }
    // 录屏不读取或写入触点。缺少命令时输出单独标记，区别于传输故障。
    native := w.SendMessageW(native_quality, w.BM_GETCHECK, 0, 0) == 1
    check :: "command -v screenrecord >/dev/null || { echo unsupported; exit 127; }; "
    bitrate := "" if native else fmt.tprintf("--bit-rate %d", COMPACT_VIDEO_BITRATE)
    line := fmt.tprintf("%s exec screenrecord --time-limit 180 %s %s", check, bitrate, video.remote)
    video.started = time.tick_now()
    video.phase = .Recording
    if !start(&video.command, "video", adb_path, "-s", serial, "shell", line) {
        finish_video("无法启动 ADB 录屏")
        return
    }
    set_text(video_button, "停止录屏")
    set_text(video_status, "录屏中  00:00 / 03:00")
    show_status("原生画质录屏，最长 3 分钟" if native else "小体积录屏，最长 3 分钟")
    update_controls()
}

stop_video :: proc() {
    if video.phase != .Recording {return}
    video.phase = .Stopping
    video.phase_time = {}
    set_text(video_status, "正在结束录屏…")
    update_controls()
}

// 仅匹配本次输出路径，避免停止手机上的其他录屏。
interrupt_video :: proc() {
    line := fmt.tprintf("for p in $(pidof screenrecord); do if tr '\\000' '\\n' < /proc/$p/cmdline | grep -Fxq '%s'; then kill -2 $p; exit $?; fi; done; exit 1", video.remote)
    video.phase_time = time.tick_now()
    if !start(&video.interrupt, "stop-video", adb_path, "-s", video.serial, "shell", line) {
        video.phase = .Recording
        show_error("无法发送停止命令，请重试或等待自动结束")
        update_controls()
    }
}

finish_video :: proc(message: string, saved := false) {
    assert(video.command.worker == nil && video.interrupt.worker == nil)
    show_status(message, !saved)
    set_text(video_status, "无声录屏 · 最长 3 分钟")
    delete(video.model)
    delete(video.serial)
    delete(video.remote)
    delete(video.path)
    video = {}
    set_text(video_button, "开始录屏")
    update_controls()
}

// 设备列表每两秒才刷新一次。失败时单独确认本次录屏的设备，不能用缓存猜测连接状态。
check_video_connection :: proc(hint: string) {
    video.failure_hint = hint
    video.phase = .Checking
    video.phase_time = time.tick_now()
    set_text(video_status, "正在检查设备连接…")
    update_controls()
    if !start(&video.command, "video-check", adb_path, "-s", video.serial, "get-state") {
        finish_video("录屏失败，无法启动 ADB 检查设备连接")
    }
}

poll_video :: proc() {
    if video.phase == .Idle {return}
    if video.interrupt.worker != nil {
        if !join_if_done(&video.interrupt) {
            if time.tick_since(video.phase_time) > 6*time.Second {sync.atomic_store(&video.interrupt.stop, true)}
            return
        }
        if !video.interrupt.success && !closing {
            video.phase = .Recording
            show_error("停止录屏失败，请重试或等待自动结束")
            update_controls()
        }
        video.interrupt = {}
    }
    if !join_if_done(&video.command) {
        switch video.phase {
        case .Idle: unreachable()
        case .Recording, .Stopping:
            elapsed := time.tick_since(video.started)
            seconds := min(180, int(elapsed/time.Second))
            if video.phase == .Recording && video.phase_time == {} {
                set_text(video_status, fmt.tprintf("录屏中  %02d:%02d / 03:00", seconds/60, seconds%60))
            }
            if video.phase == .Stopping && video.phase_time == {} && elapsed >= 1500*time.Millisecond {interrupt_video()}
            if elapsed > 200*time.Second {sync.atomic_store(&video.command.stop, true)}
        case .Checking:
            if time.tick_since(video.phase_time) > 4*time.Second {sync.atomic_store(&video.command.stop, true)}
        case .Cleaning:
            if time.tick_since(video.phase_time) > 10*time.Second {sync.atomic_store(&video.command.stop, true)}
        case .Downloading:
            if time.tick_since(video.phase_time) > 180*time.Second {sync.atomic_store(&video.command.stop, true)}
        }
        return
    }

    ok := video.command.success
    output := strings.clone(strings.trim_space(string(video.command.output[:video.command.count])), context.temp_allocator)
    video.command = {}
    temp := fmt.tprintf("%s.part", video.path)
    switch video.phase {
    case .Idle: unreachable()
    case .Checking:
        if ok && output == "device" {
            finish_video(video.failure_hint)
        } else if strings.contains(output, "unauthorized") {
            finish_video("录屏失败，请解锁手机并允许 USB 调试")
        } else {
            finish_video("录屏失败，无法连接设备，请检查 USB 或无线调试连接")
        }
    case .Recording, .Stopping:
        if output == "unsupported" || strings.contains(output, "screenrecord: not found") {
            finish_video(fmt.tprintf("暂不支持 %s 设备录屏", video.model))
            return
        }
        if !ok {
            if strings.contains(output, "No space left") {
                finish_video("录屏失败，手机存储空间不足，请清理后重试")
            } else if strings.contains(output, "codec") || strings.contains(output, "encoder") {
                finish_video(fmt.tprintf("暂不支持 %s 设备录屏，编码器无法启动", video.model))
            } else if strings.contains(output, "Permission denied") {
                finish_video("录屏权限被拒绝，请解锁手机并检查写入权限")
            } else {
                check_video_connection("录屏失败，设备已连接，请确认手机屏幕已解锁后重试")
            }
            return
        }
        video.phase = .Downloading
        video.phase_time = time.tick_now()
        set_text(video_status, "正在保存录屏…")
        update_controls()
        if !start(&video.command, "pull", adb_path, "-s", video.serial, "pull", video.remote, temp) {
            finish_video("视频下载失败，请检查手机上的原文件")
        }
    case .Downloading:
        if !ok {
            os.remove(temp)
            check_video_connection("视频下载失败，请确认手机已解锁且录屏文件可访问")
            return
        }
        if !complete_mp4(temp) {
            os.remove(temp)
            finish_video("录屏文件不完整，请确认手机已解锁后重新录制")
            return
        }
        if !w.MoveFileExW(wide(temp), wide(video.path), w.MOVEFILE_WRITE_THROUGH) {
            os.remove(temp)
            finish_video("视频保存失败，请检查电脑磁盘空间和目录权限")
            return
        }
        video.phase = .Cleaning
        video.phase_time = time.tick_now()
        if !start(&video.command, "cleanup", adb_path, "-s", video.serial, "shell", "rm", video.remote) {finish_video("视频已保存，手机上的副本未清理")}
    case .Cleaning:
        finish_video("录屏已保存到视频目录" if ok else "视频已保存，手机临时文件未能删除", ok)
    }
}

// 只读取顶层 box 的头，检查媒体数据和索引，避免将整段录像读入内存。
complete_mp4 :: proc(path: string) -> bool {
    file, err := os.open(path)
    if err != nil {return false}
    defer os.close(file)
    size, size_err := os.file_size(file)
    if size_err != nil {return false}
    offset: i64
    media, index: bool
    header: [8]byte
    for offset < size {
        n, read_err := os.read_at(file, header[:], offset)
        if read_err != nil || n != 8 {return false}
        kind := string(header[4:])
        length := i64(endian.unchecked_get_u32be(header[:]))
        header_size: i64 = 8
        if length == 1 {
            extended: [8]byte
            count, err := os.read_at(file, extended[:], offset+8)
            if err != nil || count != 8 {return false}
            length = i64(endian.unchecked_get_u64be(extended[:]))
            header_size = 16
        }
        if length < header_size || length > size-offset {return false}
        if kind == "mdat" && length > header_size {media = true}
        if kind == "moov" && length > header_size {index = true}
        offset += length
    }
    return media && index
}

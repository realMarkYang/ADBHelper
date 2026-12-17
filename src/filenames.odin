package main

import w "core:sys/windows"
import "core:fmt"
import "core:strings"

foreign import kernel32 "system:kernel32.lib"
@(default_calling_convention="system")
foreign kernel32 {
    GetLocalTime :: proc(now: ^w.SYSTEMTIME) ---
}

// 文件名使用设备列表中的型号，替换 Windows 不允许的字符。
device_filename :: proc() -> string {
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
    return strings.to_string(model)
}

// 取截屏或开始录屏时的电脑本地时间，方便按日期查找。
media_prefix :: proc(folder: string) -> string {
    t: w.SYSTEMTIME
    GetLocalTime(&t)
    return fmt.tprintf("%s\\%s_%04d-%02d-%02d_%02d-%02d-%02d", folder, device_filename(),
                       t.year, t.month, t.day, t.hour, t.minute, t.second)
}

media_path :: proc(prefix, ext: string, index: int) -> string {
    if index == 0 {return fmt.tprintf("%s.%s", prefix, ext)}
    return fmt.tprintf("%s_%02d.%s", prefix, index, ext)
}

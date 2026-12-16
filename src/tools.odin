package main

import "core:os"
import "core:fmt"
import w "core:sys/windows"

// 直接 odin build src 时默认使用外部 ADB。odin run . 默认传入 EMBED_ADB=true。
// when 在编译期选择分支，external 构建不需要读取 vendor/adb 下的文件。
embed_adb :: #config(EMBED_ADB, false)

prepare_adb :: proc(local: string) -> string {
    when !embed_adb {
        // 按程序所在目录找 adb，避免从快捷方式启动时工作目录不同，也不依赖 PATH。
        dir, err := os.get_executable_directory(context.temp_allocator)
        if err != nil {return ""}
        return fmt.aprintf("%s\\adb\\adb.exe", dir)
    } else {
        if local == "" {return ""}
        files :: [?]string{"AdbWinApi.dll", "AdbWinUsbApi.dll", "NOTICE.txt", "source.properties", "adb.exe"}
        // #load 在编译时读取原始字节，编译器把这些常量连同程序代码写入最终 EXE。
        // Odin string 记录指针和长度，二进制中的 0 字节不会截断内容。这里没有压缩或编码转换。
        // files[i] 是落盘文件名，data[i] 是对应内容。更新平台工具时两组顺序必须保持一致。
        data := [?]string{
            #load("../vendor/adb/AdbWinApi.dll", string),
            #load("../vendor/adb/AdbWinUsbApi.dll", string),
            #load("../vendor/adb/NOTICE.txt", string),
            #load("../vendor/adb/source.properties", string),
            #load("../vendor/adb/adb.exe", string),
        }
        // Windows 需要从磁盘加载 adb.exe 和相邻 DLL。缓存放在当前用户的 LOCALAPPDATA 下，
        // 目录名包含平台工具版本和构建号，升级时要与 first 中的版本检查一起更新。
        root := fmt.tprintf("%s\\AndroidTestTool", local)
        dir := fmt.tprintf("%s\\platform-tools-32.0.0-8006631", root)
        if os.make_directory_all(root) != nil {return ""}
        if !os.exists(dir) {
            // 先在同一父目录内写完所有文件，再一次性改名，避免其他实例看到写到一半的目录。
            staging, err := os.make_directory_temp(root, "setup-", context.temp_allocator)
            if err != nil {return ""}
            defer {
                // 中途失败或另一个实例抢先发布时清理自己的临时文件。改名成功后原路径已不存在。
                for name in files {os.remove(fmt.tprintf("%s\\%s", staging, name))}
                os.remove(staging)
            }
            for name, i in files {
                if os.write_entire_file_from_string(fmt.tprintf("%s\\%s", staging, name), data[i]) != nil {return ""}
            }
            // 不覆盖已存在的目标目录。如果另一实例先完成改名，转到下面校验它写出的文件。
            if !w.MoveFileExW(wide(staging), wide(dir), w.MOVEFILE_WRITE_THROUGH) && !os.exists(dir) {return ""}
        }
        for name, i in files {
            // 每次启动都逐字节比对，包括第一次写入和复用缓存。缺失或不一致就返回空路径，
            // 不自动覆盖旧文件，也不执行它。这里只校验缓存是否与当前 EXE 一致，不校验发行者签名。
            bytes, err := os.read_entire_file(fmt.tprintf("%s\\%s", dir, name), context.allocator)
            defer delete(bytes)
            if err != nil || string(bytes) != data[i] {
                trace("app", "Cache verification failed: %s/%s (%v)", dir, name, err)
                return ""
            }
        }
        // 路径交给 main 持有，后续所有工作线程都用这个绝对路径启动 adb 子进程。
        return fmt.aprintf("%s\\adb.exe", dir)
    }
}

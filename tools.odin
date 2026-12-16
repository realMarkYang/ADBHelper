package main

import "core:os"
import "core:fmt"
import w "core:sys/windows"

embed_adb :: #config(EMBED_ADB, false)

prepare_adb :: proc(local: string) -> string {
    when !embed_adb {
        dir, err := os.get_executable_directory(context.temp_allocator)
        if err != nil {return ""}
        return fmt.aprintf("%s\\adb\\adb.exe", dir)
    } else {
        if local == "" {return ""}
        files :: [?]string{"AdbWinApi.dll", "AdbWinUsbApi.dll", "NOTICE.txt", "source.properties", "adb.exe"}
        data := [?]string{
            #load("vendor/adb/AdbWinApi.dll", string),
            #load("vendor/adb/AdbWinUsbApi.dll", string),
            #load("vendor/adb/NOTICE.txt", string),
            #load("vendor/adb/source.properties", string),
            #load("vendor/adb/adb.exe", string),
        }
        root := fmt.tprintf("%s\\AndroidTestTool", local)
        dir := fmt.tprintf("%s\\platform-tools-32.0.0-8006631", root)
        if os.make_directory_all(root) != nil {return ""}
        if !os.exists(dir) {
            // Publish a complete directory in one rename, even on simultaneous launches.
            staging, err := os.make_directory_temp(root, "setup-", context.temp_allocator)
            if err != nil {return ""}
            defer {
                for name in files {os.remove(fmt.tprintf("%s\\%s", staging, name))}
                os.remove(staging)
            }
            for name, i in files {
                if os.write_entire_file_from_string(fmt.tprintf("%s\\%s", staging, name), data[i]) != nil {return ""}
            }
            if !w.MoveFileExW(wide(staging), wide(dir), w.MOVEFILE_WRITE_THROUGH) && !os.exists(dir) {return ""}
        }
        for name, i in files {
            bytes, err := os.read_entire_file(fmt.tprintf("%s\\%s", dir, name), context.allocator)
            defer delete(bytes)
            if err != nil || string(bytes) != data[i] {
                trace("app", "Cache verification failed: %s/%s (%v)", dir, name, err)
                return ""
            }
        }
        return fmt.aprintf("%s\\adb.exe", dir)
    }
}

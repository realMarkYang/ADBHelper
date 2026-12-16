package first

import "core:fmt"
import "core:os"
import "core:strings"

// 从仓库根目录运行 odin run first，构建器和应用各自拥有 main。
main :: proc() {
    mode := "release"
    if len(os.args) > 1 {mode = os.args[1]}
    external := len(os.args) == 3 && os.args[2] == "external"
    if (mode != "debug" && mode != "release") || len(os.args) > 2 && !external {
        fmt.eprintln("Usage: odin run first -- [debug|release] [external]")
        os.exit(2)
    }

    // 嵌入版本必须与 tools.odin 使用的缓存目录一致。
    if !external {
        files :: [?]string{"adb.exe", "AdbWinApi.dll", "AdbWinUsbApi.dll", "NOTICE.txt", "source.properties"}
        for name in files {
            path := fmt.tprintf("vendor/adb/%s", name)
            if !os.is_file(path) {
                fmt.eprintln("Missing", path, "- see README.md or use external")
                os.exit(1)
            }
        }
        data, err := os.read_entire_file("vendor/adb/source.properties", context.temp_allocator)
        valid := false
        for line in strings.split_lines(string(data), context.temp_allocator) {
            if strings.trim_space(line) == "Pkg.Revision=32.0.0" {valid = true}
        }
        if err != nil || !valid {
            fmt.eprintln("Expected Android Platform-Tools 32.0.0")
            os.exit(1)
        }
    }

    dir := fmt.tprintf("build/%s%s", mode, "-external" if external else "")
    if err := os.make_directory_all(dir); err != nil {
        fmt.eprintln("Cannot create", dir, err)
        os.exit(1)
    }
    // ODIN_VERSION 只有年月，取完整版本以区分同月的 nightly 构建。
    compiler := ODIN_VERSION
    result, output, _, probe_err := os.process_exec({command = {"odin", "version"}}, context.temp_allocator)
    if probe_err == nil && result.exit_code == 0 {
        _, _, version := strings.partition(strings.trim_space(string(output)), " version ")
        if version != "" {compiler = version}
    }
    debug := mode == "debug"
    args := []string{
        "odin", "build", ".", "-resource:app.rc", "-target:windows_amd64",
        "-debug" if debug else "-subsystem:windows",
        "-o:none" if debug else "-o:speed",
        fmt.tprintf("-define:EMBED_ADB=%t", !external),
        fmt.tprintf("-define:COMPILER_VERSION=%s", compiler),
        fmt.tprintf("-out:%s/ADBHelper.exe", dir),
    }
    fmt.println(strings.join(args, " ", context.temp_allocator))
    child, err := os.process_start({command = args, stdout = os.stdout, stderr = os.stderr})
    if err != nil {
        fmt.eprintln("Cannot launch Odin", err)
        os.exit(1)
    }
    state, wait_err := os.process_wait(child)
    if wait_err != nil {
        fmt.eprintln("Cannot wait for Odin", wait_err)
        os.exit(1)
    }
    os.exit(state.exit_code)
}

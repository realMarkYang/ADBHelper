package main

import "core:fmt"
import "core:os"
import "core:strings"

// 由链接器声明 SysLink 所需的公共控件版本。
COMMON_CONTROLS ::
    "type='win32' name='Microsoft.Windows.Common-Controls' " +
    "version='6.0.0.0' processorArchitecture='*' " +
    "publicKeyToken='6595b64144ccf1df' language='*'"

main :: proc() {
    run_after_build := len(os.args) == 1
    mode := "debug"
    if len(os.args) > 1 {mode = os.args[1]}
    external := len(os.args) == 3 && os.args[2] == "external"
    if (mode != "debug" && mode != "release") || len(os.args) > 2 && !external {
        fmt.eprintln("Usage: odin run . -- [debug|release] [external]")
        os.exit(2)
    }

    debug := mode == "debug"
    if !external {check_adb()}

    dir := fmt.tprintf("build/%s%s", mode, "-external" if external else "")
    if err := os.make_directory_all(dir); err != nil {
        fmt.eprintln("Cannot create", dir, err)
        os.exit(1)
    }

    exe := fmt.tprintf("%s/ADBHelper.exe", dir)
    args := []string{
        "odin", "build", "src", "-resource:app.rc", "-target:windows_amd64",
        fmt.tprintf(`-extra-linker-flags:/MANIFEST:EMBED /MANIFESTDEPENDENCY:"%s"`, COMMON_CONTROLS),
        "-debug" if debug else "-subsystem:windows",
        "-o:none" if debug else "-o:speed",
        fmt.tprintf("-define:EMBED_ADB=%t", !external),
        fmt.tprintf("-define:COMPILER_VERSION=%s", compiler_version()),
        fmt.tprintf("-out:%s", exe),
    }

    execute(args)
    if run_after_build {execute([]string{exe})}
}

execute :: proc(args: []string) {
    fmt.println(strings.join(args, " ", context.temp_allocator))
    // 参数逐项传递给编译器，沿用构建器的标准输出和错误流。等待结束后把退出码交还终端。
    child, err := os.process_start({command = args, stdout = os.stdout, stderr = os.stderr})
    if err != nil {
        fmt.eprintln("Cannot launch", args[0], err)
        os.exit(1)
    }
    state, wait_err := os.process_wait(child)
    if wait_err != nil {
        fmt.eprintln("Cannot wait for", args[0], wait_err)
        os.exit(1)
    }
    if state.exit_code != 0 {os.exit(state.exit_code)}
}

compiler_version :: proc() -> string {
    // ODIN_VERSION 只有年月，取完整版本以区分同月的 nightly 构建。
    result, output, _, probe_err := os.process_exec({command = {"odin", "version"}}, context.temp_allocator)
    if probe_err == nil && result.exit_code == 0 {
        _, _, version := strings.partition(strings.trim_space(string(output)), " version ")
        if version != "" {return version}
    }
    return ODIN_VERSION
}

// 与 src/tools.odin 中的版本化缓存目录保持一致。
check_adb :: proc() {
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

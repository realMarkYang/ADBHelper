package main

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import w "core:sys/windows"
import "core:strings"
import "updater"

COMMON_CONTROLS ::
	"type='win32' name='Microsoft.Windows.Common-Controls' " +
	"version='6.0.0.0' processorArchitecture='*' " +
	"publicKeyToken='6595b64144ccf1df' language='*'"

main :: proc()
{
	run_after_build := len(os.args) == 1

	mode := "debug"
	external := false

	if len(os.args) > 1
	{
		mode = os.args[1]
	}

	if len(os.args) > 2
	{
		external = os.args[2] == "external"
	}

	publish := mode == "publish"

	if publish
	{
		mode = "release"
	}

	if (mode != "debug" && mode != "release") || (len(os.args) > 2 && (!external || publish)) || len(os.args) > 3
	{
		fmt.eprintln("Usage: odin run . -- [debug|release] [external]")
		fmt.eprintln("       odin run . -- publish")
		os.exit(2)
	}

	update := updater.read_config()

	if publish && update.base_url == ""
	{
		fail("Set base_url in UPDATE before publishing")
	}

	if !external
	{
		check_adb()
	}

	debug := mode == "debug"
	dir := fmt.tprintf("build/%s%s", mode, "-external" if external else "")

	if err := os.make_directory_all(dir); err != nil
	{
		fail(fmt.tprintf("Cannot create %s: %v", dir, err))
	}

	exe := fmt.tprintf("%s/ADBHelper.exe", dir)

	stamp: w.SYSTEMTIME
	GetLocalTime(&stamp)
	adb, build, api, usb := "External", "External", "External", "External"
	if !external
	{
		_, output, _, err := os.process_exec({command = {"vendor/adb/adb.exe", "version"}}, context.temp_allocator)
		if err != nil do fail("Cannot run adb version")
		lines := strings.split_lines(string(output), context.temp_allocator)
		if len(lines) < 2 do fail("Missing adb version")
		_, _, adb = strings.partition(strings.trim_space(lines[0]), "version ")
		_, _, build = strings.partition(strings.trim_space(lines[1]), "Version ")
		if adb == "" || build == "" do fail("Unexpected adb version output")
		api = dll_version("vendor/adb/AdbWinApi.dll")
		usb = dll_version("vendor/adb/AdbWinUsbApi.dll")
	}

	args := []string {
		"odin",
		"build",
		"src",
		fmt.tprintf("-define:BUILD_TIME=%04d-%02d-%02d %02d:%02d:%02d", stamp.year, stamp.month, stamp.day, stamp.hour, stamp.minute, stamp.second),
		fmt.tprintf("-define:ADB_VERSION=%s", adb),
		fmt.tprintf("-define:ADB_BUILD=%s", build),
		fmt.tprintf("-define:ADB_API=%s", api),
		fmt.tprintf("-define:ADB_USB=%s", usb),
		"-resource:app.rc",
		"-target:windows_amd64",
		fmt.tprintf(`-extra-linker-flags:/MANIFEST:EMBED /MANIFESTDEPENDENCY:"%s"`, COMMON_CONTROLS),
		"-debug" if debug else "-subsystem:windows",
		"-o:none" if debug else "-o:speed",
		fmt.tprintf("-define:EMBED_ADB=%t", !external),
		fmt.tprintf("-define:COMPILER_VERSION=%s", compiler_version()),
		fmt.tprintf("-out:%s", exe),
	}

	execute(args)

	if publish
	{
		publish_update(exe, update.version)
	}

	if run_after_build
	{
		execute([]string{exe})
	}
}

execute :: proc(args: []string)
{
	fmt.println(strings.join(args, " ", context.temp_allocator))

	child, err := os.process_start({command = args, stdout = os.stdout, stderr = os.stderr})

	if err != nil
	{
		fail(fmt.tprintf("Cannot launch %s: %v", args[0], err))
	}

	state, wait_err := os.process_wait(child)

	if wait_err != nil
	{
		fail(fmt.tprintf("Cannot wait for %s: %v", args[0], wait_err))
	}

	if state.exit_code != 0
	{
		os.exit(state.exit_code)
	}
}

compiler_version :: proc() -> string
{
	_, output, _, err := os.process_exec({command = {"odin", "version"}}, context.temp_allocator)

	if err == nil
	{
		_, _, version := strings.partition(strings.trim_space(string(output)), " version ")

		if version != ""
		{
			return version
		}
	}

	return ODIN_VERSION
}

check_adb :: proc()
{
	files :: [?]string{"adb.exe", "AdbWinApi.dll", "AdbWinUsbApi.dll", "NOTICE.txt", "source.properties"}

	for name in files
	{
		path := fmt.tprintf("vendor/adb/%s", name)

		if !os.is_file(path)
		{
			fail(fmt.tprintf("Missing %s - see README.md or use external", path))
		}
	}

	data, err := os.read_entire_file("vendor/adb/source.properties", context.temp_allocator)

	if err != nil
	{
		fail("Cannot read vendor/adb/source.properties")
	}

	for line in strings.split_lines(string(data), context.temp_allocator)
	{
		if strings.trim_space(line) == "Pkg.Revision=32.0.0"
		{
			return
		}
	}

	fail("Expected Android Platform-Tools 32.0.0")
}

publish_update :: proc(exe, version: string)
{
	parts := strings.split(version, ".", context.temp_allocator)

	if len(parts) != 4
	{
		fail("UPDATE version must have four numeric components")
	}

	for part in parts
	{
		if len(part) == 0 || len(part) > 9
		{
			fail("Invalid version in UPDATE")
		}

		for c in part
		{
			if c < '0' || c > '9'
			{
				fail("Invalid version in UPDATE")
			}
		}
	}

	folder :: "build/update"
	target := folder + "/ADBHelper.exe"

	if os.make_directory_all(folder) != nil
	{
		fail("Cannot create build/update")
	}

	if os.copy_file(target, exe) != nil
	{
		fail("Cannot copy update executable")
	}

	data, err := os.read_entire_file(target, context.temp_allocator)

	if err != nil
	{
		fail("Cannot read update executable")
	}

	h: sha2.Context_256
	digest: [32]byte

	sha2.init_256(&h)
	sha2.update(&h, data)
	sha2.final(&h, digest[:])

	hash := hex.encode(digest[:], context.temp_allocator)

	release := struct
	{
		version: string,
		sha256:  string,
	}{version, string(hash)}

	manifest, marshal_err  := json.marshal(release, allocator = context.temp_allocator)

	if marshal_err != nil || os.write_entire_file(folder + "/latest.json", manifest) != nil
	{
		fail("Cannot write latest.json")
	}

	fmt.println("Update files:", target, folder + "/latest.json")
}

fail :: proc(message: string)
{
	fmt.eprintln(message)
	os.exit(1)
}

foreign import kernel "system:kernel32.lib"
foreign kernel
{
	GetLocalTime :: proc "system" (stamp: ^w.SYSTEMTIME) ---
}

dll_version :: proc(path: string) -> string
{
	absolute, err := os.get_absolute_path(path, context.temp_allocator)
	if err != nil do return "Unavailable"
	name := w.utf8_to_wstring(absolute)
	size := w.GetFileVersionInfoSizeW(name, nil)
	if size == 0 do return "Unavailable"
	data := make([]u8, size, context.temp_allocator)
	if !w.GetFileVersionInfoW(name, 0, size, raw_data(data)) do return "Unavailable"
	block: rawptr
	length: u32
	if !w.VerQueryValueW(raw_data(data), w.utf8_to_wstring("\\"), &block, &length) || length < size_of(w.VS_FIXEDFILEINFO) do return "Unavailable"
	info := cast(^w.VS_FIXEDFILEINFO)block
	hi, lo := info.dwFileVersionMS, info.dwFileVersionLS
	return fmt.tprintf("%d.%d.%d.%d", hi >> 16, hi & 0xffff, lo >> 16, lo & 0xffff)
}

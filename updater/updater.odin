package updater

import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:thread"
import w "core:sys/windows"

CLOSE_MESSAGE :: w.WM_APP + 1

Release :: struct {
    version: string,
    sha256:  string,
}

@(private)
check_thread: ^thread.Thread
@(private)
available_release: Release

// Start once from the UI thread. The worker owns its copies of the settings.
start_check :: proc(current_version, base_url: string) -> bool {
    if base_url == "" {return true}
    if check_thread != nil {return false}

    version := strings.clone(current_version)
    url := strings.clone(base_url)
    check_thread = thread.create_and_start_with_poly_data2(version, url, check_worker)
    if check_thread == nil {
        delete(version)
        delete(url)
        return false
    }
    return true
}

// Never block the UI waiting for a network request.
// On success, the caller owns the returned release.
poll :: proc() -> (release: Release, available: bool) {
    if check_thread == nil || !thread.is_done(check_thread) {return}

    thread.join(check_thread)
    thread.destroy(check_thread)
    check_thread = nil

    release = available_release
    available_release = {}
    return release, release.version != ""
}

free_release :: proc(release: Release) {
    delete(release.version)
    delete(release.sha256)
}

@(private)
check_worker :: proc(current_version, base_url: string) {
    defer delete(current_version)
    defer delete(base_url)
    defer free_all(context.temp_allocator)

    data, ok := download(base_url, "latest.json", 4096)
    if !ok {
        when ODIN_DEBUG {fmt.println("[update] Cannot download latest.json")}
        return
    }

    release: Release
    if json.unmarshal(data, &release, allocator = context.temp_allocator) != nil {
        return
    }
    if !is_newer(release.version, current_version) {return}

    digest, err := hex.decode(transmute([]byte)release.sha256, context.temp_allocator)
    if err != nil || len(digest) != 32 {return}

    // The UI reads the result only after joining this thread.
    available_release = {
        version = strings.clone(release.version),
        sha256 = strings.clone(release.sha256),
    }
}

@(private)
is_newer :: proc(remote_version, local_version: string) -> bool {
    remote, remote_ok := version_numbers(remote_version)
    local, local_ok := version_numbers(local_version)
    if !remote_ok || !local_ok {return false}

    for number, i in remote {
        if number != local[i] {
            return number > local[i]
        }
    }
    return false
}

@(private)
version_numbers :: proc(version: string) -> (numbers: [4]u32, ok: bool) {
    parts := strings.split(version, ".", context.temp_allocator)
    if len(parts) < 2 || len(parts) > len(numbers) {return}

    for part, i in parts {
        if len(part) == 0 || len(part) > 9 {return}
        for c in part {
            if c < '0' || c > '9' {return}
        }
        number, valid := strconv.parse_u64(part, 10)
        if !valid {return}
        numbers[i] = u32(number)
    }
    return numbers, true
}

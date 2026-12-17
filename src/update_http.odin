package main

import w "core:sys/windows"
import "core:strconv"
import "core:strings"
import "core:time"

// WinHTTP 使用系统证书验证。禁止重定向，清单和 EXE 都从配置的发布地址获取。
foreign import winhttp "system:winhttp.lib"
@(default_calling_convention="system")
foreign winhttp {
    WinHttpOpen :: proc(agent: w.LPCWSTR, access: u32, proxy, bypass: w.LPCWSTR, flags: u32) -> w.HANDLE ---
    WinHttpConnect :: proc(session: w.HANDLE, server: w.LPCWSTR, port: u16, reserved: u32) -> w.HANDLE ---
    WinHttpOpenRequest :: proc(connection: w.HANDLE, method, path, version, referer: w.LPCWSTR, accept: rawptr, flags: u32) -> w.HANDLE ---
    WinHttpSetTimeouts :: proc(session: w.HANDLE, resolve, connect, send, receive: i32) -> w.BOOL ---
    WinHttpSetOption :: proc(request: w.HANDLE, option: u32, value: rawptr, size: u32) -> w.BOOL ---
    WinHttpSendRequest :: proc(request: w.HANDLE, headers: w.LPCWSTR, headers_len: u32, data: rawptr, data_len, total_len: u32, user: uintptr) -> w.BOOL ---
    WinHttpReceiveResponse :: proc(request: w.HANDLE, reserved: rawptr) -> w.BOOL ---
    WinHttpQueryHeaders :: proc(request: w.HANDLE, info: u32, name: w.LPCWSTR, buffer: rawptr, size, index: ^u32) -> w.BOOL ---
    WinHttpReadData :: proc(request: w.HANDLE, buffer: rawptr, capacity: u32, read: ^u32) -> w.BOOL ---
    WinHttpCloseHandle :: proc(handle: w.HANDLE) -> w.BOOL ---
}

update_get :: proc(base, name: string, limit: int) -> (data: []byte, ok: bool) {
    use_tls := strings.has_prefix(base, "https://")
    rest := ""
    port: u16 = 443
    if use_tls {
        rest = base[len("https://"):]
    } else if strings.has_prefix(base, "http://") {
        rest = base[len("http://"):]
        port = 80
    } else {
        return
    }

    authority, _, path := strings.partition(rest, "/")
    host, colon, port_text := strings.partition(authority, ":")
    if host == "" {return}
    for c in host {
        if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
             (c >= '0' && c <= '9') || c == '.' || c == '-') {return}
    }
    if strings.contains_any(path, "?#\\") {return}
    if colon != "" {
        n, valid := strconv.parse_u64(port_text, 10)
        if !valid || n == 0 || n > 65535 {return}
        port = u16(n)
    }
    path = strings.trim_right(path, "/")
    request_path := strings.concatenate({"/", path, "/", name}, context.temp_allocator) if path != "" else
                    strings.concatenate({"/", name}, context.temp_allocator)

    // HTTPS 使用系统代理，HTTP 直连。WinHTTP 同步调用在后台执行。
    session := WinHttpOpen(wide(APP_NAME), 4 if use_tls else 1, nil, nil, 0)
    if session == nil {return}
    defer WinHttpCloseHandle(session)
    if !WinHttpSetTimeouts(session, 4000, 4000, 4000, 8000) {return}
    connection := WinHttpConnect(session, wide(host), port, 0)
    if connection == nil {return}
    defer WinHttpCloseHandle(connection)
    request := WinHttpOpenRequest(connection, wide("GET"), wide(request_path), nil, nil, nil, 0x00800000 if use_tls else 0)
    if request == nil {return}
    defer WinHttpCloseHandle(request)
    redirect_never: u32 = 0
    if !WinHttpSetOption(request, 88, &redirect_never, size_of(redirect_never)) {return}
    if !WinHttpSendRequest(request, nil, 0, nil, 0, 0, 0) || !WinHttpReceiveResponse(request, nil) {return}
    status: u32
    size := u32(size_of(status))
    // WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER
    if !WinHttpQueryHeaders(request, 19 | 0x20000000, nil, &status, &size, nil) || status != 200 {return}

    bytes := make([dynamic]byte, context.temp_allocator)
    buffer: [64*1024]byte
    started := time.tick_now()
    for {
        count: u32
        if !WinHttpReadData(request, &buffer, len(buffer), &count) {return}
        if count == 0 {return bytes[:], true}
        if len(bytes)+int(count) > limit || time.tick_since(started) > 120*time.Second {return}
        append(&bytes, ..buffer[:count])
    }
}


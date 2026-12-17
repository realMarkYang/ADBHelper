package updater

import w "core:sys/windows"

@(private)
WINHTTP_ACCESS_TYPE_NO_PROXY :: 1           //	不使用代理，直接连接
@(private)
WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY :: 4    //使用自动代理配置
@(private)
WINHTTP_FLAG_SECURE :: 0x00800000           //	使用 HTTPS
@(private)
WINHTTP_OPTION_REDIRECT_POLICY :: 88        //设置重定向策略
@(private)
WINHTTP_OPTION_REDIRECT_POLICY_NEVER :: 0   //禁止重定向
@(private)
WINHTTP_QUERY_STATUS_CODE :: 19             //	获取 HTTP 状态码
@(private)
WINHTTP_QUERY_FLAG_NUMBER :: 0x20000000     //将查询结果作为数字返回

// WinHTTP 使用系统证书验证。禁止重定向，清单和 EXE 都从配置的发布地址获取。
foreign import winhttp "system:winhttp.lib"
@(default_calling_convention = "system", private)
foreign winhttp
{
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

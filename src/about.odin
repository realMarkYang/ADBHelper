package main

import "base:runtime"
import "core:fmt"
import w "core:sys/windows"

about_button: w.HWND
//Christmas saying: May love bloom beneath the Christmas mistletoe! 🎄
//And for now I think we need keep this secret!!
ABOUT_NOTE :: ""
LICENSE_URL :: "https://raw.githubusercontent.com/realMarkYang/ADBHelper/refs/heads/main/LICENSE"

foreign import user32 "system:user32.lib"
foreign user32
{
	DialogBoxParamW :: proc "system" (instance: w.HMODULE, resource: uintptr, owner: w.HWND, callback: type_of(about_proc), param: w.LPARAM) -> int ---
	EndDialog :: proc "system" (dialog: w.HWND, result: int) -> w.BOOL ---
}

show_about :: proc(owner: w.HWND)
{
	if DialogBoxParamW(w.GetModuleHandleW(nil), 202, owner, about_proc, 0) == -1
	{
		w.MessageBoxW(owner, wide("Unable to open the About dialog."), wide("ADBHelper"), 0)
	}
}

windows_version :: proc() -> string
{
	os := w.OSVERSIONINFOEXW{dwOSVersionInfoSize = size_of(w.OSVERSIONINFOEXW)}
	if w.RtlGetVersion(&os) != 0 do return "Unavailable"
	if os.dwMajorVersion == 10 && os.wProductType == 1
	{
		return fmt.tprintf("%d (Build %d)", 11 if os.dwBuildNumber >= 22000 else 10, os.dwBuildNumber)
	}
	return fmt.tprintf("%d.%d (Build %d)", os.dwMajorVersion, os.dwMinorVersion, os.dwBuildNumber)
}

about_proc :: proc "system" (dialog: w.HWND, msg: u32, wp: w.WPARAM, lp: w.LPARAM) -> w.LRESULT
{
	context = runtime.default_context()
	switch msg
	{
	case w.WM_INITDIALOG:
		values := [?]string{
			windows_version(),
			fmt.tprintf("%s (%s, x64)", APP_VERSION, "Debug" if ODIN_DEBUG else "Release"),
			#config(COMPILER_VERSION, ODIN_VERSION),
			#config(BUILD_TIME, "Unavailable"),
			#config(ADB_VERSION, "External"),
			#config(ADB_BUILD, "External"),
			#config(ADB_API, "External"),
			#config(ADB_USB, "External"),
		}
		for value, i in values
		{
			w.SetDlgItemTextW(dialog, 301 + i32(i), wide(value))
		}
		when ABOUT_NOTE != ""
		{
			w.SetDlgItemTextW(dialog, 310, wide(ABOUT_NOTE))
		}
		else
		{
			note := w.GetDlgItem(dialog, 310)
			w.ShowWindow(note, w.SW_HIDE)
			rect, row: w.RECT
			w.GetWindowRect(dialog, &rect)
			w.GetWindowRect(note, &row)
			w.SetWindowPos(dialog, nil, 0, 0, rect.right - rect.left, rect.bottom - rect.top - (row.bottom - row.top), w.SWP_NOMOVE | w.SWP_NOZORDER)
		}
		return 1
	case w.WM_CTLCOLORSTATIC:
		if w.HWND(uintptr(lp)) == w.GetDlgItem(dialog, 310)
		{
			w.SetTextColor(w.HDC(wp), 0x555555)
			w.SetBkColor(w.HDC(wp), w.GetSysColor(w.COLOR_BTNFACE))
			return w.LRESULT(uintptr(w.GetSysColorBrush(w.COLOR_BTNFACE)))
		}
	case w.WM_NOTIFY:
		header := cast(^w.NMHDR)uintptr(lp)
		if header != nil && header.hwndFrom == w.GetDlgItem(dialog, 309) &&
		   (header.code == u32(w.NM_CLICK & 0xffffffff) || header.code == u32(w.NM_RETURN & 0xffffffff))
		{
			if uintptr(w.ShellExecuteW(dialog, wide("open"), wide(LICENSE_URL), nil, nil, 1)) <= 32
			{
				w.MessageBoxW(dialog, wide(LICENSE_URL), wide("Unable to open MIT License"), 0)
			}
			return 1
		}
	case w.WM_COMMAND:
		if wp == 1 || wp == 2
		{
			EndDialog(dialog, 0)
			return 1
		}
	case w.WM_CLOSE:
		EndDialog(dialog, 0)
		return 1
	}
	return 0
}

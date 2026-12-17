package main

import "core:fmt"
import w "core:sys/windows"
import "../updater"

UPDATE_BAR_HEIGHT :: 36
UPDATE_BAR_COLOR  :: w.COLORREF(0xb56712)

update_background, update_label, update_download, update_close: w.HWND
update_bar_visible: bool
pending_update: updater.Release

// 安装、采集或录屏时不能重启主程序。
can_update :: proc() -> bool {
    return !closing && !choosing_apk && task.kind == .Idle &&
           video.phase == .Idle && capture.worker == nil
}

create_update_bar :: proc(hwnd: w.HWND) {
    // 独立的不透明背景覆盖功能区，不参与功能区布局。
    update_background = control(hwnd, "STATIC", "", w.SS_NOTIFY, 0, 0, 520, UPDATE_BAR_HEIGHT)
    update_label = control(hwnd, "STATIC", "", w.SS_NOPREFIX | w.SS_CENTERIMAGE | w.SS_ENDELLIPSIS,
                           16, 0, 330, UPDATE_BAR_HEIGHT)
    update_download = control(hwnd, "BUTTON", "点击下载", w.WS_TABSTOP | w.BS_OWNERDRAW,
                              260, 0, 90, UPDATE_BAR_HEIGHT, link_font)
    update_close = control(hwnd, "BUTTON", "关闭更新提示", w.WS_TABSTOP | w.BS_OWNERDRAW,
                           478, 0, 32, UPDATE_BAR_HEIGHT, heading)

    show_update_controls(false)
}

show_update_controls :: proc(visible: bool) {
    controls := []w.HWND{update_background, update_label, update_download, update_close}
    for child in controls {
        if visible {
            // 按背景、文字、按钮的顺序提升 Z-order，不移动任何控件。
            w.SetWindowPos(child, w.HWND_TOP, 0, 0, 0, 0,
                           w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOACTIVATE | w.SWP_SHOWWINDOW)
        } else {
            w.ShowWindow(child, w.SW_HIDE)
        }
    }
}

is_update_control :: proc(child: w.HWND) -> bool {
    return child == update_background || child == update_label ||
           child == update_download || child == update_close
}

set_update_bar_visible :: proc(hwnd: w.HWND, visible: bool) {
    if update_bar_visible == visible {return}
    update_bar_visible = visible

    if !visible && is_update_control(w.GetFocus()) {
        w.SetFocus(hwnd)
    }
    show_update_controls(visible)

    // 关闭时重绘覆盖区域及其下方的子控件，不改变窗口或功能控件坐标。
    area := w.RECT{0, 0, px(520), px(UPDATE_BAR_HEIGHT)}
    flags := w.RedrawWindowFlags(u32(w.RedrawWindowFlags.RDW_INVALIDATE) |
                                 u32(w.RedrawWindowFlags.RDW_ERASE) |
                                 u32(w.RedrawWindowFlags.RDW_ALLCHILDREN))
    w.RedrawWindow(hwnd, &area, nil, flags)
}

// 根据版本文字的实际宽度放置下载链接，保持两者紧邻。
show_update_bar :: proc(hwnd: w.HWND) {
    message := fmt.tprintf("发现新版本 %s", pending_update.version)
    set_text(update_label, message)

    width := px(260)
    dc := w.GetDC(hwnd)
    if dc != nil {
        previous := w.SelectObject(dc, w.HGDIOBJ(font))
        size: w.SIZE
        if w.GetTextExtentPoint32W(dc, wide(message), w.GetWindowTextLengthW(update_label), &size) {
            width = min(size.cx + px(2), px(330))
        }
        w.SelectObject(dc, previous)
        w.ReleaseDC(hwnd, dc)
    }

    w.SetWindowPos(update_label, nil, px(16), 0, width, px(UPDATE_BAR_HEIGHT), w.SWP_NOZORDER | w.SWP_NOACTIVATE)
    w.SetWindowPos(update_download, nil, px(16) + width + px(12), 0, px(90), px(UPDATE_BAR_HEIGHT),
                   w.SWP_NOZORDER | w.SWP_NOACTIVATE)
    set_update_bar_visible(hwnd, true)
}

dismiss_update :: proc(hwnd: w.HWND) {
    updater.free_release(pending_update)
    pending_update = {}
    set_update_bar_visible(hwnd, false)
}

poll_update :: proc(hwnd: w.HWND) {
    release, available := updater.poll()
    if !available {return}
    if closing {
        updater.free_release(release)
        return
    }

    pending_update = release
    show_update_bar(hwnd)
}

download_update :: proc(hwnd: w.HWND) {
    if pending_update.version == "" {return}
    if !can_update() {
        show_error("请结束当前操作后再下载更新")
        return
    }

    if message := updater.start_update(hwnd, pending_update); message != "" {
        show_error(message)
        return
    }

    dismiss_update(hwnd)
    show_status("正在后台下载更新…")
}

draw_update_button :: proc(item: ^Draw_Item) {
    dc := item.dc
    is_link := item.child == update_download
    brush := w.HBRUSH(w.GetStockObject(w.DC_BRUSH))
    fill := UPDATE_BAR_COLOR
    if item.state & 1 != 0 {fill = 0x97520e}

    w.SetDCBrushColor(dc, fill)
    w.FillRect(dc, &item.rect, brush)
    w.SetTextColor(dc, 0xffffff)
    w.SetBkColor(dc, fill)

    face := link_font if is_link else heading
    old_font := w.SelectObject(dc, w.HGDIOBJ(face))
    label := "点击下载" if is_link else "×"
    format := w.DrawTextFormat(0x24) if is_link else w.DrawTextFormat(0x25)
    w.DrawTextW(dc, wide(label), -1, &item.rect, format)
    w.SelectObject(dc, old_font)

    if keyboard_focus && item.state & 0x10 != 0 {
        w.SetDCBrushColor(dc, 0xffffff)
        pad := px(3)
        frame := w.RECT{pad, pad, item.rect.right - pad, item.rect.bottom - pad}
        w.FrameRect(dc, &frame, brush)
    }
}
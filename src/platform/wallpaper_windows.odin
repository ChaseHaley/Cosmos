package platform

@(require) import "base:runtime"
@(require) import "cosmos:input"
@(require) import "core:log"
@(require) import "core:strings"
@(require) import w "core:sys/windows"

// Reads the Windows desktop wallpaper for a window's monitor through IDesktopWallpaper and WIC
// (native/windows_wallpaper.cpp), returning premultiplied RGBA pixels ready for render.image_upload.
when !HEADLESS {
	foreign import wallpaper_native {
		"../../build/native/wallpaper.lib",
		"system:gdi32.lib",
		"system:ole32.lib",
		"system:shell32.lib",
		"system:windowscodecs.lib",
		"system:user32.lib",
	}

	@(private = "file")
	C_Wallpaper_Data :: struct {
		pixels:        [^]u8,
		width:         i32,
		height:        i32,
		bounds_left:   i32,
		bounds_top:    i32,
		bounds_right:  i32,
		bounds_bottom: i32,
		path:          [^]u8,
		path_len:      i32,
		position:      u8,
		live:          u8,
		bg_r:          u8,
		bg_g:          u8,
		bg_b:          u8,
		_pad:          u8,
	}

	@(private = "file", default_calling_convention = "c")
	foreign wallpaper_native {
		cosmos_wallpaper_read :: proc(
			hwnd: w.HWND,
			max_edge: i32,
			out: ^C_Wallpaper_Data,
		) -> i32 ---
		cosmos_wallpaper_free :: proc(data: ^C_Wallpaper_Data) ---
	}

	// The monitor rectangle holding most of `id`, in virtual-desktop pixels (right and bottom exclusive).
	@(require_results)
	window_monitor_rect :: proc(p: ^Platform, id: input.Window_Id) -> (Screen_Rect, Error) {
		window := find_window(p, id)
		if window == nil {return {}, .Invalid_Window}
		info := w.MONITORINFO {
			cbSize = size_of(w.MONITORINFO),
		}
		// MONITOR_DEFAULTTONEAREST, as window_work_area uses.
		monitor := w.MonitorFromWindow(window.hwnd, w.Monitor_From_Flags(2))
		if !os_ok(w.GetMonitorInfoW(monitor, &info), "GetMonitorInfoW(monitor)") {return {}, .Os}
		r := info.rcMonitor
		return {r.left, r.top, r.right, r.bottom}, .None
	}

	// The window's client area in virtual-desktop pixels (right and bottom exclusive).
	@(require_results)
	window_client_screen_rect :: proc(p: ^Platform, id: input.Window_Id) -> (Screen_Rect, Error) {
		window := find_window(p, id)
		if window == nil {return {}, .Invalid_Window}
		client: w.RECT
		if !os_ok(w.GetClientRect(window.hwnd, &client), "GetClientRect(screen)") {return {}, .Os}
		origin := w.POINT{0, 0}
		if !os_ok(w.ClientToScreen(window.hwnd, &origin), "ClientToScreen(screen)") {return {}, .Os}
		return {origin.x, origin.y, origin.x + client.right, origin.y + client.bottom}, .None
	}

	// Reads and decodes the desktop wallpaper behind `id`'s monitor. Large images are scaled down to at
	// most `max_edge` pixels on their longest side (0 keeps native size). Free with wallpaper_destroy.
	@(require_results)
	window_wallpaper :: proc(
		p: ^Platform,
		id: input.Window_Id,
		max_edge: i32 = 2560,
		allocator := context.allocator,
	) -> (
		Wallpaper,
		Error,
	) {
		window := find_window(p, id)
		if window == nil {return {}, .Invalid_Window}
		raw: C_Wallpaper_Data
		if hr := cosmos_wallpaper_read(window.hwnd, max_edge, &raw); hr < 0 {
			log.errorf("reading desktop wallpaper failed: HRESULT 0x%x", u32(hr))
			return {}, .Os
		}
		defer cosmos_wallpaper_free(&raw)
		out := Wallpaper {
			bounds     = {raw.bounds_left, raw.bounds_top, raw.bounds_right, raw.bounds_bottom},
			position   = Wallpaper_Position(min(raw.position, u8(Wallpaper_Position.Span))),
			background = {raw.bg_r, raw.bg_g, raw.bg_b},
			live       = raw.live != 0,
		}
		if raw.path != nil && raw.path_len > 0 {
			copied, err := strings.clone(string(raw.path[:raw.path_len]), allocator)
			if err != nil {return {}, .Out_Of_Memory}
			out.path = copied
		}
		if raw.pixels != nil && raw.width > 0 && raw.height > 0 {
			size := int(raw.width) * int(raw.height) * 4
			pixels, err := make([]u8, size, allocator)
			if err != nil {
				delete(out.path, allocator)
				return {}, .Out_Of_Memory
			}
			copy(pixels, raw.pixels[:size])
			out.pixels = pixels
			out.width = raw.width
			out.height = raw.height
		}
		return out, .None
	}
}

package platform

@(require) import "cosmos:input"
@(require) import "core:log"
@(require) import w "core:sys/windows"

// The Win32 backend; a headless build compiles another (see HEADLESS in platform.odin).
when !HEADLESS {
	// The appearance as of init or the last change the host window heard of.
	system_appearance :: proc(p: ^Platform) -> Appearance {
		return p.appearance
	}

	@(require_results)
	window_set_dark :: proc(p: ^Platform, id: input.Window_Id, dark: bool) -> Error {
		window := find_window(p, id)
		if window == nil {return .Invalid_Window}
		hr := frame_dark_set(window.hwnd, dark)
		// Windows before 10 20H1 has no such attribute; its frame stays light, as in window_create.
		if u32(hr) == w.E_INVALIDARG {
			log.warnf("DwmSetWindowAttribute(dark) failed: HRESULT %x; the frame stays light", u32(hr))
			return .None
		}
		if hr < 0 {
			log.errorf("DwmSetWindowAttribute(dark) failed: HRESULT %x", u32(hr))
			return .Os
		}
		// DWM repaints a shown caption in its new mode only once the frame is recalculated.
		flags := u32(w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOZORDER | w.SWP_NOACTIVATE | w.SWP_FRAMECHANGED)
		if !os_ok(w.SetWindowPos(window.hwnd, nil, 0, 0, 0, 0, flags), "SetWindowPos(dark)") {return .Os}
		return .None
	}

	@(private)
	DWMWA_SYSTEMBACKDROP_TYPE :: u32(38)
	@(private)
	DWMSBT_NONE :: i32(1)
	@(private)
	DWMSBT_MAINWINDOW :: i32(2)
	@(private)
	DWMSBT_TRANSIENTWINDOW :: i32(3)
	@(private)
	DWMSBT_TABBEDWINDOW :: i32(4)

	// Asks Windows for a system-drawn translucent backdrop behind the window's client area.
	// `applied` is true when a non-None backdrop was accepted by DWM; on Windows before 11 22H2
	// (E_INVALIDARG), `applied` is false with no error so the app can fall back to opaque drawing.
	@(require_results)
	window_set_backdrop :: proc(
		p: ^Platform,
		id: input.Window_Id,
		backdrop: Window_Backdrop,
	) -> (
		applied: bool,
		err: Error,
	) {
		window := find_window(p, id)
		if window == nil {return false, .Invalid_Window}
		if window.backdrop == backdrop && (backdrop == .None || window.backdrop_applied) {
			return window.backdrop_applied, .None
		}
		hr := frame_backdrop_set(window.hwnd, backdrop)
		if u32(hr) == w.E_INVALIDARG {
			if backdrop != .None {
				log.warnf(
					"DwmSetWindowAttribute(backdrop) failed: HRESULT %x; staying opaque",
					u32(hr),
				)
			}
			was_applied := window.backdrop_applied
			window.backdrop, window.backdrop_applied = backdrop, false
			if was_applied {
				_ = frame_margins_apply(window)
			}
			return false, .None
		}
		if hr < 0 {
			log.errorf("DwmSetWindowAttribute(backdrop) failed: HRESULT %x", u32(hr))
			return window.backdrop_applied, .Os
		}
		window.backdrop = backdrop
		window.backdrop_applied = backdrop != .None
		if margins_hr := frame_margins_apply(window); margins_hr < 0 {
			log.errorf("DwmExtendFrameIntoClientArea(backdrop) failed: HRESULT %x", u32(margins_hr))
			return window.backdrop_applied, .Os
		}
		flags := u32(w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOZORDER | w.SWP_NOACTIVATE | w.SWP_FRAMECHANGED)
		if !os_ok(w.SetWindowPos(window.hwnd, nil, 0, 0, 0, 0, flags), "SetWindowPos(backdrop)") {
			return window.backdrop_applied, .Os
		}
		// DWM only punches through to the system backdrop where the GDI redirection surface is
		// 0x00000000 (BLACK_BRUSH); repaint it immediately so live switches do not sit over white.
		if window.backdrop_applied {
			_ = w.InvalidateRect(window.hwnd, nil, true)
			_ = w.UpdateWindow(window.hwnd)
		}
		return window.backdrop_applied, .None
	}

	@(private)
	frame_backdrop_set :: proc(hwnd: w.HWND, backdrop: Window_Backdrop) -> w.HRESULT {
		value: i32
		switch backdrop {
		case .None:
			value = DWMSBT_NONE
		case .Mica:
			value = DWMSBT_MAINWINDOW
		case .Mica_Alt:
			value = DWMSBT_TABBEDWINDOW
		case .Acrylic:
			value = DWMSBT_TRANSIENTWINDOW
		}
		return w.DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, &value, size_of(value))
	}

	// Extends the DWM glass frame into the client area: the whole client when a system backdrop is
	// active, the title bar band for tabbed windows, or none otherwise.
	@(private)
	frame_margins_apply :: proc(window: ^Window) -> w.HRESULT {
		margins: w.MARGINS
		if window.backdrop_applied {
			margins = {-1, -1, -1, -1}
		} else if window.tabbed_title_bar {
			dpi := max(w.GetDpiForWindow(window.hwnd), 96)
			margins.cyTopHeight = i32(TITLE_BAR_HEIGHT * dpi / 96)
		}
		return w.DwmExtendFrameIntoClientArea(window.hwnd, &margins)
	}

	@(private)
	frame_dark_set :: proc(hwnd: w.HWND, dark: bool) -> w.HRESULT {
		value := w.BOOL(dark)
		return w.DwmSetWindowAttribute(
			hwnd,
			u32(w.DWMWINDOWATTRIBUTE.DWMWA_USE_IMMERSIVE_DARK_MODE),
			&value,
			size_of(value),
		)
	}

	// Whether a WM_SETTINGCHANGE can concern the appearance: Windows names a light or dark or accent
	// change "ImmersiveColorSet", and a high contrast change by its SPI.
	@(private)
	appearance_setting :: proc(wp: w.WPARAM, lp: w.LPARAM) -> bool {
		if wp == w.SPI_SETHIGHCONTRAST {return true}
		if lp == 0 {return false}
		name := ([^]u16)(rawptr(uintptr(lp)))
		expected :: "ImmersiveColorSet"
		for c, i in expected {
			if name[i] != u16(c) {return false}
		}
		return name[len(expected)] == 0
	}

	// Reads the appearance again and reports it only when it differs from the last one read.
	@(private)
	appearance_refresh :: proc(p: ^Platform) {
		next := appearance_read()
		if next == p.appearance {return}
		p.appearance = next
		enqueue(p, Appearance_Event{next})
	}

	// A setting that cannot be read keeps its default: light apps, no high contrast, no accent.
	@(private)
	appearance_read :: proc() -> Appearance {
		appearance: Appearance
		personalize: cstring16 = w.L("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize")
		// Windows writes no AppsUseLightTheme until the user first picks a mode, and apps are then light.
		if light, found := registry_dword(personalize, w.L("AppsUseLightTheme")); found {
			appearance.dark = light == 0
		}
		// AccentColor holds 0xAABBGGRR.
		dwm: cstring16 = w.L("Software\\Microsoft\\Windows\\DWM")
		if accent, found := registry_dword(dwm, w.L("AccentColor")); found {
			appearance.accent = [3]u8{u8(accent), u8(accent >> 8), u8(accent >> 16)}
		}
		contrast := HIGHCONTRASTW {
			cbSize = size_of(HIGHCONTRASTW),
		}
		if w.SystemParametersInfoW(w.SPI_GETHIGHCONTRAST, size_of(contrast), &contrast, 0) {
			appearance.high_contrast = contrast.dwFlags & HCF_HIGHCONTRASTON != 0
		} else {
			log.errorf("SystemParametersInfoW(SPI_GETHIGHCONTRAST) failed: %d", w.GetLastError())
		}
		return appearance
	}

	// A DWORD under HKEY_CURRENT_USER; a missing key or value is not found, without a log.
	@(private)
	registry_dword :: proc(key, value: cstring16) -> (u32, bool) {
		data: w.DWORD
		size := w.DWORD(size_of(data))
		status := w.RegGetValueW(w.HKEY_CURRENT_USER, key, value, w.RRF_RT_REG_DWORD, nil, &data, &size)
		if status == 0 {return data, true}
		if w.DWORD(status) != w.ERROR_FILE_NOT_FOUND {
			log.errorf("RegGetValueW(%v) failed: %d", value, status)
		}
		return 0, false
	}
}

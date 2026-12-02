package host

import "cosmos:input"
import "cosmos:platform"
import "cosmos:render"

// Default upper bound on the decoded wallpaper texture's longest edge, in pixels.
WALLPAPER_MAX_EDGE :: i32(2560)

// Holds a window's desktop wallpaper on the GPU, aligned to the window's screen coordinates so apps
// can draw frosted wallpaper glass (Clipmos Desktop/Adaptive styles, AIODev) without keeping a CPU
// copy of the image. Reloads automatically when the window moves to another monitor, the texture is
// evicted after sitting unused, or the caller calls wallpaper_invalidate (on Wallpaper_Event or device
// loss).
Wallpaper_Backdrop :: struct {
	key:        u64,
	max_edge:   i32,
	width:      int,
	height:     int,
	bounds:     platform.Screen_Rect,
	position:   platform.Wallpaper_Position,
	background: render.Color,
	monitor:    platform.Screen_Rect,
	loaded:     bool,
	has_image:  bool,
}

// Initializes `b` to upload under `image_key` (must not set render.IMAGE_KEY_RENDERED or
// render.IMAGE_KEY_TARGET).
wallpaper_init :: proc(b: ^Wallpaper_Backdrop, image_key: u64, max_edge := WALLPAPER_MAX_EDGE) {
	b^ = {
		key      = image_key,
		max_edge = max_edge,
	}
}

// Marks the cached wallpaper stale so the next wallpaper_sync reads it again (e.g. after
// platform.Wallpaper_Event or graphics device loss).
wallpaper_invalidate :: proc(b: ^Wallpaper_Backdrop) {
	b.loaded = false
	b.has_image = false
}

// Ensures the desktop wallpaper behind `window`'s current monitor is uploaded to `device`. Returns
// true when an image texture is ready under `b.key`; false when the desktop uses only a solid color
// (in `b.background`) or the wallpaper could not be read.
wallpaper_sync :: proc(
	b: ^Wallpaper_Backdrop,
	desktop: ^platform.Platform,
	window: input.Window_Id,
	device: ^render.Device,
) -> bool {
	if device == nil || window == 0 || b.key == 0 {return false}
	mon, mon_err := platform.window_monitor_rect(desktop, window)
	if mon_err != .None {return b.has_image}
	if b.loaded && mon == b.monitor && (!b.has_image || render.image_known(device, b.key)) {
		return b.has_image
	}
	wp, wp_err := platform.window_wallpaper(desktop, window, b.max_edge, context.temp_allocator)
	if wp_err != .None {return b.has_image}
	defer platform.wallpaper_destroy(&wp, context.temp_allocator)
	b.monitor = mon
	b.bounds = wp.bounds
	b.position = wp.position
	b.background = {
		f32(wp.background[0]) / 255,
		f32(wp.background[1]) / 255,
		f32(wp.background[2]) / 255,
		1,
	}
	b.loaded = true
	if len(wp.pixels) > 0 && wp.width > 0 && wp.height > 0 {
		render.image_upload(device, b.key, int(wp.width), int(wp.height), wp.pixels)
		b.width = int(wp.width)
		b.height = int(wp.height)
		b.has_image = render.image_known(device, b.key)
	} else {
		b.width, b.height, b.has_image = 0, 0, false
	}
	return b.has_image
}

// Computes where the wallpaper image draws inside the window's client area (in client pixels) and
// which UV sub-rectangle of the wallpaper texture maps to it, aligned 1:1 to `client_screen`.
wallpaper_crop :: proc(
	b: Wallpaper_Backdrop,
	client_screen: platform.Screen_Rect,
) -> (
	dst: render.Rect,
	uv: render.Rect,
	ok: bool,
) {
	cw := f32(client_screen.right - client_screen.left)
	ch := f32(client_screen.bottom - client_screen.top)
	if !b.has_image || b.width <= 0 || b.height <= 0 || cw <= 0 || ch <= 0 {return}
	bw := f32(b.bounds.right - b.bounds.left)
	bh := f32(b.bounds.bottom - b.bounds.top)
	if bw <= 0 || bh <= 0 {return}

	iw, ih := f32(b.width), f32(b.height)
	wx, wy, ww, wh: f32
	clip_to_image := false
	switch b.position {
	case .Fill, .Span, .Tile:
		scale := max(bw / iw, bh / ih)
		ww, wh = iw * scale, ih * scale
		wx = f32(b.bounds.left) + (bw - ww) * 0.5
		wy = f32(b.bounds.top) + (bh - wh) * 0.5
	case .Stretch:
		wx, wy, ww, wh = f32(b.bounds.left), f32(b.bounds.top), bw, bh
	case .Fit:
		scale := min(bw / iw, bh / ih)
		ww, wh = iw * scale, ih * scale
		wx = f32(b.bounds.left) + (bw - ww) * 0.5
		wy = f32(b.bounds.top) + (bh - wh) * 0.5
		clip_to_image = true
	case .Center:
		ww, wh = iw, ih
		wx = f32(b.bounds.left) + (bw - ww) * 0.5
		wy = f32(b.bounds.top) + (bh - wh) * 0.5
		clip_to_image = true
	}
	if ww <= 0 || wh <= 0 {return}

	if clip_to_image {
		sl := max(f32(client_screen.left), wx)
		st := max(f32(client_screen.top), wy)
		sr := min(f32(client_screen.right), wx + ww)
		sb := min(f32(client_screen.bottom), wy + wh)
		if sr <= sl || sb <= st {return}
		dst = {sl - f32(client_screen.left), st - f32(client_screen.top), sr - sl, sb - st}
		uv = {(sl - wx) / ww, (st - wy) / wh, (sr - sl) / ww, (sb - st) / wh}
		return dst, uv, true
	}
	dst = {0, 0, cw, ch}
	uv = {
		(f32(client_screen.left) - wx) / ww,
		(f32(client_screen.top) - wy) / wh,
		cw / ww,
		ch / wh,
	}
	return dst, uv, true
}

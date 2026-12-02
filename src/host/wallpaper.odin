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
// loss). When a live wallpaper app draws the desktop, the wallpaper is a snapshot of its current frame
// (`live`), taken again whenever the backdrop is invalidated and read by the next sync.
Wallpaper_Backdrop :: struct {
	key:           u64,
	blur_key:      u64,
	max_edge:      i32,
	width:         int,
	height:        int,
	bounds:        platform.Screen_Rect,
	position:      platform.Wallpaper_Position,
	background:    render.Color,
	monitor:       platform.Screen_Rect,
	loaded:        bool,
	has_image:     bool,
	live:          bool,
	blur_ready:    bool,
	blur_sigma:    f32,
	blur_saturate: f32,
}

// Initializes `b` to upload under `image_key` (must not set render.IMAGE_KEY_RENDERED or
// render.IMAGE_KEY_TARGET). A pre-blurred cache texture, when used by wallpaper_blurred, lives under
// `image_key | render.IMAGE_KEY_RENDERED`.
wallpaper_init :: proc(b: ^Wallpaper_Backdrop, image_key: u64, max_edge := WALLPAPER_MAX_EDGE) {
	b^ = {
		key      = image_key,
		blur_key = image_key | render.IMAGE_KEY_RENDERED,
		max_edge = max_edge,
	}
}

// Marks the cached wallpaper stale so the next wallpaper_sync or wallpaper_blurred reads it again
// (e.g. after platform.Wallpaper_Event or graphics device loss).
wallpaper_invalidate :: proc(b: ^Wallpaper_Backdrop) {
	b.loaded = false
	b.has_image = false
	b.blur_ready = false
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
	b.live = wp.live
	b.background = {
		f32(wp.background[0]) / 255,
		f32(wp.background[1]) / 255,
		f32(wp.background[2]) / 255,
		1,
	}
	b.loaded = true
	b.blur_ready = false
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

// Ensures the desktop wallpaper behind `window` is ready on `device` with a cached GPU Gaussian blur
// of `sigma` physical pixels and saturation boost `saturate`, returning the texture key to draw.
// Caching the full blurred wallpaper turns per-frame window dragging into a single textured quad and
// avoids clamping the blur against the window's edges.
wallpaper_blurred :: proc(
	b: ^Wallpaper_Backdrop,
	desktop: ^platform.Platform,
	window: input.Window_Id,
	device: ^render.Device,
	sigma: f32,
	saturate: f32,
) -> (
	key: u64,
	ok: bool,
) {
	if device == nil || window == 0 || b.key == 0 {return 0, false}
	if sigma < 1 {
		if !wallpaper_sync(b, desktop, window, device) {return 0, false}
		return b.key, true
	}
	mon, mon_err := platform.window_monitor_rect(desktop, window)
	if mon_err == .None &&
	   b.loaded &&
	   mon == b.monitor &&
	   b.has_image &&
	   b.blur_ready &&
	   b.blur_sigma == sigma &&
	   b.blur_saturate == saturate &&
	   render.image_known(device, b.blur_key) {
		return b.blur_key, true
	}
	if !wallpaper_sync(b, desktop, window, device) {
		b.blur_ready = false
		return 0, false
	}
	_, _, ww, _, _, valid := wallpaper_placement(b^)
	if !valid {return b.key, true}
	sigma_tex := sigma * (f32(b.width) / max(ww, 1))
	tw, th := b.width, b.height
	pass_sigma := sigma_tex
	// A Gaussian of sigma >= 4 texels has negligible energy above half-Nyquist, so blurring at half
	// resolution is visually indistinguishable while cutting GPU cost 8x and VRAM 4x.
	if sigma_tex >= 4 && tw >= 2 && th >= 2 {
		tw = max(tw / 2, 1)
		th = max(th / 2, 1)
		pass_sigma = sigma_tex * 0.5
	}
	pass_sigma = clamp(pass_sigma, 0.5, render.BACKDROP_BLUR_MAX)
	list := render.draw_list_init(context.temp_allocator)
	defer render.draw_list_destroy(&list)
	full := render.Rect{0, 0, f32(tw), f32(th)}
	if render.push_layer(&list, full) != .None {return b.key, true}
	if render.push_image(&list, {rect = full, uv = {0, 0, 1, 1}, key = b.key}) != .None {
		return b.key, true
	}
	if render.push_backdrop_blur(&list, full, pass_sigma, 0, saturate) != .None {return b.key, true}
	if render.image_render(device, b.blur_key, tw, th, &list) != .None {return b.key, true}
	b.blur_ready = true
	b.blur_sigma = sigma
	b.blur_saturate = saturate
	return b.blur_key, true
}

@(private = "file")
wallpaper_placement :: proc(
	b: Wallpaper_Backdrop,
) -> (
	wx, wy, ww, wh: f32,
	clip_to_image: bool,
	ok: bool,
) {
	if !b.has_image || b.width <= 0 || b.height <= 0 {return}
	bw := f32(b.bounds.right - b.bounds.left)
	bh := f32(b.bounds.bottom - b.bounds.top)
	if bw <= 0 || bh <= 0 {return}
	iw, ih := f32(b.width), f32(b.height)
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
	return wx, wy, ww, wh, clip_to_image, ww > 0 && wh > 0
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
	if cw <= 0 || ch <= 0 {return}
	wx, wy, ww, wh, clip_to_image, valid := wallpaper_placement(b)
	if !valid {return}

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

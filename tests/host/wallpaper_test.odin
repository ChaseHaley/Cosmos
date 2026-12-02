package host_test

import "core:math"
import "core:testing"
import "cosmos:host"
import "cosmos:platform"
import "cosmos:render"

@(private = "file")
expect_near :: proc(t: ^testing.T, got, want: f32) {
	testing.expectf(t, math.abs(got - want) < 0.0005, "got %f, want %f", got, want)
}

@(test)
wallpaper_crop_aligns_window_to_monitor :: proc(t: ^testing.T) {
	// 1920x1080 Fill wallpaper on a 1920x1080 monitor; window sits at (480, 270) size 960x540.
	b := host.Wallpaper_Backdrop {
		width     = 1920,
		height    = 1080,
		bounds    = {0, 0, 1920, 1080},
		position  = .Fill,
		has_image = true,
	}
	dst, uv, ok := host.wallpaper_crop(b, {480, 270, 1440, 810})
	if !testing.expect(t, ok) {return}
	expect_near(t, dst.x, 0)
	expect_near(t, dst.y, 0)
	expect_near(t, dst.width, 960)
	expect_near(t, dst.height, 540)
	expect_near(t, uv.x, 0.25)
	expect_near(t, uv.y, 0.25)
	expect_near(t, uv.width, 0.5)
	expect_near(t, uv.height, 0.5)

	// Fit mode letterboxes a wide 2000x500 image centered inside a 1000x1000 monitor:
	// scaled image occupies y = 375..625.
	fit := host.Wallpaper_Backdrop {
		width     = 2000,
		height    = 500,
		bounds    = {0, 0, 1000, 1000},
		position  = .Fit,
		has_image = true,
	}
	dst, uv, ok = host.wallpaper_crop(fit, {0, 0, 1000, 1000})
	if !testing.expect(t, ok) {return}
	expect_near(t, dst.x, 0)
	expect_near(t, dst.y, 375)
	expect_near(t, dst.width, 1000)
	expect_near(t, dst.height, 250)
	expect_near(t, uv.x, 0)
	expect_near(t, uv.y, 0)
	expect_near(t, uv.width, 1)
	expect_near(t, uv.height, 1)
}

@(test)
wallpaper_blurred_caches_gpu_texture :: proc(t: ^testing.T) {
	desktop: platform.Platform
	if !testing.expect_value(
		t,
		platform.init(&desktop, "Cosmos.Test.WallpaperBlur"),
		platform.Init_Result.Primary,
	) {return}
	defer testing.expect_value(t, platform.destroy(&desktop), platform.Error.None)
	win_id, win_err := platform.window_create(&desktop, {width = 64, height = 64, hidden = true})
	if !testing.expect_value(t, win_err, platform.Error.None) {return}
	mon, mon_err := platform.window_monitor_rect(&desktop, win_id)
	if !testing.expect_value(t, mon_err, platform.Error.None) {return}

	device, dev_err := render.device_create(.Warp)
	if !testing.expect_value(t, dev_err, render.Error.None) {return}
	defer render.device_destroy(device)

	key := u64(0x0057_414c_0000_0099)
	b: host.Wallpaper_Backdrop
	host.wallpaper_init(&b, key)
	pixels: [16 * 16 * 4]u8
	for i := 0; i < len(pixels); i += 4 {
		pixels[i + 0] = 80
		pixels[i + 1] = 140
		pixels[i + 2] = 200
		pixels[i + 3] = 255
	}
	render.image_upload(device, key, 16, 16, pixels[:])
	b.loaded = true
	b.has_image = true
	b.width = 16
	b.height = 16
	b.monitor = mon
	b.bounds = {0, 0, 16, 16}
	b.position = .Fill

	raw_key, raw_ok := host.wallpaper_blurred(&b, &desktop, win_id, device, 0, 0.5)
	testing.expect(t, raw_ok)
	testing.expect_value(t, raw_key, key)
	testing.expect(t, !b.blur_ready)

	blur_key, blur_ok := host.wallpaper_blurred(&b, &desktop, win_id, device, 2, 0.5)
	testing.expect(t, blur_ok)
	testing.expect_value(t, blur_key, key | render.IMAGE_KEY_RENDERED)
	testing.expect(t, b.blur_ready)
	testing.expect(t, render.image_known(device, blur_key))

	// A second call with matching parameters hits the cache directly.
	cached_key, cached_ok := host.wallpaper_blurred(&b, &desktop, win_id, device, 2, 0.5)
	testing.expect(t, cached_ok)
	testing.expect_value(t, cached_key, blur_key)

	host.wallpaper_invalidate(&b)
	testing.expect(t, !b.loaded && !b.has_image && !b.blur_ready)
}

package host_test

import "core:math"
import "core:testing"
import "cosmos:host"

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

package ui_test

import "core:testing"
import "cosmos:render"
import "cosmos:ui"

@(test)
panel_draw_stacks_shadow_border_and_surface :: proc(t: ^testing.T) {
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	if render.push_layer(&list, {0, 0, 100, 100}) != .None {
		testing.fail_now(t, "layer push failed")
	}
	frame := ui.Panel {
		rect     = {10, 10, 50, 20},
		radius   = 4,
		scale    = 1,
		shadow_y = 6,
		softness = 16,
		border   = .Expanded,
	}
	testing.expect_value(t, ui.panel_draw(&list, frame, {}), render.Error.None)
	testing.expect_value(t, len(list.rects), 3)
	testing.expect_value(t, list.rects[0].rect.y, 16)
	testing.expect_value(t, list.rects[0].softness, 16)
	testing.expect_value(t, list.rects[1].rect.x, 9)
	testing.expect_value(t, list.rects[1].radius, 5)
	testing.expect_value(t, list.rects[2].rect, render.Rect{10, 10, 50, 20})
}

@(test)
panel_border_styles_draw_what_they_name :: proc(t: ^testing.T) {
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	if render.push_layer(&list, {0, 0, 100, 100}) != .None {
		testing.fail_now(t, "layer push failed")
	}
	frame := ui.Panel{rect = {10, 10, 50, 20}, radius = 4, scale = 2, border = .Stroked}
	testing.expect_value(t, ui.panel_draw(&list, frame, {}), render.Error.None)
	testing.expect_value(t, len(list.rects), 3)
	testing.expect_value(t, list.rects[2].stroke, 2)
	frame.border = .None
	clear(&list.rects)
	testing.expect_value(t, ui.panel_draw(&list, frame, {}), render.Error.None)
	testing.expect_value(t, len(list.rects), 2)
}

@(test)
panel_draw_glass_blurs_under_the_surface :: proc(t: ^testing.T) {
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	if render.push_layer(&list, {0, 0, 100, 100}) != .None {
		testing.fail_now(t, "layer push failed")
	}
	frame := ui.Panel {
		rect     = {10, 10, 50, 20},
		radius   = 4,
		scale    = 2,
		shadow_y = 6,
		softness = 16,
		border   = .Stroked,
	}
	theme := ui.Theme{glass_blur = 6, glass_saturate = 0.5}
	testing.expect_value(t, ui.panel_draw(&list, frame, theme), render.Error.None)
	testing.expect_value(t, len(list.layers), 3)
	blur := list.layers[1]
	testing.expect_value(t, blur.clip, render.Rect{10, 10, 50, 20})
	testing.expect_value(t, blur.radius, 4)
	testing.expect_value(t, blur.blur, 12)
	testing.expect_value(t, blur.saturate, 0.5)
	testing.expect_value(t, blur.rect_count, 2)
	testing.expect_value(t, list.rects[blur.rect_start].rect, render.Rect{10, 10, 50, 20})
	resumed := list.layers[2]
	testing.expect_value(t, resumed.clip, render.Rect{0, 0, 100, 100})
	testing.expect_value(t, resumed.radius, 0)
}

@(test)
panel_draw_without_glass_keeps_the_caller_layer :: proc(t: ^testing.T) {
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	if render.push_layer(&list, {0, 0, 100, 100}) != .None {
		testing.fail_now(t, "layer push failed")
	}
	frame := ui.Panel{rect = {10, 10, 50, 20}, radius = 4, scale = 1, border = .Stroked}
	testing.expect_value(t, ui.panel_draw(&list, frame, {}), render.Error.None)
	testing.expect_value(t, len(list.layers), 1)
	testing.expect_value(t, list.layers[0].rect_count, 3)
	testing.expect_value(t, list.layers[0].blur, 0)
}

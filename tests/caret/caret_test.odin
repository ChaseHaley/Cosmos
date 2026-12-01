package caret_test

import "cosmos:caret"
import "cosmos:render"
import "core:testing"
import "core:time"

@(private)
overlaps :: proc(a, b: render.Rect) -> bool {
	return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
}

// A cursor that jumps column 40, then 10, then 30 on successive lines, faster than the trail settles:
// the trail runs through column 10 on the way, not straight from its old end to column 30.
@(test)
trail_follows_the_path_the_cursor_took :: proc(t: ^testing.T) {
	a := render.Rect{400, 0, 10, 20}
	b := render.Rect{100, 20, 10, 20}
	c := render.Rect{300, 40, 10, 20}
	e := caret.Effects{preset = .Trail, duration = 1, strength = 1}
	m := caret.Motion{effects = e, target = a, head = a, tail = a, drawn_head = a, drawn_tail = a}
	caret.motion_retarget(&m, b)
	caret.motion_place(&m, 0.5)
	caret.motion_drawn(&m)
	caret.motion_retarget(&m, c)
	caret.motion_place(&m, 0.5)
	corners := caret.motion_corners(&m)
	testing.expect_value(t, len(corners), 1)
	if len(corners) == 1 {testing.expect_value(t, corners[0], b)}
	// Straight toward column 30 the tail would stay right of it; along the path it swings left.
	testing.expect(t, m.tail.x < c.x)

	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	_ = render.push_layer(&list, {0, 0, 500, 100})
	caret.body_draw(&list, m.tail, corners, m.head, e, {1, 1, 1, 1}, 0.5)
	testing.expect_value(t, list.error, render.Error.None)
	through_b := false
	for r in list.rects {through_b ||= overlaps(r.rect, b)}
	testing.expect(t, through_b)

	// Once the tail passes column 10 it drops that corner and closes in on the cursor.
	caret.motion_place(&m, 0.9)
	testing.expect_value(t, len(caret.motion_corners(&m)), 0)
	testing.expect(t, m.tail.x > b.x && m.tail.x < c.x)
}

// A shape fills the part of its cell it names; a bar and an underline are as thick as two strokes, and a
// smear or trail stretches those parts, not the whole cell.
@(test)
shapes_fill_the_part_of_the_cell_they_name :: proc(t: ^testing.T) {
	cell := render.Rect{10, 20, 9, 19}
	testing.expect_value(t, caret.shape_box(.Block, 1, cell), cell)
	testing.expect_value(t, caret.shape_box(.Bar, 1, cell), render.Rect{10, 20, 2, 19})
	testing.expect_value(t, caret.shape_box(.Underline, 2, cell), render.Rect{10, 35, 9, 4})

	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	_ = render.push_layer(&list, {0, 0, 100, 100})
	caret.shape_draw(&list, .Bar, 1, cell, {1, 0, 0, 1})
	testing.expect_value(t, len(list.rects), 1)
	testing.expect_value(t, list.rects[0].rect, render.Rect{10, 20, 2, 19})
	// Hollow is an outline of four strokes, whatever the shape.
	caret.shape_draw(&list, .Bar, 1, cell, {1, 0, 0, 1}, hollow = true)
	testing.expect_value(t, len(list.rects), 5)
}

// A cursor that goes to another surface turns into that surface's colour and shape on the way.
@(test)
a_travelling_cursor_turns_its_colour_and_shape :: proc(t: ^testing.T) {
	testing.expect_value(t, caret.smooth(0), f32(0))
	testing.expect_value(t, caret.smooth(1), f32(1))
	testing.expect_value(t, caret.smooth(0.5), f32(0.5))
	testing.expect_value(t, caret.smooth(-3), f32(0))
	red, blue := render.Color{1, 0, 0, 1}, render.Color{0, 0, 1, 1}
	testing.expect_value(t, caret.mix_colors(red, blue, 0), red)
	testing.expect_value(t, caret.mix_colors(red, blue, 1), blue)
	testing.expect_value(t, caret.mix_colors(red, blue, 0.5), render.Color{0.5, 0, 0.5, 1})
	block := caret.shape_box(.Block, 1, {0, 0, 9, 19})
	bar := caret.shape_box(.Bar, 1, {0, 0, 9, 19})
	testing.expect_value(t, caret.mix_rects(block, bar, 1), bar)
	testing.expect_value(t, caret.mix_rects(block, bar, 0.5), render.Rect{0, 0, 5.5, 19})
}

@(private)
count_fill :: proc(list: ^render.Draw_List, fill: u32) -> (n: int) {
	for r in list.rects {if r.fill & 255 == fill {n += 1}}
	return
}

@(private)
paint_of :: proc(color: render.Color, trail := [3]render.Color{}) -> caret.Paint {
	return {shape = .Block, stroke = 1, color = color, trail = trail}
}

// A comet's tail is a smooth band through the corner the cursor turned at, in the trail colour, and it
// lingers after the head lands. At no strength there is no tail, and the cursor only glides.
@(test)
a_comet_band_follows_the_path_and_lingers_after_landing :: proc(t: ^testing.T) {
	a, b, c := render.Rect{400, 0, 10, 20}, render.Rect{100, 200, 10, 20}, render.Rect{300, 400, 10, 20}
	e := caret.Effects{preset = .Comet, duration = 100 * time.Millisecond, strength = 1, movement = true}
	m := caret.Motion{effects = e, target = a, head = a, tail = a, drawn_head = a, drawn_tail = a}
	caret.motion_retarget(&m, b)
	caret.motion_place(&m, 0.2)
	testing.expect_value(t, m.head, b)
	caret.motion_drawn(&m)
	caret.motion_retarget(&m, c)
	travel, length := caret.motion_timing(&m)
	testing.expect_value(t, travel, 100 * time.Millisecond)
	testing.expect(t, length > travel)
	// The head has landed, but the tail has not caught up: a band runs behind it.
	caret.motion_place(&m, f32(travel) / f32(length) + 0.01)
	testing.expect_value(t, m.head, c)
	testing.expect(t, m.tail != c)
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	_ = render.push_layer(&list, {0, 0, 500, 500})
	caret.motion_body_draw(&list, &m, paint_of({1, 0, 0, 1}, {{0, 1, 0, 1}, {}, {}}))
	testing.expect_value(t, list.error, render.Error.None)
	// A wide band and its core.
	testing.expect_value(t, count_fill(&list, render.RECT_FILL_RIBBON), 2)
	through_b := false
	for r in list.rects {
		if r.fill != render.RECT_FILL_RIBBON_POINT {continue}
		// The trail colour or its whiter core, never the cursor's red alone.
		testing.expect(t, r.color.g > 0)
		through_b ||= abs(r.rect.x - 105) < 1 && abs(r.rect.y - 210) < 1
	}
	testing.expect(t, through_b)

	none := caret.Effects{preset = .Comet, duration = 100 * time.Millisecond, movement = true}
	glide := caret.Motion{effects = none, target = a, head = a, tail = a, drawn_head = a, drawn_tail = a}
	caret.motion_retarget(&glide, c)
	_, length = caret.motion_timing(&glide)
	testing.expect_value(t, length, 100 * time.Millisecond)
	caret.motion_place(&glide, 0.5)
	// The head lands on whole pixels; the tail, with no lag, is where the head would be.
	testing.expect(t, abs(glide.tail.x - glide.head.x) <= 0.5 && abs(glide.tail.y - glide.head.y) <= 0.5)
}

// Shedding again at the same pose, as a frame built twice does, sheds no more dust. Dust outlives the
// head's move, and a long move never sheds more than the ring holds.
@(test)
stardust_sheds_once_per_pose_and_outlives_the_move :: proc(t: ^testing.T) {
	a, b := render.Rect{0, 0, 10, 20}, render.Rect{1000, 0, 10, 20}
	e := caret.Effects{preset = .Stardust, duration = 100 * time.Millisecond, strength = 1, movement = true}
	m := caret.Motion{effects = e, target = a, head = a, tail = a, drawn_head = a, drawn_tail = a}
	ring: caret.Dust_Ring
	m.now = time.tick_now()
	caret.motion_retarget(&m, b)
	caret.motion_place(&m, 0.05)
	caret.dust_shed(&ring, &m)
	shed := ring.serial
	testing.expect(t, shed > 0)
	caret.motion_place(&m, 0.05)
	caret.dust_shed(&ring, &m)
	testing.expect_value(t, ring.serial, shed)
	travel, length := caret.motion_timing(&m)
	caret.motion_place(&m, f32(travel) / f32(length))
	caret.dust_shed(&ring, &m)
	testing.expect(t, int(ring.serial) <= caret.DUST_MAX)
	for grain in ring.grains[:min(int(ring.serial), caret.DUST_MAX)] {
		testing.expect(t, grain.at.x >= -10 && grain.at.x <= 1020 && grain.at.y >= -10 && grain.at.y <= 30)
		testing.expect(t, grain.life > 0 && grain.life <= f32(time.duration_seconds(length - travel)) + 0.001)
	}
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	_ = render.push_layer(&list, {0, 0, 1100, 100})
	m.now = time.tick_add(m.now, 50 * time.Millisecond)
	caret.motion_body_draw(&list, &m, paint_of({1, 1, 1, 1}), &ring)
	testing.expect(t, len(list.rects) > 0)
	render.draw_list_reset(&list)
	_ = render.push_layer(&list, {0, 0, 1100, 100})
	m.now = time.tick_add(m.now, length)
	caret.motion_body_draw(&list, &m, paint_of({1, 1, 1, 1}), &ring)
	testing.expect_value(t, len(list.rects), 0)
}

// A Slingshot's long move bows off the straight line and a short one does not. One sent elsewhere
// mid-flight goes on in the heading it had, its tail keeping to the curve it was on; once a curve has
// settled, the next move leaves nothing of it behind.
@(test)
a_slingshot_curves_long_moves_and_keeps_its_heading :: proc(t: ^testing.T) {
	a, b := render.Rect{0, 100, 10, 20}, render.Rect{400, 100, 10, 20}
	e := caret.Effects{preset = .Slingshot, duration = 100 * time.Millisecond, strength = 1, movement = true}
	m := caret.Motion{effects = e, target = a, head = a, tail = a, drawn_head = a, drawn_tail = a}
	caret.motion_retarget(&m, b)
	testing.expect(t, m.curved)
	travel, length := caret.motion_timing(&m)
	testing.expect_value(t, travel, 160 * time.Millisecond)
	caret.motion_place(&m, 0.3 * f32(travel) / f32(length))
	// Going right, it bows up, off the line from a to b.
	testing.expect(t, m.head.y < 80)
	caret.motion_drawn(&m)
	was := m.head
	caret.motion_retarget(&m, {was.x, 400, 10, 20})
	testing.expect(t, m.curved)
	// The curve's points the head had passed are corners now.
	testing.expect(t, m.corner_count > 1)
	// It was heading right, so it does not turn straight down.
	caret.motion_place(&m, 0.05)
	testing.expect(t, m.head.x > was.x)
	m.active = false
	caret.motion_place(&m, 1)
	caret.motion_drawn(&m)
	caret.motion_retarget(&m, a)
	testing.expect_value(t, m.corner_count, 0)
	testing.expect_value(t, m.tail_from, m.head_from)

	short := caret.Motion{effects = e, target = a, head = a, tail = a, drawn_head = a, drawn_tail = a}
	caret.motion_retarget(&short, {20, 100, 10, 20})
	testing.expect(t, !short.curved)
	caret.motion_place(&short, 0.2)
	testing.expect_value(t, short.head.y, f32(100))
}

// A Teleport's long move does not travel: the head is nowhere until it forms at the target, while a beam
// crosses. Sent on before its head forms, the next jump's beam is lit at once and goes through the place
// it was jumping to. A short move glides. Teleport moves even at no strength.
@(test)
a_teleport_jumps_long_moves_and_glides_short_ones :: proc(t: ^testing.T) {
	a, b, c := render.Rect{0, 0, 10, 20}, render.Rect{300, 200, 10, 20}, render.Rect{0, 380, 10, 20}
	e := caret.Effects{preset = .Teleport, duration = 100 * time.Millisecond, movement = true}
	testing.expect(t, caret.effects_active(e))
	m := caret.Motion{effects = e, target = a, head = a, tail = a, drawn_head = a, drawn_tail = a}
	caret.motion_retarget(&m, b)
	testing.expect(t, m.jump)
	caret.motion_place(&m, 0.3)
	testing.expect_value(t, m.head.width * m.head.height, f32(0))
	testing.expect_value(t, m.head.x, f32(305))
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	_ = render.push_layer(&list, {0, 0, 400, 400})
	caret.motion_body_draw(&list, &m, paint_of({1, 1, 1, 1}))
	testing.expect(t, count_fill(&list, render.RECT_FILL_RIBBON) > 0)
	testing.expect(t, ribbon_through(&list, a) && ribbon_through(&list, b))
	caret.motion_drawn(&m)
	caret.motion_retarget(&m, c)
	testing.expect(t, m.jump)
	caret.motion_place(&m, 0.02)
	render.draw_list_reset(&list)
	_ = render.push_layer(&list, {0, 0, 400, 400})
	caret.motion_body_draw(&list, &m, paint_of({1, 1, 1, 1}))
	testing.expect(t, ribbon_through(&list, a) && ribbon_through(&list, b) && ribbon_through(&list, c))
	caret.motion_place(&m, 0.9)
	testing.expect(t, m.head.width > 0 && m.head.height > 0)

	short := caret.Motion{effects = e, target = a, head = a, tail = a, drawn_head = a, drawn_tail = a}
	caret.motion_retarget(&short, {10, 0, 10, 20})
	testing.expect(t, !short.jump)
	caret.motion_place(&short, 0.5)
	testing.expect(t, short.head.x > 0 && short.head.x < 10)
}

// Whether a ribbon in `list` has a point at the centre of `cell`.
@(private)
ribbon_through :: proc(list: ^render.Draw_List, cell: render.Rect) -> bool {
	for r in list.rects {
		if r.fill != render.RECT_FILL_RIBBON_POINT {continue}
		if abs(r.rect.x - cell.x - cell.width / 2) < 0.5 && abs(r.rect.y - cell.y - cell.height / 2) < 0.5 {
			return true
		}
	}
	return false
}

// A cursor sent on before its head arrives, as when a key repeats, leaves its band, ions or beam
// through every place it was sent, not only where the head had got to: down a column and along a row
// they bend at the cell it turned at. A straight run adds no corners, so a long one leaves room for turns.
@(test)
trails_go_through_every_place_the_cursor_was_sent :: proc(t: ^testing.T) {
	cell :: proc(column, row: int) -> render.Rect {return {f32(column) * 10, f32(row) * 20, 10, 20}}
	period := 33 * time.Millisecond
	turn := cell(0, 20)
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	for preset in ([?]caret.Preset{.Liquid, .Comet, .Ion, .Aurora, .Teleport}) {
		e := caret.Effects{preset = preset, duration = 100 * time.Millisecond, strength = 1, movement = true}
		s := cell(0, 0)
		m := caret.Motion{effects = e, target = s, head = s, tail = s, drawn_head = s, drawn_tail = s}
		now := time.tick_now()
		for i in 1 ..= 26 {
			caret.motion_retarget(&m, i <= 20 ? cell(0, i) : cell(i - 20, 20))
			now = time.tick_add(now, period)
			caret.motion_animate(&m, {display = now, period = period}, true)
			caret.motion_drawn(&m)
		}
		testing.expectf(t, m.tail.x == 0 && m.tail.y < turn.y, "%v: the tail is past the turn", preset)
		corners := caret.motion_corners(&m)
		testing.expectf(t, len(corners) == 2 && corners[0] == turn, "%v: corners %v", preset, corners)
		render.draw_list_reset(&list)
		_ = render.push_layer(&list, {0, 0, 400, 500})
		caret.motion_body_draw(&list, &m, paint_of({1, 1, 1, 1}))
		testing.expectf(t, ribbon_through(&list, turn), "%v: no ribbon through the turn", preset)
	}
}

// A path with more turns than it keeps starts at the oldest turn it still has, rather than cutting
// straight across from where it set out.
@(test)
a_path_too_long_to_keep_starts_at_its_oldest_turn :: proc(t: ^testing.T) {
	e := caret.Effects{preset = .Aurora, duration = 100 * time.Millisecond, strength = 1, movement = true}
	zig :: proc(i: int) -> render.Rect {return {i % 2 == 0 ? 0 : 300, f32(i) * 20, 10, 20}}
	s := zig(0)
	m := caret.Motion{effects = e, target = s, head = s, tail = s, drawn_head = s, drawn_tail = s}
	for i in 1 ..= caret.CORNERS_MAX + 5 {
		caret.motion_retarget(&m, zig(i))
		caret.motion_place(&m, 0.01)
		caret.motion_drawn(&m)
	}
	corners := caret.motion_corners(&m)
	testing.expect_value(t, len(corners), caret.CORNERS_MAX)
	first := int(corners[0].y / 20)
	testing.expect_value(t, m.tail_from, zig(first - 1))
	for corner, k in corners {testing.expect_value(t, corner, zig(first + k))}
}

// Ions sit on both sides of the path in two strands, in the first and second trail colours, within a
// few cells of the path.
@(test)
ions_spiral_around_the_path_in_two_colours :: proc(t: ^testing.T) {
	a, b := render.Rect{0, 100, 10, 20}, render.Rect{300, 100, 10, 20}
	e := caret.Effects{preset = .Ion, duration = 100 * time.Millisecond, strength = 1, movement = true}
	m := caret.Motion{effects = e, target = a, head = a, tail = a, drawn_head = a, drawn_tail = a}
	caret.motion_retarget(&m, b)
	caret.motion_place(&m, 0.1)
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	_ = render.push_layer(&list, {0, 0, 400, 400})
	caret.motion_body_draw(&list, &m, paint_of({1, 1, 1, 1}, {{1, 0, 0, 1}, {0, 0, 1, 1}, {}}))
	above, below, reds, blues := 0, 0, 0, 0
	for r in list.rects {
		if r.fill != 0 {continue}
		centre := r.rect.y + r.rect.height / 2
		testing.expect(t, abs(centre - 110) < 60)
		if centre < 109 {above += 1}
		if centre > 111 {below += 1}
		if r.color.r > 0 && r.color.b == 0 {reds += 1}
		if r.color.b > 0 && r.color.r == 0 {blues += 1}
	}
	testing.expect(t, above > 0 && below > 0)
	testing.expect(t, reds > 0 && blues > 0)
}

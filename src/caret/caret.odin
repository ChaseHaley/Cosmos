package caret

import "cosmos:render"
import "core:math"
import "core:time"

// How a text cursor moves when it goes somewhere else. A terminal's cell cursor and every interface
// text field's caret share it, so the Cursor Animation settings look the same everywhere.
Preset :: enum u8 {
	Off,
	// The cursor glides to its new place.
	Smooth,
	// The cursor stretches from where it was to where it goes and contracts behind its leading edge.
	Smear,
	// A fading, tapering trail follows the cursor to its new place.
	Trail,
	// A round tail follows the cursor more slowly, and the smooth band between them is a teardrop.
	Liquid,
	// A tapered tail of light follows the path the cursor took, with a bright core and a glow in flight.
	Comet,
	// The cursor sheds dust and sparkles on its way, which drift and twinkle as they fade.
	Stardust,
	// A long move curves like a gravity assist, and a move sent elsewhere mid-flight keeps its heading.
	Slingshot,
	// A long move does not travel: the cursor collapses, a beam crosses, and it forms where it goes.
	Teleport,
	// Two strands of ions spiral around the path behind the cursor.
	Ion,
	// A wide, soft band behind the cursor shifts through the trail's colours.
	Aurora,
}

// Off, the zero value, draws the cursor only where it is. `duration` is how long the head takes to get
// where it goes. `strength`, 0..1, is how far a smear, trail or band lags behind the cursor and, for the
// presets after Trail, how long it, the dust or the ions linger once the head has landed; zero leaves
// none. Without `movement` the cursor lands at once and only what follows it shows the move.
Effects :: struct {
	preset:   Preset,
	duration: time.Duration,
	strength: f32,
	movement: bool,
}

effects_active :: proc(e: Effects) -> bool {
	if e.duration <= 0 {return false}
	switch e.preset {
	case .Off:
		return false
	case .Smooth:
		return e.movement
	case .Teleport:
		return true
	case .Smear, .Trail, .Liquid, .Comet, .Stardust, .Slingshot, .Ion, .Aurora:
		return e.movement || e.strength > 0
	}
	return false
}

// `head` is the cursor, `tail` the far end of its smear, trail or band. A scheduler may sample them
// before a build discovers the cursor's next destination, so retarget from the pose the preceding build
// actually drew, recorded by motion_drawn. Motions start one refresh before the first non-resuming
// frame, like ui.Motion.
//
// A smear, trail, band or beam follows the path the cursor took: each retarget mid-motion leaves a
// corner, and the tail travels through the corners it has yet to pass instead of cutting straight across
// to the target. The tail drops a corner once it passes it. A smear's or trail's corner is where the head
// was; for the presets after Trail it is the place the cursor was sent, so their longer trails go through
// every place the cursor stopped at, even when it moves on before its head arrives.
//
// How a move goes is decided when it starts (motion_plan): a Slingshot's long move bends through
// `control`, and a Teleport's long move jumps, or relays a jump whose head had not formed yet. Stardust
// sheds its dust into a Dust_Ring its owner keeps (dust_shed), where the dust outlives the move that
// shed it.
Motion :: struct {
	effects:                                  Effects,
	target, head_from, tail_from, head, tail: render.Rect,
	drawn_head, drawn_tail:                   render.Rect,
	// Oldest first, between `tail_from` and `target`. The tail has passed the first `passed` points
	// between those two: the corners, then the points of a curve.
	corners:                                  [CORNERS_MAX]render.Rect,
	corner_count, passed, drawn_passed:       int,
	started:                                  time.Tick,
	active:                                   bool,
	// How far the motion is through its whole length, and the head through its move, 0..1.
	progress, travelled:                      f32,
	// When the frame the motion was last advanced to shows. What moves on its own, such as dust, a
	// twinkle or a shimmer, is drawn for it.
	now:                                      time.Tick,
	curved, jump, relay:                      bool,
	control:                                  [2]f32,
	// How far along its curve the head is, and was when last drawn.
	along, drawn_along:                       f32,
	// How far along its move the head is, eased, and has shed its dust; the part of a grain still owed.
	moved, shed, owed:                        f32,
}

// The most corners a path keeps. A corner on the straight way between its neighbours adds nothing and
// goes; past the most, the oldest goes and the path starts there.
CORNERS_MAX :: 16
// The points between a curve's ends that the tail follows it by.
@(private)
CURVE_POINTS :: 14
// Every point a path can have: its two ends, the corners and a curve's points.
@(private)
PATH_MAX :: CORNERS_MAX + CURVE_POINTS + 2

// Sends the cursor toward `target` from the pose last drawn; the motion starts with the next frame
// that samples it.
motion_retarget :: proc(m: ^Motion, target: render.Rect) {
	heading, moving := motion_heading(m)
	jumping := m.jump && m.active && m.progress < JUMP_ARRIVES
	passed := clamp(m.drawn_passed, 0, m.corner_count)
	count := m.corner_count - passed
	copy(m.corners[:count], m.corners[passed:m.corner_count])
	start := m.drawn_tail
	if !path_follows(m.effects) {
		count = 0
	} else if m.curved && m.active {
		// The tail keeps to the part of a curve the head passed, by the curve's points, while there is
		// still a tail on it, and goes on from where the head was.
		for j in max(0, m.drawn_passed - m.corner_count) ..< CURVE_POINTS {
			u := curve_point(j)
			if u >= m.drawn_along {break}
			count = corner_push(&m.corners, count, curve_box(m, u), &start)
		}
		count = corner_push(&m.corners, count, m.drawn_head, &start)
	} else {
		#partial switch m.effects.preset {
		case .Smear, .Trail:
			count = corner_push(&m.corners, count, m.drawn_head, &start)
		case:
			count = corner_push(&m.corners, count, m.target, &start)
		}
	}
	m.corner_count, m.passed, m.drawn_passed = count, 0, 0
	m.head_from, m.tail_from = m.drawn_head, start
	m.target, m.started, m.active = target, {}, true
	motion_plan(m, heading, moving, jumping)
}

// Appends `corner` to the `count` corners of a path that sets out from `start`; the new count. One the
// path already ends at adds nothing, and the last corner goes when it lies on the straight way from the
// one before it to `corner`, as the path is the same without it. When the corners are full the oldest
// goes and the path sets out from it.
@(private)
corner_push :: proc(
	corners: ^[CORNERS_MAX]render.Rect, count: int, corner: render.Rect, start: ^render.Rect,
) -> int {
	count := count
	last := count > 0 ? corners[count - 1] : start^
	if corner == last {return count}
	if count > 0 && on_the_way(count > 1 ? corners[count - 2] : start^, last, corner) {
		corners[count - 1] = corner
		return count
	}
	if count == CORNERS_MAX {
		start^ = corners[0]
		copy(corners[:], corners[1:])
		count -= 1
	}
	corners[count] = corner
	return count + 1
}

// Whether `b` lies on the straight way from `a` on to `c`, the three the same size.
@(private)
on_the_way :: proc(a, b, c: render.Rect) -> bool {
	if a.width != b.width || a.height != b.height || b.width != c.width || b.height != c.height {return false}
	ab, bc := centre(b) - centre(a), centre(c) - centre(b)
	if ab.x * bc.x + ab.y * bc.y <= 0 {return false}
	ac := centre(c) - centre(a)
	// Within half a pixel of the line from a to c.
	return abs(ab.x * bc.y - ab.y * bc.x) <= 0.5 * math.sqrt(ac.x * ac.x + ac.y * ac.y)
}

// Decides how the move from `head_from` to `target` goes. A move longer than TELEPORT_MOVE times the
// cursor's height jumps for Teleport, relaying the jump it was `jumping` if any. One longer than
// LONG_MOVE times it curves for Slingshot: on from `heading` when the head was `moving`, otherwise
// bowing up when it goes right and down when it goes left. Call it after setting up a motion by hand;
// motion_retarget calls it.
motion_plan :: proc(m: ^Motion, heading: [2]f32 = {}, moving := false, jumping := false) {
	from, to := centre(m.head_from), centre(m.target)
	d := to - from
	distance := math.sqrt(d.x * d.x + d.y * d.y)
	height := max(m.head_from.height, m.target.height)
	m.jump = m.effects.preset == .Teleport && distance > TELEPORT_MOVE * height
	m.relay = m.jump && jumping
	m.curved = m.effects.preset == .Slingshot && distance > LONG_MOVE * height
	m.along, m.drawn_along, m.shed = 0, 0, 0
	if !m.curved {return}
	if moving {
		m.control = from + heading * distance * 0.5
	} else {
		side: f32 = d.x >= 0 ? -1 : 1
		m.control = (from + to) / 2 + [2]f32{-d.y, d.x} * 0.32 * side
	}
}

// Which way the head was heading as last drawn, and whether it was still on its way.
@(private)
motion_heading :: proc(m: ^Motion) -> (heading: [2]f32, moving: bool) {
	if !m.active || m.travelled >= 1 {return}
	from, to := centre(m.head_from), centre(m.target)
	d := to - from
	if m.curved {
		u := m.drawn_along
		d = 2 * (1 - u) * (m.control - from) + 2 * u * (to - m.control)
	}
	length := math.sqrt(d.x * d.x + d.y * d.y)
	if length <= 0 {return}
	return d / length, true
}

// Records the pose a build drew, which the next retarget starts from.
motion_drawn :: proc(m: ^Motion) {
	m.drawn_head, m.drawn_tail, m.drawn_passed, m.drawn_along = m.head, m.tail, m.passed, m.along
}

// The corners between the tail and the head, oldest first.
motion_corners :: proc(m: ^Motion) -> []render.Rect {
	return m.corners[min(m.passed, m.corner_count):m.corner_count]
}

// Only a preset with a tail behind the head, or Teleport's beam, has a path to follow, the tails only at
// some strength.
@(private)
path_follows :: proc(e: Effects) -> bool {
	#partial switch e.preset {
	case .Smear, .Trail, .Liquid, .Comet, .Slingshot, .Ion, .Aurora:
		return e.strength > 0
	case .Teleport:
		return true
	}
	return false
}

// Advances the motion to `frame`; true when what it draws changed. Without `enabled` a motion lands at
// once. Settling reports a change once, and a cursor at rest reports none. What lingers after the head
// lands, and dust, change every frame until the motion ends.
motion_animate :: proc(m: ^Motion, frame: render.Frame_Time, enabled: bool) -> bool {
	if !m.active {return false}
	if !enabled || frame.display == {} {
		m.active = false
		motion_place(m, 1)
		return true
	}
	head, tail := m.head, m.tail
	t := motion_progress(m, frame)
	if t >= 1 {m.active = false}
	motion_place(m, t)
	#partial switch m.effects.preset {
	case .Smooth, .Smear, .Trail:
		return !m.active || m.head != head || m.tail != tail
	}
	return true
}

// How far along the motion is at `frame`, 0..1. The first non-resuming frame starts it.
motion_progress :: proc(m: ^Motion, frame: render.Frame_Time) -> f32 {
	m.now = frame.display
	if m.started == {} {
		if frame.resuming {return 0}
		m.started = time.tick_add(frame.display, -frame.period)
	}
	_, length := motion_timing(m)
	if length <= 0 {return 1}
	return clamp(f32(time.tick_diff(m.started, frame.display)) / f32(length), 0, 1)
}

// How long the head takes to move, and the whole motion with what lingers after it lands.
motion_timing :: proc(m: ^Motion) -> (travel, length: time.Duration) {
	e := m.effects
	if m.jump {
		travel = TELEPORT_TIME + e.duration * 6 / 5
		return travel, travel
	}
	travel = m.curved ? e.duration * 8 / 5 : e.duration
	return travel, travel + linger(e)
}

// Places the head and the tail at progress `t`; a settled cursor sits on its target. The head lands on
// whole pixels, like the cells or glyphs it passes, so its text clip and its rect agree. The tail goes
// along the path through the corners and a curve's points, the head straight from the last corner, or
// along its curve. A Teleport's jumping head forms at the target, and its beam's tail stays where the
// path sets out until the beam has crossed.
motion_place :: proc(m: ^Motion, t: f32) {
	m.progress = t
	if !m.active {
		m.head, m.tail = m.target, m.target
		m.corner_count, m.passed = 0, 0
		m.travelled, m.along, m.moved = 1, 1, 1
		return
	}
	travel, length := motion_timing(m)
	m.travelled = clamp(t * f32(length) / f32(max(travel, 1)), 0, 1)
	head, tail := curves(m.effects, t, m.travelled)
	m.moved = head
	h := lerp(m.head_from, m.target, head)
	if m.jump {
		h = jump_head(m.target, t)
		tail = t < JUMP_BEAM[1] ? 0 : 1
	} else if m.curved {
		m.along = head
		h = curve_box(m, head)
	}
	left, top := math.round(h.x), math.round(h.y)
	m.head = {left, top, math.round(h.x + h.width) - left, math.round(h.y + h.height) - top}
	points: [PATH_MAX]render.Rect
	n := motion_path(m, &points)
	m.tail, m.passed = path_at(points[:n], tail)
}

// The motion's whole path in `points`: where the tail set out, the corners, a curve's points and the
// target. Returns how many points it has.
@(private)
motion_path :: proc(m: ^Motion, points: ^[PATH_MAX]render.Rect) -> int {
	points[0] = m.tail_from
	copy(points[1:], m.corners[:m.corner_count])
	n := m.corner_count + 1
	if m.curved {
		for j in 0 ..< CURVE_POINTS {
			points[n] = curve_box(m, curve_point(j))
			n += 1
		}
	}
	points[n] = m.target
	return n + 1
}

// Where point `j` of a curve lies along it, 0..1.
@(private)
curve_point :: proc(j: int) -> f32 {
	return f32(j + 1) / f32(CURVE_POINTS + 1)
}

// The cursor's cell a fraction `u` of the way along its curve: its centre on the curve from head_from
// through `control` to the target, its size between theirs.
@(private)
curve_box :: proc(m: ^Motion, u: f32) -> render.Rect {
	from, to := centre(m.head_from), centre(m.target)
	v := 1 - u
	at := v * v * from + 2 * v * u * m.control + u * u * to
	size := lerp(m.head_from, m.target, u)
	return {at.x - size.width / 2, at.y - size.height / 2, size.width, size.height}
}

@(private)
centre :: proc(r: render.Rect) -> [2]f32 {
	return {r.x + r.width / 2, r.y + r.height / 2}
}

// Lays out `from`, `corners` and `to` as one path in `points`, returning how many points it has.
@(private)
path_join :: proc(
	points: ^[CORNERS_MAX + 2]render.Rect, from: render.Rect, corners: []render.Rect, to: render.Rect,
) -> int {
	points[0] = from
	copy(points[1:], corners)
	points[len(corners) + 1] = to
	return len(corners) + 2
}

// The point fraction `t` of the way along `points`, measured between their centres, and how many of
// the inner points lie behind it.
@(private)
path_at :: proc(points: []render.Rect, t: f32) -> (at: render.Rect, passed: int) {
	lengths: [PATH_MAX - 1]f32
	total := path_lengths(points, &lengths)
	last := len(points) - 1
	if total <= 0 {return lerp(points[0], points[last], t), 0}
	along := t * total
	for i in 0 ..< last {
		if along <= lengths[i] || i == last - 1 {
			f := lengths[i] > 0 ? clamp(along / lengths[i], 0, 1) : 1
			return lerp(points[i], points[i + 1], f), i
		}
		along -= lengths[i]
	}
	return points[last], last - 1
}

// Fills in the length of each step of `points` between centres and returns their sum.
@(private)
path_lengths :: proc(points: []render.Rect, lengths: ^[PATH_MAX - 1]f32) -> (total: f32) {
	for i in 1 ..< len(points) {
		a, b := points[i - 1], points[i]
		dx := b.x + b.width / 2 - a.x - a.width / 2
		dy := b.y + b.height / 2 - a.y - a.height / 2
		lengths[i - 1] = math.sqrt(dx * dx + dy * dy)
		total += lengths[i - 1]
	}
	return
}

// A smear's body and a trail where it meets the cursor show the cursor colour at these opacities.
@(private)
SMEAR_OPACITY :: f32(0.8)
@(private)
TRAIL_OPACITY :: f32(0.7)
// A trail's far end, as a fraction of the cursor's size.
@(private)
TRAIL_TAIL_SCALE :: f32(0.3)
// A smear or trail draws each step of its path as slices of at least SLICE_PX across the direction
// of the step, at most SLICES_MAX of them, so a path of any length costs a bounded number of rects.
@(private)
SLICE_PX :: f32(2)
@(private)
SLICES_MAX :: 32

// Draws the smear or trail along the boxes the cursor's shape fills at its tail, at each corner it
// has yet to pass, and at its head, if the effects have one. Callers draw the head themselves, over
// it. A trail tapers and fades along the whole path, from the head to the tail.
body_draw :: proc(
	list: ^render.Draw_List, tail: render.Rect, corners: []render.Rect, head: render.Rect, e: Effects,
	fill: render.Color, progress: f32,
) {
	if e.strength <= 0 || (e.preset != .Smear && e.preset != .Trail) {return}
	points: [CORNERS_MAX + 2]render.Rect
	n := path_join(&points, tail, corners[:min(len(corners), CORNERS_MAX)], head)
	// A step that goes nowhere draws nothing of its own.
	kept := 1
	for i in 1 ..< n {
		if points[i] != points[kept - 1] {
			points[kept] = points[i]
			kept += 1
		}
	}
	if kept < 2 {return}
	lengths: [PATH_MAX - 1]f32
	total := path_lengths(points[:kept], &lengths)
	trail := e.preset == .Trail
	along: f32
	for i in 0 ..< kept - 1 {
		fade := [2]f32{0, 1}
		if total > 0 {fade = {along / total, (along + lengths[i]) / total}}
		along += lengths[i]
		from, to := points[i], points[i + 1]
		if trail {from, to = taper(from, fade[0]), taper(to, fade[1])}
		// Each corner belongs to the step that reaches it, so the next step leaves it out rather than
		// blending over it twice.
		skip := i > 0 ? from : render.Rect{}
		body(list, from, to, trail, fill, progress, fade, skip)
	}
}

// Shrinks `r` about its centre to the size a trail has fraction `f` of the way from its far end.
@(private)
taper :: proc(r: render.Rect, f: f32) -> render.Rect {
	scale := TRAIL_TAIL_SCALE + (1 - TRAIL_TAIL_SCALE) * f
	shrink_x, shrink_y := r.width * (1 - scale) / 2, r.height * (1 - scale) / 2
	return {r.x + shrink_x, r.y + shrink_y, r.width - 2 * shrink_x, r.height - 2 * shrink_y}
}

// How far along their paths the head and the tail are at progress `t` through the whole motion, the
// head having `travelled` through its move. Both settle exactly at 1. The head decelerates, a
// Slingshot's harder; a smear's or a Liquid's tail eases in and out behind it, so the cursor stretches
// and then contracts, and a trail's or band's tail lingers longer still. The presets after Trail give
// strength room to show in their lingering, so even a weak one leaves a visible tail.
@(private)
curves :: proc(e: Effects, t, travelled: f32) -> (head, tail: f32) {
	u := 1 - travelled
	head = 1
	if e.movement {head = e.preset == .Slingshot ? 1 - u * u * u * u : 1 - u * u * u}
	s := clamp(e.strength, 0, 1)
	lag: f32
	switch e.preset {
	case .Off, .Smooth, .Stardust:
		return head, head
	case .Smear:
		lag = t * t * (3 - 2 * t)
	case .Trail:
		lag = t * t
	case .Liquid:
		lag, s = t * t * (3 - 2 * t), math.sqrt(s)
	case .Comet, .Slingshot, .Ion, .Aurora:
		lag, s = t * t, math.sqrt(s)
	case .Teleport:
		// A glide's beam drains into the head whatever the strength.
		lag, s = t * t, 1
	}
	return head, head + (lag - head) * s
}

@(private)
lerp :: proc(a, b: render.Rect, t: f32) -> render.Rect {
	return {
		a.x + (b.x - a.x) * t,
		a.y + (b.y - a.y) * t,
		a.width + (b.width - a.width) * t,
		a.height + (b.height - a.height) * t,
	}
}

// Fills the convex hull of `tail` and `head` with slices across the direction of the move, each
// covering the hull where it lies, except where `skip` covers it. A trail fades from `fade[1]` at the
// head to `fade[0]` at the tail, where 1 is full and 0 nothing.
@(private)
body :: proc(
	list: ^render.Draw_List, tail, head: render.Rect, trail: bool, fill: render.Color, progress: f32,
	fade: [2]f32, skip: render.Rect,
) {
	// The hull is the union of the boxes between the two at every s in 0..1. Each slice keeps the s
	// whose box reaches into it, and covers what those boxes cover across it.
	moved := [2]f32 {
		head.x + head.width / 2 - tail.x - tail.width / 2,
		head.y + head.height / 2 - tail.y - tail.height / 2,
	}
	axis := abs(moved.x) >= abs(moved.y) ? 0 : 1
	from, to := span(tail, axis), span(head, axis)
	from_across, to_across := span(tail, 1 - axis), span(head, 1 - axis)
	lo, hi := min(from[0], to[0]), max(from[1], to[1])
	if hi <= lo {return}
	uniform := !trail && from_across == to_across
	count := uniform ? 1 : clamp(int(math.ceil((hi - lo) / SLICE_PX)), 1, SLICES_MAX)
	from_center, to_center := (from[0] + from[1]) / 2, (to[0] + to[1]) / 2
	near := lo
	for i in 1 ..= count {
		// Inner edges on whole pixels, so neighbouring slices never blend twice over one pixel.
		far := i == count ? hi : math.round(lo + (hi - lo) * f32(i) / f32(count))
		if far <= near {continue}
		s := [2]f32{0, 1}
		s_limit(&s, from[0], to[0], far, true)
		s_limit(&s, from[1], to[1], near, false)
		if s[0] <= s[1] {
			start := min(
				from_across[0] + (to_across[0] - from_across[0]) * s[0],
				from_across[0] + (to_across[0] - from_across[0]) * s[1],
			)
			end := max(
				from_across[1] + (to_across[1] - from_across[1]) * s[0],
				from_across[1] + (to_across[1] - from_across[1]) * s[1],
			)
			alpha := SMEAR_OPACITY
			if trail {
				q := f32(1)
				if to_center != from_center {
					q = clamp(((near + far) / 2 - from_center) / (to_center - from_center), 0, 1)
				}
				q = fade[0] + (fade[1] - fade[0]) * q
				alpha = TRAIL_OPACITY * q * (1 - progress)
			}
			if end > start && alpha > 0 {
				tinted := fill
				tinted.a *= alpha
				piece := render.Rect{near, start, far - near, end - start}
				if axis == 1 {piece = {start, near, end - start, far - near}}
				piece_push(list, piece, skip, tinted)
			}
		}
		near = far
	}
}

// Fills `piece` except where it meets `skip`, in at most four rects.
@(private)
piece_push :: proc(list: ^render.Draw_List, piece, skip: render.Rect, color: render.Color) {
	left, right := max(piece.x, skip.x), min(piece.x + piece.width, skip.x + skip.width)
	top, bottom := max(piece.y, skip.y), min(piece.y + piece.height, skip.y + skip.height)
	if right <= left || bottom <= top {
		_ = render.push_rect(list, {rect = piece, color = color})
		return
	}
	if top > piece.y {
		_ = render.push_rect(list, {rect = {piece.x, piece.y, piece.width, top - piece.y}, color = color})
	}
	if bottom < piece.y + piece.height {
		_ = render.push_rect(list, {
			rect = {piece.x, bottom, piece.width, piece.y + piece.height - bottom}, color = color,
		})
	}
	if left > piece.x {
		_ = render.push_rect(list, {rect = {piece.x, top, left - piece.x, bottom - top}, color = color})
	}
	if right < piece.x + piece.width {
		_ = render.push_rect(list, {
			rect = {right, top, piece.x + piece.width - right, bottom - top}, color = color,
		})
	}
}

@(private)
span :: proc(r: render.Rect, axis: int) -> [2]f32 {
	if axis == 0 {return {r.x, r.x + r.width}}
	return {r.y, r.y + r.height}
}

// Narrows `s` to where `from + (to - from) * s` is at most `limit`, or at least it.
@(private)
s_limit :: proc(s: ^[2]f32, from, to, limit: f32, at_most: bool) {
	sign := at_most ? f32(1) : f32(-1)
	start, slope, edge := from * sign, (to - from) * sign, limit * sign
	if slope == 0 {
		if start > edge {s^ = {1, 0}}
		return
	}
	at := (edge - start) / slope
	if slope > 0 {s[1] = min(s[1], at)} else {s[0] = max(s[0], at)}
}

// What a cursor looks like in its cell. Block_Hollow is the outline an unfocused terminal draws.
Shape :: enum u8 {
	Bar,
	Block,
	Underline,
	Block_Hollow,
}

// A cursor as one frame drew it. `head` and `tail` are the cells where the head and the far end of its
// smear or trail were drawn and `target` is the cell it is heading for; `shape` fills part of each.
// What follows the moving cursor is drawn in `trail`: the trail's colour, then the second and third of
// the presets that use several. A zero colour follows the one before it, and the first the cursor's.
Paint :: struct {
	head, tail, target:       render.Rect,
	shape:                    Shape,
	color, text_color:        render.Color,
	trail:                    [3]render.Color,
	stroke, minimum_contrast: f32,
}

// What of a cursor cell the shape fills, which is what a smear or trail stretches.
shape_box :: proc(shape: Shape, stroke: f32, cell: render.Rect) -> render.Rect {
	#partial switch shape {
	case .Bar:
		return {cell.x, cell.y, stroke * 2, cell.height}
	case .Underline:
		return {cell.x, cell.y + cell.height - stroke * 2, cell.width, stroke * 2}
	}
	return cell
}

// Draws the cursor's mark in `cell`; a block is the whole cell, and the glyph under it is the caller's.
shape_draw :: proc(
	list: ^render.Draw_List, shape: Shape, stroke: f32, cell: render.Rect, fill: render.Color, hollow := false,
) {
	switch {
	case hollow || shape == .Block_Hollow:
		right, bottom := cell.x + cell.width - stroke, cell.y + cell.height - stroke
		_ = render.push_rect(list, {rect = {cell.x, cell.y, cell.width, stroke}, color = fill})
		_ = render.push_rect(list, {rect = {cell.x, bottom, cell.width, stroke}, color = fill})
		_ = render.push_rect(list, {rect = {cell.x, cell.y, stroke, cell.height}, color = fill})
		_ = render.push_rect(list, {rect = {right, cell.y, stroke, cell.height}, color = fill})
	case shape == .Block:
		_ = render.push_rect(list, {rect = cell, color = fill})
	case:
		_ = render.push_rect(list, {rect = shape_box(shape, stroke, cell), color = fill})
	}
}

// The smear or trail from the paint's tail through `corners` to its head, as the cursor's shape fills
// each of their cells, in the paint's colour.
@(private)
paint_body_draw :: proc(
	list: ^render.Draw_List, p: Paint, corners: []render.Rect, e: Effects, progress: f32,
) {
	boxes: [CORNERS_MAX]render.Rect
	n := min(len(corners), CORNERS_MAX)
	for cell, i in corners[:n] {boxes[i] = shape_box(p.shape, p.stroke, cell)}
	tail, head := shape_box(p.shape, p.stroke, p.tail), shape_box(p.shape, p.stroke, p.head)
	body_draw(list, tail, boxes[:n], head, e, p.color, progress)
}

// Eases `t`, 0..1, in and out, for what turns as a cursor travels: its colour and its shape.
smooth :: proc(t: f32) -> f32 {
	x := clamp(t, 0, 1)
	return x * x * (3 - 2 * x)
}

// The colour a fraction `t` of the way from `a` to `b`.
mix_colors :: proc(a, b: render.Color, t: f32) -> render.Color {
	return {a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t}
}

// The box a fraction `t` of the way from `a` to `b`: the shape a head has while it turns into another.
mix_rects :: proc(a, b: render.Rect, t: f32) -> render.Rect {
	return lerp(a, b, t)
}

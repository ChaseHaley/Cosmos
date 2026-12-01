package caret

import "cosmos:render"
import "core:math"
import "core:time"

// What the presets after Trail draw behind a moving cursor: smooth bands along its path, dust, ions
// and a beam. Their sizes follow the cursor's cell and the stroke, so they keep their look at any
// font size and scale.

// A move longer than this many cursor heights is a long one, which Slingshot curves.
LONG_MOVE :: f32(1.5)
// Teleport jumps a move longer than this many cursor heights and glides the rest, so a key held down,
// whose moves can come a few rows at a time, glides with its beam rather than flickering out and in.
TELEPORT_MOVE :: f32(4)
// A Teleport's jump takes this long plus the move's duration and a fifth.
TELEPORT_TIME :: 260 * time.Millisecond

// How long what follows the head lingers after it lands, in milliseconds at full strength: a band
// shrinks into the head and fades, ions thin out, a glide's beam drains into the head. Dust lives
// DUST_LIFE_MIN plus DUST_LIFE_SPAN times the strength. A Liquid's tail lags by its duration times
// LIQUID_LAG at full strength.
@(private)
COMET_LINGER :: 520
@(private)
ION_LINGER :: 600
@(private)
AURORA_LINGER :: 900
@(private)
TELEPORT_LINGER :: 400
@(private)
DUST_LIFE_MIN :: 350
@(private)
DUST_LIFE_SPAN :: 750
@(private)
LIQUID_LAG :: 1.2

@(private)
linger :: proc(e: Effects) -> time.Duration {
	s := f64(clamp(e.strength, 0, 1))
	ms: f64
	#partial switch e.preset {
	case .Liquid:
		return time.Duration(f64(e.duration) * LIQUID_LAG * s)
	case .Comet, .Slingshot:
		ms = COMET_LINGER * s
	case .Stardust:
		if s > 0 {ms = DUST_LIFE_MIN + DUST_LIFE_SPAN * s}
	case .Ion:
		ms = ION_LINGER * s
	case .Aurora:
		ms = AURORA_LINGER * s
	case .Teleport:
		ms = TELEPORT_LINGER * s
	}
	return time.Duration(ms * f64(time.Millisecond))
}

// A jumping head forms at the target in the motion's later part, from a sliver to a little taller than
// its cell and back; before that it is nothing, at the target's centre.
@(private)
jump_head :: proc(target: render.Rect, t: f32) -> render.Rect {
	k := clamp((t - JUMP_ARRIVES) / (1 - JUMP_ARRIVES), 0, 1)
	c := centre(target)
	if k <= 0 {return {c.x, c.y, 0, 0}}
	q := k - 1
	back := 1 + 2.4 * q * q * q + 1.4 * q * q
	w := target.width * (0.25 + 0.75 * ease_out(k))
	h := target.height * min(back, 1.1)
	return {c.x - w / 2, c.y - h / 2, w, h}
}

// A jump's parts, as fractions of the motion: the cursor collapses where it was until JUMP_LEAVES, the
// beam crosses between JUMP_BEAM and its end, and the cursor forms from JUMP_ARRIVES.
@(private)
JUMP_LEAVES :: f32(0.38)
@(private)
JUMP_BEAM :: [2]f32{0.18, 0.6}
@(private)
JUMP_ARRIVES :: f32(0.45)

// One grain of Stardust: where it was shed, how fast it drifts away in pixels a second, when it was
// shed and how many seconds it lives. Its seed picks its size, colour, look and twinkle.
Dust :: struct {
	at, velocity: [2]f32,
	born:         time.Tick,
	life:         f32,
	seed:         u32,
}
// Where Stardust's grains live, newest overwriting oldest. Its owner keeps it outside the motions, so
// one ring serves every caret of a window: only one moves at a time, and its dust stays where it was
// shed when the caret goes to another surface.
Dust_Ring :: struct {
	grains: [DUST_MAX]Dust,
	next:   int,
	serial: u32,
}
DUST_MAX :: 48
// Grains a pixel of the head's way sheds at full strength, for a cell DUST_CELL pixels tall; a move
// sheds at most DUST_SHARE of the ring, spread along it, so a long one does not overwrite its own start.
@(private)
DUST_PER_PIXEL :: f32(0.26)
@(private)
DUST_CELL :: f32(20)
@(private)
DUST_SHARE :: f32(0.75)

// Sheds into `ring` the dust a Stardust head left on its move since it last shed. Call it after
// motion_place. Shedding again at the same pose sheds nothing more, so a frame built twice sheds once.
dust_shed :: proc(ring: ^Dust_Ring, m: ^Motion) {
	if ring == nil || !m.active || m.effects.preset != .Stardust || m.moved <= m.shed {return}
	head := m.moved
	from, to := centre(m.head_from), centre(m.target)
	step := to - from
	distance := math.sqrt(step.x * step.x + step.y * step.y)
	scale := max(m.target.height, 1) / DUST_CELL
	density := min(DUST_PER_PIXEL * clamp(m.effects.strength, 0, 1) / scale,
		DUST_SHARE * DUST_MAX / max(distance, 1))
	m.owed += distance * (head - m.shed) * density
	count := int(m.owed)
	m.owed -= f32(count)
	travel, _ := motion_timing(m)
	// How fast the head goes now, as a fraction of the move a second; its dust keeps a little of it.
	speed: f32
	if m.effects.movement && travel > 0 {
		speed = 3 * (1 - m.travelled) * (1 - m.travelled) / f32(time.duration_seconds(travel))
	}
	life := f32(time.duration_seconds(linger(m.effects)))
	for _ in 0 ..< min(count, DUST_MAX) {
		ring.serial += 1
		seed := ring.serial
		box := lerp(m.head_from, m.target, m.shed + (head - m.shed) * unit(seed, 0))
		angle := 2 * math.PI * unit(seed, 3)
		drift := (6 + 24 * unit(seed, 4)) * scale
		ring.grains[ring.next] = {
			at       = centre(box) + {(unit(seed, 1) - 0.5) * box.width, (unit(seed, 2) - 0.5) * box.height},
			velocity = [2]f32{math.cos(angle), math.sin(angle)} * drift - step * speed * 0.04,
			born     = m.now,
			life     = life * (0.5 + 0.5 * unit(seed, 5)),
			seed     = seed,
		}
		ring.next = (ring.next + 1) % DUST_MAX
	}
	m.shed = head
}

// A number 0..1 that `seed` and `salt` always give, for what a grain picks at random.
@(private)
unit :: proc(seed, salt: u32) -> f32 {
	x := seed * 0x9e3779b9 + salt * 0x85ebca6b
	x ~= x >> 16
	x *= 0x7feb352d
	x ~= x >> 15
	x *= 0x846ca68b
	x ~= x >> 16
	return f32(x >> 8) / f32(1 << 24)
}

// How far `now` is through its second, 0..1, which what ripples or spins with time is drawn by. Each
// goes a whole number of times a second, so it carries on smoothly from one second to the next.
@(private)
second_phase :: proc(now: time.Tick) -> f32 {
	nanoseconds := i64(time.tick_diff({}, now))
	return f32(nanoseconds % i64(time.Second)) / f32(time.Second)
}

// Draws what follows the moving cursor, under the text, in `p`'s shape and colours: a smear, trail or
// band along the path it took, the dust in `dust`, its ions or its beam. Callers draw the head over it,
// at m.head.
motion_body_draw :: proc(list: ^render.Draw_List, m: ^Motion, p: Paint, dust: ^Dust_Ring = nil) {
	if !m.active || list.error != .None {return}
	colors := trail_colors(p)
	switch m.effects.preset {
	case .Off, .Smooth:
	case .Smear, .Trail:
		body := p
		body.head, body.tail, body.color = m.head, m.tail, colors[0]
		paint_body_draw(list, body, motion_corners(m), m.effects, m.progress)
	case .Liquid:
		liquid_draw(list, m, p, colors)
	case .Comet:
		comet_draw(list, m, p, colors)
	case .Stardust:
		if dust != nil {dust_draw(list, m, p, colors, dust)}
	case .Slingshot:
		slingshot_draw(list, m, p, colors)
	case .Teleport:
		teleport_draw(list, m, p, colors)
	case .Ion:
		ion_draw(list, m, p, colors)
	case .Aurora:
		aurora_draw(list, m, p, colors)
	}
}

// The paint's three trail colours, each zero one following the one before it and the first the cursor.
@(private)
trail_colors :: proc(p: Paint) -> (c: [3]render.Color) {
	c[0] = p.trail[0].a > 0 ? p.trail[0] : p.color
	c[1] = p.trail[1].a > 0 ? p.trail[1] : c[0]
	c[2] = p.trail[2].a > 0 ? p.trail[2] : c[1]
	return
}

@(private)
faded :: proc(c: render.Color, alpha: f32) -> render.Color {
	return {c.r, c.g, c.b, c.a * alpha}
}

// `c` a fraction `k` of the way to white: the bright core of a comet or an ion trail.
@(private)
whiter :: proc(c: render.Color, k: f32) -> render.Color {
	return mix_colors(c, {1, 1, 1, c.a}, k)
}

@(private)
ease_out :: proc(t: f32) -> f32 {
	u := 1 - t
	return 1 - u * u * u
}

// How much of what lingers is left: all of it while the head moves, then less and less to none as the
// motion ends.
@(private)
remaining :: proc(m: ^Motion) -> f32 {
	travel, length := motion_timing(m)
	if length <= travel {return 1}
	share := f32(travel) / f32(length)
	after := clamp((m.progress - share) / (1 - share), 0, 1)
	return 1 - after * after
}

// A point of the path from the tail to the head: its centre, the size of the box the cursor's shape
// fills there, and how far it is from the tail along the path.
@(private)
Node :: struct {
	at, size: [2]f32,
	along:    f32,
}

// The path from the tail to the head as the cursor's shape fills it, oldest first, in `nodes`: the
// tail, the corners and curve points the tail has yet to pass and the head has passed, then the head, or
// for a Teleport's jump the target its beam crosses to. Long steps are split until each is at most an
// eighth of the path, as far as the points allow, so a taper or a gradient bends smoothly along them.
// Returns the node count, under 2 when the tail is at the head, and the path's length.
@(private)
trail_nodes :: proc(m: ^Motion, p: Paint, nodes: ^[render.RIBBON_POINTS_MAX]Node) -> (n: int, total: f32) {
	boxes: [PATH_MAX]render.Rect
	count := 0
	boxes[count] = m.tail
	count += 1
	for corner in motion_corners(m) {
		boxes[count] = corner
		count += 1
	}
	if m.curved {
		for j in max(0, m.passed - m.corner_count) ..< CURVE_POINTS {
			u := curve_point(j)
			if u >= m.along {break}
			boxes[count] = curve_box(m, u)
			count += 1
		}
	}
	boxes[count] = m.jump ? m.target : m.head
	count += 1
	kept: [PATH_MAX]Node
	#assert(PATH_MAX <= render.RIBBON_POINTS_MAX, "a whole path must fit one ribbon")
	k := 0
	for cell in boxes[:count] {
		box := shape_box(p.shape, p.stroke, cell)
		node := Node{at = centre(box), size = {box.width, box.height}}
		if k > 0 {
			d := node.at - kept[k - 1].at
			step := math.sqrt(d.x * d.x + d.y * d.y)
			// A step that goes nowhere adds no point; the later box is the one drawn there.
			if step < 0.5 {
				node.along = kept[k - 1].along
				kept[k - 1] = node
				continue
			}
			node.along = kept[k - 1].along + step
		}
		kept[k] = node
		k += 1
	}
	if k < 2 {return}
	total = kept[k - 1].along
	piece := total / 8
	budget := render.RIBBON_POINTS_MAX - k
	nodes[0] = kept[0]
	n = 1
	for i in 1 ..< k {
		a, b := kept[i - 1], kept[i]
		pieces := clamp(int(math.ceil((b.along - a.along) / piece)), 1, budget + 1)
		budget -= pieces - 1
		for s in 1 ..= pieces {
			f := f32(s) / f32(pieces)
			nodes[n] = {
				at    = a.at + (b.at - a.at) * f,
				size  = a.size + (b.size - a.size) * f,
				along = a.along + (b.along - a.along) * f,
			}
			n += 1
		}
	}
	return
}

// How a band is drawn along the path. Its half-width is `tail` at the tail and, at the head, half the
// shape's extent across the path times `scale`, going between them as f^power, where f is 0 at the tail
// and 1 at the head. It is coloured `colors` at the tail, halfway and the head, fades at its edge over
// `softness` pixels and ripples in width by `shimmer`.
@(private)
Band :: struct {
	scale, tail, power: f32,
	colors:             [3]render.Color,
	softness, shimmer:  f32,
}

@(private)
band_draw :: proc(list: ^render.Draw_List, m: ^Motion, nodes: []Node, total: f32, band: Band) {
	points: [render.RIBBON_POINTS_MAX]render.Ribbon_Point
	n := len(nodes)
	wave := second_phase(m.now)
	for node, i in nodes {
		d := nodes[min(i + 1, n - 1)].at - nodes[max(i - 1, 0)].at
		length := math.sqrt(d.x * d.x + d.y * d.y)
		if length > 0 {d /= length}
		across := abs(d.y) * node.size.x + abs(d.x) * node.size.y
		f := total > 0 ? node.along / total : 1
		half := band.tail + (across * 0.5 * band.scale - band.tail) * math.pow(f, band.power)
		if band.shimmer > 0 {half *= 1 + band.shimmer * math.sin(4 * math.PI * wave + f32(i) * 0.5)}
		color := f < 0.5 \
			? mix_colors(band.colors[0], band.colors[1], f * 2) \
			: mix_colors(band.colors[1], band.colors[2], f * 2 - 1)
		points[i] = {at = node.at, half_width = max(half, 0), color = color}
	}
	_ = render.push_ribbon(list, points[:n], band.softness)
}

// A teardrop: a band from a round tail as wide as most of the cell's narrow side to the head.
@(private)
LIQUID_OPACITY :: f32(0.82)

@(private)
liquid_draw :: proc(list: ^render.Draw_List, m: ^Motion, p: Paint, colors: [3]render.Color) {
	nodes: [render.RIBBON_POINTS_MAX]Node
	n, total := trail_nodes(m, p, &nodes)
	if n < 2 {return}
	size := nodes[n - 1].size
	c := faded(colors[0], LIQUID_OPACITY)
	band_draw(list, m, nodes[:n], total, {
		scale = 1, tail = min(size.x, size.y) * 0.45, power = 1, colors = {c, c, c},
	})
}

// A tail fading from the head, a whiter core inside it, and a glow around the head while it is fast.
@(private)
comet_draw :: proc(list: ^render.Draw_List, m: ^Motion, p: Paint, colors: [3]render.Color) {
	nodes: [render.RIBBON_POINTS_MAX]Node
	n, total := trail_nodes(m, p, &nodes)
	left, c := remaining(m), colors[0]
	if n >= 2 {
		band_draw(list, m, nodes[:n], total, {
			scale = 1, power = 1.2, colors = {faded(c, 0), faded(c, 0.35 * left), faded(c, 0.85 * left)},
		})
		core := whiter(c, 0.7)
		band_draw(list, m, nodes[:n], total, {
			scale = 0.32, power = 1.6, colors = {faded(core, 0), faded(core, 0.4 * left), faded(core, 0.85 * left)},
		})
	}
	glow := (1 - m.travelled) * (1 - m.travelled)
	if glow <= 0.01 {return}
	box := shape_box(p.shape, p.stroke, m.head)
	reach := 3 * p.stroke
	_ = render.push_rect(list, {
		rect     = {box.x - reach, box.y - reach, box.width + 2 * reach, box.height + 2 * reach},
		color    = faded(c, 0.5 * glow),
		radius   = min(box.width, box.height) / 2 + reach,
		softness = 2 * reach,
	})
}

// A tail like a comet's without its core, from the second trail colour at its end to the first.
@(private)
slingshot_draw :: proc(list: ^render.Draw_List, m: ^Motion, p: Paint, colors: [3]render.Color) {
	nodes: [render.RIBBON_POINTS_MAX]Node
	n, total := trail_nodes(m, p, &nodes)
	if n < 2 {return}
	left := remaining(m)
	middle := mix_colors(colors[1], colors[0], 0.5)
	band_draw(list, m, nodes[:n], total, {
		scale = 0.9, power = 1.1,
		colors = {faded(colors[1], 0), faded(middle, 0.35 * left), faded(colors[0], 0.8 * left)},
	})
}

// A wide, soft, rippling band from the third trail colour at its end through the second to the first,
// and a narrower, brighter band inside it.
@(private)
aurora_draw :: proc(list: ^render.Draw_List, m: ^Motion, p: Paint, colors: [3]render.Color) {
	nodes: [render.RIBBON_POINTS_MAX]Node
	n, total := trail_nodes(m, p, &nodes)
	if n < 2 {return}
	left := remaining(m)
	band_draw(list, m, nodes[:n], total, {
		scale = 1.6, power = 0.8, softness = 4 * p.stroke, shimmer = 0.15,
		colors = {faded(colors[2], 0), faded(colors[1], 0.3 * left), faded(colors[0], 0.55 * left)},
	})
	band_draw(list, m, nodes[:n], total, {
		scale = 0.55, power = 0.9, softness = p.stroke, shimmer = 0.1,
		colors = {faded(colors[2], 0), faded(colors[1], 0.35 * left), faded(colors[0], 0.7 * left)},
	})
}

// Ions sit every ION_SPACING strokes along the path, at most ION_DOTS of them a strand. A strand turns
// once every ION_WAVE strokes along the path, or more slowly on a long move so that it turns at most
// ION_TURNS times over it and each turn has dots enough to show, and spins ION_SPIN times a second.
@(private)
ION_SPACING :: f32(2.5)
@(private)
ION_DOTS :: 200
@(private)
ION_WAVE :: f32(28)
@(private)
ION_TURNS :: 10
@(private)
ION_SPIN :: 3

// A thin bright core along the path and two strands of ions around it, in the first and second trail
// colours, that widen and thin out toward the tail. The strands' twist is measured back from the
// head, so it carries on smoothly when the cursor is sent elsewhere.
@(private)
ion_draw :: proc(list: ^render.Draw_List, m: ^Motion, p: Paint, colors: [3]render.Color) {
	nodes: [render.RIBBON_POINTS_MAX]Node
	n, total := trail_nodes(m, p, &nodes)
	if n < 2 || total <= 0 {return}
	left := remaining(m)
	core := whiter(colors[0], 0.6)
	band_draw(list, m, nodes[:n], total, {
		scale = 0.22, power = 1, colors = {faded(core, 0), faded(core, 0.4 * left), faded(core, 0.8 * left)},
	})
	cell := min(m.head.width, m.head.height) / 9
	stroke := max(p.stroke, 1)
	size := 1.8 * stroke
	spacing := max(ION_SPACING * stroke, total / ION_DOTS)
	spin := 2 * math.PI * ION_SPIN * second_phase(m.now)
	strength := clamp(m.effects.strength, 0, 1)
	move := centre(m.target) - centre(m.head_from)
	wave := max(ION_WAVE * stroke, math.sqrt(move.x * move.x + move.y * move.y) / ION_TURNS)
	segment := n - 1
	for back := f32(0); back <= total; back += spacing {
		along := total - back
		for segment > 1 && nodes[segment - 1].along > along {segment -= 1}
		a, b := nodes[segment - 1], nodes[segment]
		step := b.along - a.along
		f := step > 0 ? (along - a.along) / step : 1
		at := a.at + (b.at - a.at) * f
		d := b.at - a.at
		length := math.sqrt(d.x * d.x + d.y * d.y)
		if length > 0 {d /= length}
		normal := [2]f32{-d.y, d.x}
		age := back / total
		reach := (1.5 + age * (5 + 9 * strength)) * cell
		for strand in 0 ..< 2 {
			offset := math.sin(2 * math.PI * back / wave + f32(strand) * math.PI + spin) * reach
			c := at + normal * offset
			_ = render.push_rect(list, {
				rect  = {c.x - size / 2, c.y - size / 2, size, size},
				color = faded(colors[strand], (1 - age) * left),
			})
		}
	}
}

// Each grain drifts off, slowing, and twinkles as it fades. A few are four-pointed sparkles. Half are
// in the first trail colour and a quarter in each of the others.
@(private)
dust_draw :: proc(
	list: ^render.Draw_List, m: ^Motion, p: Paint, colors: [3]render.Color, ring: ^Dust_Ring,
) {
	stroke := max(p.stroke, 1)
	for grain in ring.grains {
		if grain.born == {} || grain.life <= 0 {continue}
		age := f32(time.duration_seconds(time.tick_diff(grain.born, m.now)))
		if age < 0 || age >= grain.life {continue}
		f := 1 - age / grain.life
		twinkle := 0.55 + 0.45 * math.sin(2 * math.PI * unit(grain.seed, 6) + age * 25)
		pick := unit(grain.seed, 9)
		color := faded(colors[pick < 0.5 ? 0 : pick < 0.75 ? 1 : 2], math.pow(f, 1.2) * twinkle)
		at := grain.at + grain.velocity * (1 - math.exp(-2 * age)) / 2
		size := (0.8 + 1.4 * unit(grain.seed, 7)) * stroke * (0.6 + 0.4 * f)
		if unit(grain.seed, 8) < 0.3 {
			arm := size * 3.2
			_ = render.push_segment(list, at - [2]f32{arm, 0}, at + [2]f32{arm, 0}, 0.9 * stroke, color)
			_ = render.push_segment(list, at - [2]f32{0, arm}, at + [2]f32{0, arm}, 0.9 * stroke, color)
		} else {
			_ = render.push_rect(list, {
				rect = {at.x - size, at.y - size, 2 * size, 2 * size}, color = color, radius = size,
			})
		}
	}
}

// A jump: the cursor collapses where it was into a line and a point, with scanlines; a beam flashes along
// the path, from where it sets out through every place the cursor was sent to the target, with a bright
// packet riding it; scanlines close in on the target as the head forms there (jump_head). A jump that
// relays another has no cursor left to collapse, and its beam is lit from the start, so a run of jumps
// keeps a beam showing. A short move glides, with a fainter beam behind it along the path that drains
// into the head once it lands.
@(private)
teleport_draw :: proc(list: ^render.Draw_List, m: ^Motion, p: Paint, colors: [3]render.Color) {
	stroke := max(p.stroke, 1)
	strength := 0.3 + 0.7 * clamp(m.effects.strength, 0, 1)
	nodes: [render.RIBBON_POINTS_MAX]Node
	n, total := trail_nodes(m, p, &nodes)
	if !m.jump {
		if n >= 2 {beam_draw(list, nodes[:n], total, stroke, colors[0], {0, strength * remaining(m)}, 0.5)}
		return
	}
	k := m.progress
	beam: f32
	if m.relay {
		beam = 0.5 + 0.5 * clamp(k / JUMP_BEAM[1], 0, 1)
	} else {
		from := shape_box(p.shape, p.stroke, m.head_from)
		if leaving := clamp(k / JUMP_LEAVES, 0, 1); leaving < 1 {
			e := leaving * leaving
			w := from.width * (1 - 0.75 * e)
			h := max(from.height * math.pow(1 - e, 1.5), stroke)
			c := centre(from)
			_ = render.push_rect(list, {rect = {c.x - w / 2, c.y - h / 2, w, h}, color = p.color})
			scanlines_draw(list, m.head_from, 1 - leaving, colors[0], stroke)
		}
		beam = clamp((k - JUMP_BEAM[0]) / (JUMP_BEAM[1] - JUMP_BEAM[0]), 0, 1)
	}
	if beam > 0 && beam < 1 && n >= 2 {
		bell := math.sin(math.PI * beam)
		beam_draw(list, nodes[:n], total, stroke, colors[0], {bell * strength, bell * strength}, bell)
		q := beam < 0.5 ? 2 * beam * beam : 1 - 2 * (1 - beam) * (1 - beam)
		packet := node_at(nodes[:n], q * total)
		r := 2.4 * stroke
		_ = render.push_rect(list, {
			rect = {packet.x - r, packet.y - r, 2 * r, 2 * r}, color = faded(colors[1], bell), radius = r,
		})
	}
	if arriving := clamp((k - JUMP_ARRIVES) / (1 - JUMP_ARRIVES), 0, 1); arriving > 0 && arriving < 1 {
		scanlines_draw(list, m.target, arriving, colors[0], stroke)
	}
}

// A beam along `nodes`: a soft glow and a bright core in `color`, from opacity `alpha[0]` at the tail to
// `alpha[1]` at the head, `width` 0 at its thinnest and 1 at its widest.
@(private)
beam_draw :: proc(
	list: ^render.Draw_List, nodes: []Node, total, stroke: f32, color: render.Color, alpha: [2]f32,
	width: f32,
) {
	glow, core: [render.RIBBON_POINTS_MAX]render.Ribbon_Point
	for node, i in nodes {
		f := total > 0 ? node.along / total : 1
		a := alpha[0] + (alpha[1] - alpha[0]) * f
		glow[i] = {at = node.at, half_width = (2 + 2 * width) * stroke, color = faded(color, 0.18 * a)}
		core[i] = {at = node.at, half_width = (0.5 + width) * stroke, color = faded(color, 0.75 * a)}
	}
	_ = render.push_ribbon(list, glow[:len(nodes)], stroke)
	_ = render.push_ribbon(list, core[:len(nodes)])
}

// The point `along` pixels from the tail of `nodes`.
@(private)
node_at :: proc(nodes: []Node, along: f32) -> [2]f32 {
	for i in 1 ..< len(nodes) {
		a, b := nodes[i - 1], nodes[i]
		if along <= b.along {
			f := b.along > a.along ? (along - a.along) / (b.along - a.along) : 1
			return a.at + (b.at - a.at) * f
		}
	}
	return nodes[len(nodes) - 1].at
}

// Three lines across `cell`, spread over most of its height and wider than it at `k` 0, closing in on
// its middle and fading by `k` 1.
@(private)
scanlines_draw :: proc(list: ^render.Draw_List, cell: render.Rect, k: f32, color: render.Color, stroke: f32) {
	c := centre(cell)
	w := cell.width * (2.2 - 1.2 * k)
	for side in -1 ..= 1 {
		y := c.y + f32(side) * cell.height * 0.38 * (1 - k)
		_ = render.push_segment(list, {c.x - w / 2, y}, {c.x + w / 2, y}, stroke, faded(color, 0.7 * (1 - k)))
	}
}

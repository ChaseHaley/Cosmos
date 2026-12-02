package platform_headless_test

import "core:fmt"
import "core:os"
import "core:testing"
import "cosmos:input"
import "cosmos:platform"

@(private = "file")
platform_open :: proc(t: ^testing.T, p: ^platform.Platform, name: string) -> bool {
	id := fmt.tprintf("AIODev.Test.Headless.%s.%d", name, os.get_pid())
	return testing.expect_value(t, platform.init(p, id), platform.Init_Result.Primary)
}

@(private = "file")
open_window :: proc(t: ^testing.T, p: ^platform.Platform, width, height: i32) -> input.Window_Id {
	id, err := platform.window_create(p, {title = "test", width = width, height = height, inactive = true})
	testing.expect_value(t, err, platform.Error.None)
	return id
}

// Taken off the queue, so the next read sees only what follows.
@(private = "file")
drain :: proc(p: ^platform.Platform) -> []platform.Event {
	events, _ := platform.poll_events(p)
	return events
}

// The topmost window under a point wins, and raising one brings it to the top; a hidden one is
// never hit.
@(test)
window_at_point_follows_z_order :: proc(t: ^testing.T) {
	p: platform.Platform
	if !platform_open(t, &p, "ZOrder") {return}
	defer _ = platform.destroy(&p)
	bottom := open_window(t, &p, 400, 300)
	top := open_window(t, &p, 400, 300)
	testing.expect_value(t, platform.window_set_position(&p, bottom, 100, 100), platform.Error.None)
	testing.expect_value(t, platform.window_set_position(&p, top, 300, 200), platform.Error.None)

	hit, x, y, err := platform.window_at_point(&p, 350, 250)
	testing.expect_value(t, err, platform.Error.None)
	testing.expect_value(t, hit, top)
	testing.expect_value(t, x, i32(50))
	testing.expect_value(t, y, i32(50))
	hit, _, _, _ = platform.window_at_point(&p, 150, 150)
	testing.expect_value(t, hit, bottom)

	testing.expect_value(t, platform.window_show_raised(&p, bottom), platform.Error.None)
	hit, _, _, _ = platform.window_at_point(&p, 350, 250)
	testing.expect_value(t, hit, bottom)
	testing.expect_value(t, platform.window_hide(&p, bottom), platform.Error.None)
	hit, _, _, _ = platform.window_at_point(&p, 350, 250)
	testing.expect_value(t, hit, top)
	hit, _, _, _ = platform.window_at_point(&p, 5, 5)
	testing.expect_value(t, hit, input.Window_Id(0))
}

// Focusing a window takes focus from the one that had it, with an event for each.
@(test)
focus_moves_with_events :: proc(t: ^testing.T) {
	p: platform.Platform
	if !platform_open(t, &p, "Focus") {return}
	defer _ = platform.destroy(&p)
	a := open_window(t, &p, 200, 100)
	b := open_window(t, &p, 200, 100)
	testing.expect(t, !platform.window_is_focused(&p, a) && !platform.window_is_focused(&p, b))
	_ = drain(&p)
	testing.expect_value(t, platform.window_focus(&p, a), platform.Error.None)
	testing.expect_value(t, platform.window_focus(&p, b), platform.Error.None)
	testing.expect(t, platform.window_is_focused(&p, b) && !platform.window_is_focused(&p, a))
	focus := make([dynamic]platform.Focus_Event, context.temp_allocator)
	for e in drain(&p) {
		if f, ok := e.(platform.Focus_Event); ok {append(&focus, f)}
	}
	expected := []platform.Focus_Event{{a, true}, {a, false}, {b, true}}
	if testing.expect_value(t, len(focus), len(expected)) {
		for f, i in focus {testing.expect_value(t, f, expected[i])}
	}
	// The windows cascade, so this point is in both; focusing raised b above a.
	hit, _, _, _ := platform.window_at_point(&p, 40, 40)
	testing.expect_value(t, hit, b)
	testing.expect_value(t, platform.window_focus(&p, a), platform.Error.None)
	hit, _, _, _ = platform.window_at_point(&p, 40, 40)
	testing.expect_value(t, hit, a)
}

// Moving a window onto a display of another DPI reports the new DPI, as WM_DPICHANGED does, and its
// work area becomes that display.
@(test)
moving_between_displays_reports_dpi :: proc(t: ^testing.T) {
	p: platform.Platform
	if !platform_open(t, &p, "Dpi") {return}
	defer _ = platform.destroy(&p)
	displays := []platform.Display{{rect = {0, 0, 1920, 1080}, dpi = 96}, {rect = {1920, 0, 3840, 2160}, dpi = 192}}
	testing.expect_value(t, platform.set_displays(&p, displays), platform.Error.None)
	id := open_window(t, &p, 400, 300)
	testing.expect_value(t, platform.window_dpi(&p, id), u32(96))
	_ = drain(&p)
	testing.expect_value(t, platform.window_set_position(&p, id, 2400, 100), platform.Error.None)
	testing.expect_value(t, platform.window_dpi(&p, id), u32(192))
	got: []platform.Event = drain(&p)
	testing.expect_value(t, len(got), 1)
	if len(got) == 1 {testing.expect_value(t, got[0], platform.Event(platform.Dpi_Event{id, 192}))}
	testing.expect_value(t, platform.window_set_position(&p, id, 2500, 100), platform.Error.None)
	testing.expect_value(t, len(drain(&p)), 0)
	testing.expect_value(t, platform.primary_dpi(&p), u32(96))
	left, top, right, bottom, err := platform.window_work_area(&p, id)
	testing.expect_value(t, err, platform.Error.None)
	testing.expect_value(t, [4]i32{left, top, right, bottom}, [4]i32{1920, 0, 3840, 2160})
	_, _, _, _, err = platform.window_work_area(&p, input.Window_Id(9999))
	testing.expect_value(t, err, platform.Error.Invalid_Window)
}

// A change of the system's appearance arrives as one event carrying it; setting the same appearance again
// reports nothing.
@(test)
appearance_changes_arrive_once :: proc(t: ^testing.T) {
	p: platform.Platform
	if !platform_open(t, &p, "Appearance") {return}
	defer _ = platform.destroy(&p)
	_ = open_window(t, &p, 200, 100)
	_ = open_window(t, &p, 200, 100)
	testing.expect(t, platform.system_appearance(&p).dark, "the headless system is not dark")
	_ = drain(&p)
	light := platform.Appearance {
		high_contrast = true,
		accent        = [3]u8{0, 120, 212},
	}
	platform.set_system_appearance(&p, light)
	testing.expect_value(t, platform.system_appearance(&p), light)
	got := drain(&p)
	if testing.expect_value(t, len(got), 1) {
		testing.expect_value(t, got[0], platform.Event(platform.Appearance_Event{light}))
	}
	platform.set_system_appearance(&p, light)
	testing.expect_value(t, len(drain(&p)), 0)
}

// A window opens with the frame its description asks for, and window_set_dark changes it.
@(test)
window_frames_are_dark_or_light_per_window :: proc(t: ^testing.T) {
	p: platform.Platform
	if !platform_open(t, &p, "DarkFrame") {return}
	defer _ = platform.destroy(&p)
	dark, err := platform.window_create(&p, {width = 200, height = 100, inactive = true, dark = true})
	testing.expect_value(t, err, platform.Error.None)
	light := open_window(t, &p, 200, 100)
	testing.expect(t, platform.window_dark(&p, dark), "the window asked for dark opened light")
	testing.expect(t, !platform.window_dark(&p, light), "the default window opened dark")
	testing.expect_value(t, platform.window_set_dark(&p, dark, false), platform.Error.None)
	testing.expect_value(t, platform.window_set_dark(&p, light, true), platform.Error.None)
	testing.expect(t, !platform.window_dark(&p, dark) && platform.window_dark(&p, light))
	missing := platform.window_set_dark(&p, input.Window_Id(9999), true)
	testing.expect_value(t, missing, platform.Error.Invalid_Window)

	px := [?]u8{10, 20, 30, 255, 40, 50, 60, 255}
	platform.set_wallpaper(&p, {
		pixels     = px[:],
		width      = 2,
		height     = 1,
		position   = .Fill,
		path       = `C:\wallpaper.jpg`,
		background = {12, 34, 56},
	})
	saw_wallpaper_event := false
	for e in drain(&p) {
		if _, ok := e.(platform.Wallpaper_Event); ok {saw_wallpaper_event = true}
	}
	testing.expect(t, saw_wallpaper_event)
	wp, wp_err := platform.window_wallpaper(&p, light)
	defer platform.wallpaper_destroy(&wp)
	testing.expect_value(t, wp_err, platform.Error.None)
	testing.expect_value(t, wp.width, i32(2))
	testing.expect_value(t, wp.height, i32(1))
	testing.expect_value(t, wp.path, `C:\wallpaper.jpg`)
	testing.expect_value(t, len(wp.pixels), 8)
	mon, mon_err := platform.window_monitor_rect(&p, light)
	testing.expect_value(t, mon_err, platform.Error.None)
	testing.expect_value(t, mon, platform.Screen_Rect{0, 0, 1920, 1080})
	cli, cli_err := platform.window_client_screen_rect(&p, light)
	testing.expect_value(t, cli_err, platform.Error.None)
	testing.expect_value(t, cli.right - cli.left, i32(200))
	testing.expect_value(t, cli.bottom - cli.top, i32(100))
}

// The in-memory clipboard round-trips text with CRLF line breaks, as the Windows one stores them,
// and never touches the real clipboard.
@(test)
clipboard_round_trips_in_memory :: proc(t: ^testing.T) {
	p: platform.Platform
	if !platform_open(t, &p, "Clipboard") {return}
	defer _ = platform.destroy(&p)
	testing.expect(t, platform.clipboard_set_text(&p, "one\ntwo\r\nthree ✓"))
	text, ok := platform.clipboard_get_text(&p, context.temp_allocator)
	testing.expect(t, ok)
	testing.expect_value(t, text, "one\r\ntwo\r\nthree ✓")
	testing.expect(t, platform.clipboard_set_text(&p, ""))
	text, ok = platform.clipboard_get_text(&p, context.temp_allocator)
	testing.expect(t, ok)
	testing.expect_value(t, text, "")
}

// Many wakes before the loop polls produce one Wake_Event, and a pending wake ends a wait at once.
@(test)
wakes_coalesce :: proc(t: ^testing.T) {
	p: platform.Platform
	if !platform_open(t, &p, "Wake") {return}
	defer _ = platform.destroy(&p)
	_ = drain(&p)
	for _ in 0 ..< 5 {testing.expect_value(t, platform.wake(&p), platform.Error.None)}
	signaled, err := platform.wait_events(&p, 60_000, nil)
	testing.expect_value(t, err, platform.Error.None)
	testing.expect_value(t, signaled, -1)
	wakes := 0
	for e in drain(&p) {
		if _, ok := e.(platform.Wake_Event); ok {wakes += 1}
	}
	testing.expect_value(t, wakes, 1)
	testing.expect_value(t, len(drain(&p)), 0)
}

// Synthesized keys type with the US layout whatever the machine's layout is, and carry real
// virtual-key and scan codes for ConPTY's win32-input mode.
@(test)
keys_type_with_the_us_layout :: proc(t: ^testing.T) {
	buffer: [16]u8
	e, err := platform.synthesize_key(1, .Q, {.Shift}, true, buffer[:])
	testing.expect_value(t, err, platform.Error.None)
	testing.expect_value(t, e.text, "Q")
	testing.expect_value(t, e.unshifted, 'q')
	testing.expect_value(t, e.native.vk, u16(0x51))
	testing.expect_value(t, e.native.scan_code, u16(0x10))
	e, err = platform.synthesize_key(1, .Semicolon, {}, true, buffer[:])
	testing.expect_value(t, err, platform.Error.None)
	testing.expect_value(t, e.text, ";")
}

// Each dialog takes the next scripted answer, which may hold many paths or none, and the record keeps the
// options the app asked with.
@(test)
file_dialogs_answer_from_the_script_in_order :: proc(t: ^testing.T) {
	p: platform.Platform
	if !platform_open(t, &p, "FilePick") {return}
	defer _ = platform.destroy(&p)
	window := open_window(t, &p, 400, 300)
	testing.expect_value(t, platform.file_pick_script(&p, `C:\clips\a.mp4`, `C:\clips\b.mp4`), platform.Error.None)
	testing.expect_value(t, platform.file_pick_script(&p), platform.Error.None)
	filters := []platform.File_Filter{{"Videos", "*.mp4;*.mkv"}, {"All files", "*.*"}}
	many := platform.file_pick_start(&p, window, {mode = .Open_Many, filters = filters, directory = `C:\clips`})
	if !testing.expect(t, many != nil) {return}
	defer platform.file_pick_destroy(many)
	paths, finished := platform.file_pick_finished(many)
	testing.expect(t, finished)
	testing.expect(t, len(paths) == 2 && paths[0] == `C:\clips\a.mp4` && paths[1] == `C:\clips\b.mp4`)
	options := platform.File_Pick_Options {
		mode = .Save, file_name = "cut.mp4", default_extension = "mp4",
	}
	save := platform.file_pick_start(&p, window, options)
	if !testing.expect(t, save != nil) {return}
	defer platform.file_pick_destroy(save)
	paths, finished = platform.file_pick_finished(save)
	testing.expect(t, finished && len(paths) == 0, "the second answer cancels")
	records := p.record.file_picks[:]
	if !testing.expect_value(t, len(records), 2) {return}
	testing.expect_value(t, records[0].options.mode, platform.File_Pick_Mode.Open_Many)
	testing.expect(t, len(records[0].options.filters) == 2 && records[0].options.filters[1].pattern == "*.*")
	testing.expect_value(t, records[0].options.directory, `C:\clips`)
	testing.expect_value(t, len(records[0].paths), 2)
	testing.expect_value(t, records[1].options.file_name, "cut.mp4")
	testing.expect_value(t, records[1].options.default_extension, "mp4")
}

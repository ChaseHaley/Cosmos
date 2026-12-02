package theme_test

import "cosmos:testkit"
import "cosmos:theme"
import "core:encoding/json"
import "core:strings"
import "core:testing"

@(test)
schema_tracks_the_token_catalogue :: proc(t: ^testing.T) {
	text, ok := theme.schema_text()
	testing.expect(t, ok)
	defer delete(text)
	value, error := json.parse(text, spec = .JSON)
	testing.expect_value(t, error, json.Error.None)
	defer json.destroy_value(value)
	colors := value.(json.Object)["properties"].(json.Object)["colors"].(json.Object)
	tokens := colors["properties"].(json.Object)
	testing.expect_value(t, len(tokens), len(theme.TOKENS))
	for info in theme.TOKENS {testing.expect(t, info.key in tokens, info.key)}
	checked_in := ""
	for file in testkit.BUNDLED_THEMES {
		if file.name == "theme.schema.json" {checked_in = string(file.data)}
	}
	testing.expect_value(t, checked_in, text)
}

@(test)
every_bundled_theme_parses_without_links_and_differs_from_the_default :: proc(t: ^testing.T) {
	count := 0
	for file in testkit.BUNDLED_THEMES {
		if !strings.has_suffix(file.name, ".theme.json") {continue}
		count += 1
		layer, issue := theme.file_parse(string(file.data))
		testing.expect_value(t, issue, "")
		testing.expect(t, layer.linked == {}, file.name)
		testing.expect(t, layer.external, file.name)
		resolved := theme.resolve(nil, &layer)
		if layer.id != theme.DEFAULT_ID {testing.expect(t, resolved != theme.default(), file.name)}
	}
	testing.expect(t, count >= 20)
}

@(test)
a_follower_takes_its_target_and_moves_with_it :: proc(t: ^testing.T) {
	base := theme.Layer {
		id = "base",
	}
	base.colors[.Accent] = {10, 20, 30, 255}
	base.overrides += {.Accent}
	child := theme.Layer {
		id   = "child",
		base = "base",
	}
	value, problem := theme.value_parse(.Cursor_Text, "accent", .Strict)
	testing.expect_value(t, problem, theme.Value_Problem.None)
	testing.expect(t, value.linked)
	child.linked += {.Cursor_Text}
	child.target[.Cursor_Text] = value.target
	child.overrides += {.Cursor_Text}
	layers := []theme.Layer{base, child}
	resolved := theme.resolve(layers, &layers[1])
	testing.expect_value(t, resolved.colors[.Cursor_Text], theme.Color{10, 20, 30, 255})
	testing.expect_value(t, resolved.colors[.Accent], theme.Color{10, 20, 30, 255})
}

@(test)
a_loop_of_followers_names_itself_and_falls_back :: proc(t: ^testing.T) {
	layer := theme.Layer {
		id = "loop",
	}
	layer.linked += {.Accent, .Border}
	layer.target[.Accent] = .Border
	layer.target[.Border] = .Accent
	layer.overrides += {.Accent, .Border}
	resolved, loop := theme.resolve_checked(nil, &layer)
	testing.expect_value(t, loop, "accent -> border -> accent")
	fallback := theme.default()
	testing.expect_value(t, resolved.colors[.Accent], fallback.colors[.Accent])
	testing.expect(t, .Accent not_in resolved.linked)
}

@(test)
cursor_trail_colors_follow_the_cursor_information_and_success :: proc(t: ^testing.T) {
	layer := theme.Layer {
		id = "custom",
	}
	layer.colors[.Info] = {1, 2, 3, 255}
	layer.colors[.Success] = {4, 5, 6, 255}
	layer.overrides += {.Info, .Success}
	resolved := theme.resolve(nil, &layer)
	_, set := theme.cursor_trail(resolved)
	testing.expect(t, !set)
	testing.expect_value(t, resolved.colors[.Cursor_Trail_2], theme.Color{1, 2, 3, 255})
	testing.expect_value(t, resolved.colors[.Cursor_Trail_3], theme.Color{4, 5, 6, 255})

	// The trail may follow a color that always has one, but being optional, nothing follows it.
	value, problem := theme.value_parse(.Cursor_Trail, "accent", .Strict)
	testing.expect_value(t, problem, theme.Value_Problem.None)
	layer.linked += {.Cursor_Trail}
	layer.target[.Cursor_Trail] = value.target
	layer.overrides += {.Cursor_Trail}
	resolved = theme.resolve(nil, &layer)
	color, followed := theme.cursor_trail(resolved)
	testing.expect(t, followed)
	testing.expect_value(t, color, resolved.colors[.Accent].rgb)
	_, optional := theme.value_parse(.Cursor_Trail_2, "cursor_trail", .Strict)
	testing.expect_value(t, optional, theme.Value_Problem.Optional_Link)
}

@(test)
values_refuse_what_cannot_be_followed :: proc(t: ^testing.T) {
	_, self := theme.value_parse(.Accent, "accent", .Strict)
	testing.expect_value(t, self, theme.Value_Problem.Self_Link)
	_, optional := theme.value_parse(.Accent, "cursor", .Strict)
	testing.expect_value(t, optional, theme.Value_Problem.Optional_Link)
	_, unknown := theme.value_parse(.Accent, "no_such_color", .Strict)
	testing.expect_value(t, unknown, theme.Value_Problem.Unknown_Link)
	_, invalid := theme.value_parse(.Accent, "#12", .Strict)
	testing.expect_value(t, invalid, theme.Value_Problem.Invalid)
}

@(test)
a_written_file_reads_back_as_the_same_theme :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("tokyonight-storm")
	source.linked += {.Cursor_Text}
	source.target[.Cursor_Text] = .Accent
	text, ok := theme.file_text("round-trip", source, "Round trip", neovim = {colorscheme = "tokyonight"})
	testing.expect(t, ok)
	defer delete(text)
	layer, issue := theme.file_parse(text)
	testing.expect_value(t, issue, "")
	testing.expect_value(t, layer.id, "round-trip")
	testing.expect_value(t, layer.name, "Round trip")
	testing.expect_value(t, layer.neovim.colorscheme, "tokyonight")
	testing.expect(t, .Cursor_Text in layer.linked)
	resolved := theme.resolve(nil, &layer)
	testing.expect_value(t, resolved.colors[.Cursor_Text], resolved.colors[.Accent])
	testing.expect_value(t, resolved.colors[.Window], source.colors[.Window])
}

@(test)
ids_follow_the_family_grammar :: proc(t: ^testing.T) {
	testing.expect(t, theme.id_valid("studio-dark"))
	testing.expect(t, theme.id_valid("a_1"))
	testing.expect(t, !theme.id_valid(""))
	testing.expect(t, !theme.id_valid("-lead"))
	testing.expect(t, !theme.id_valid("Upper"))
	testing.expect(t, !theme.id_valid(strings.repeat("a", theme.ID_MAX_LENGTH + 1, context.temp_allocator)))
	testing.expect_value(t, theme.legacy_base("studio-light"), "studio-light")
	testing.expect_value(t, theme.legacy_base("tokyonight-moon-light"), "tokyonight-day")
}

// A light system's default is the bundled light theme, and the default stays the dark one.
@(test)
the_light_default_is_the_bundled_light_theme :: proc(t: ^testing.T) {
	light := theme.default(dark = false)
	testing.expect(t, light.light, "the light default has a dark window")
	testing.expect(t, !theme.default().light, "the default is not dark")
	found := false
	for file in testkit.BUNDLED_THEMES {
		if file.name != "studio-light.theme.json" {continue}
		found = true
		bundled, issue := theme.from_text(string(file.data))
		testing.expect_value(t, issue, "")
		testing.expect_value(t, light.colors[.Window], bundled.colors[.Window])
		testing.expect_value(t, light.colors[.Accent], bundled.colors[.Accent])
	}
	testing.expect(t, found, "studio-light is not bundled")
}

@(test)
glass_files_parse_what_they_set :: proc(t: ^testing.T) {
	full, issue := theme.file_parse(
		`{"version": 1, "id": "full", "colors": {}, "glass": {"brightness": 40, "softness": 70, "frost": 60}}`,
	)
	testing.expect_value(t, issue, "")
	testing.expect(t, full.glass.on)
	testing.expect_value(t, full.glass.brightness, 40)
	testing.expect_value(t, full.glass.softness, 70)
	testing.expect_value(t, full.glass.frost, 60)
	expect_set := bit_set[theme.Glass_Field]{.On, .Brightness, .Softness, .Frost}
	testing.expect(t, full.glass_set == expect_set)

	partial, partial_issue := theme.file_parse(
		`{"version": 1, "id": "partial", "colors": {}, "glass": {"frost": 60}}`,
	)
	testing.expect_value(t, partial_issue, "")
	testing.expect(t, partial.glass.on)
	testing.expect(t, .On in partial.glass_set && .Frost in partial.glass_set)
	testing.expect(t, .Brightness not_in partial.glass_set && .Softness not_in partial.glass_set)
	testing.expect_value(t, partial.glass.frost, 60)
	testing.expect_value(t, partial.glass.brightness, theme.GLASS_BRIGHTNESS_DEFAULT)
	testing.expect_value(t, partial.glass.softness, theme.GLASS_SOFTNESS_DEFAULT)

	off, off_issue := theme.file_parse(
		`{"version": 1, "id": "off", "colors": {}, "glass": false}`,
	)
	testing.expect_value(t, off_issue, "")
	testing.expect(t, !off.glass.on)
	testing.expect(t, off.glass_set == bit_set[theme.Glass_Field]{.On})

	none, none_issue := theme.file_parse(`{"version": 1, "id": "none", "colors": {}}`)
	testing.expect_value(t, none_issue, "")
	testing.expect(t, !none.glass.on)
	testing.expect(t, card(none.glass_set) == 0)
}

@(test)
glass_refuses_what_it_cannot_read :: proc(t: ^testing.T) {
	forms := []string {
		`true`,
		`5`,
		`"on"`,
		`{"brightness": 101}`,
		`{"softness": -1}`,
		`{"frost": 9}`,
		`{"frost": 101}`,
		`{"brightness": 55.5}`,
		`{"frost": "35"}`,
		`{"gloss": 35}`,
	}
	for form in forms {
		text := strings.concatenate(
			[]string{`{"version": 1, "id": "bad", "colors": {}, "glass": `, form, "}"},
			context.temp_allocator,
		)
		_, issue := theme.file_parse(text)
		testing.expect(t, issue != "", form)
	}
}

@(test)
glass_flows_down_the_base_chain :: proc(t: ^testing.T) {
	base := theme.Layer {
		id = "base-glass",
	}
	base.glass = theme.Glass{on = true, brightness = 70, softness = 80, frost = 50}
	base.glass_set = {.On, .Brightness, .Softness, .Frost}
	child := theme.Layer {
		id   = "child",
		base = "base-glass",
	}
	child.glass.frost = 20
	child.glass_set = {.Frost}
	layers := []theme.Layer{base, child}
	resolved := theme.resolve(layers, &layers[1])
	testing.expect(t, resolved.glass.on)
	testing.expect_value(t, resolved.glass.brightness, 70)
	testing.expect_value(t, resolved.glass.softness, 80)
	testing.expect_value(t, resolved.glass.frost, 20)

	off := theme.Layer {
		id   = "off",
		base = "base-glass",
	}
	off.glass_set = {.On}
	layers = []theme.Layer{base, off}
	resolved = theme.resolve(layers, &layers[1])
	testing.expect(t, !resolved.glass.on)

	plain := theme.Layer {
		id = "plain",
	}
	resolved = theme.resolve(nil, &plain)
	testing.expect(t, !resolved.glass.on)
	testing.expect_value(t, resolved.glass.brightness, theme.GLASS_BRIGHTNESS_DEFAULT)
	testing.expect_value(t, resolved.glass.softness, theme.GLASS_SOFTNESS_DEFAULT)
	testing.expect_value(t, resolved.glass.frost, theme.GLASS_FROST_DEFAULT)
}

@(test)
a_written_file_carries_glass :: proc(t: ^testing.T) {
	layer, issue := theme.file_parse(
		`{"version": 1, "id": "glass-write", "colors": {},` +
		`"glass": {"brightness": 45, "softness": 65, "frost": 25}}`,
	)
	testing.expect_value(t, issue, "")
	resolved := theme.resolve(nil, &layer)
	text, ok := theme.file_text("glass-write", resolved)
	testing.expect(t, ok)
	defer delete(text)
	written, written_issue := theme.file_parse(text)
	testing.expect_value(t, written_issue, "")
	testing.expect(t, written.glass.on)
	testing.expect_value(t, written.glass.brightness, 45)
	testing.expect_value(t, written.glass.softness, 65)
	testing.expect_value(t, written.glass.frost, 25)

	off := theme.Layer {
		id = "off-glass",
	}
	off.glass_set = {.On}
	off_text, off_ok := theme.file_text(
		"off-glass",
		theme.resolve(nil, &off),
		glass = off.glass,
		glass_set = off.glass_set,
	)
	testing.expect(t, off_ok)
	defer delete(off_text)
	testing.expect(t, strings.contains(off_text, "\"glass\": false"))
	off_written, off_issue := theme.file_parse(off_text)
	testing.expect_value(t, off_issue, "")
	testing.expect(t, !off_written.glass.on)
	testing.expect(t, off_written.glass_set == bit_set[theme.Glass_Field]{.On})

	plain_text, plain_ok := theme.file_text("plain", theme.default())
	testing.expect(t, plain_ok)
	defer delete(plain_text)
	testing.expect(t, !strings.contains(plain_text, "\"glass\""))
}

@(test)
the_studio_glass_theme_is_bundled :: proc(t: ^testing.T) {
	found := false
	for file in testkit.BUNDLED_THEMES {
		if file.name != "studio-glass.theme.json" {continue}
		found = true
		layer, issue := theme.file_parse(string(file.data))
		testing.expect_value(t, issue, "")
		testing.expect_value(t, layer.id, "studio-glass")
		testing.expect_value(t, layer.name, "Studio Glass")
		testing.expect(t, layer.glass.on)
		testing.expect_value(t, layer.glass.brightness, theme.GLASS_BRIGHTNESS_DEFAULT)
		testing.expect_value(t, layer.glass.softness, theme.GLASS_SOFTNESS_DEFAULT)
		testing.expect_value(t, layer.glass.frost, theme.GLASS_FROST_DEFAULT)
		resolved := theme.resolve(nil, &layer)
		testing.expect(t, resolved.glass.on)
		testing.expect_value(t, resolved.colors[.Accent], resolved.colors[.Text])
		testing.expect_value(t, resolved.colors[.Accent_Text], resolved.colors[.Window])
	}
	testing.expect(t, found, "studio-glass is not bundled")
}

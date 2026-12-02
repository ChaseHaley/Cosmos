package theme

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"

FILE_MAX_BYTES :: 64 * 1024
FILE_SIZE_NOTICE :: "Theme file exceeds 64 KiB."

// The top-level fields of a theme file, in the order the schema lists them.
Field :: enum {
	Schema,
	Version,
	Id,
	Name,
	Author,
	Description,
	Base,
	Neovim,
	Glass,
	Colors,
}

Field_Kind :: enum {
	String,
	// The format version, which must be 1.
	Version,
	// The neovim object, checked by neovim_parse.
	Neovim,
	// The glass object or false, checked by glass_parse.
	Glass,
	// The colors object, checked token by token.
	Colors,
}

Field_Info :: struct {
	key:      string,
	kind:     Field_Kind,
	required: bool,
}

// What file_parse accepts and schema_text describes at the top level of a theme file.
@(rodata)
FIELDS := [Field]Field_Info {
	.Schema      = {key = "$schema", kind = .String},
	.Version     = {key = "version", kind = .Version, required = true},
	.Id          = {key = "id", kind = .String, required = true},
	.Name        = {key = "name", kind = .String},
	.Author      = {key = "author", kind = .String},
	.Description = {key = "description", kind = .String},
	.Base        = {key = "base", kind = .String},
	.Neovim      = {key = "neovim", kind = .Neovim},
	.Glass       = {key = "glass", kind = .Glass},
	.Colors      = {key = "colors", kind = .Colors, required = true},
}

@(private)
field_find :: proc(key: string) -> (Field_Info, bool) {
	for info in FIELDS {if info.key == key {return info, true}}
	return {}, false
}

// Reads the `glass` property of a theme file: an object that turns glass on and sets the levels it
// lists, or false that turns it off over a glass base. `set` names the fields the property sets, so
// the others come from the base chain; `issue` is temporary.
@(private, require_results)
glass_parse :: proc(value: json.Value) -> (glass: Glass, set: bit_set[Glass_Field], issue: string) {
	if flag, is_flag := value.(json.Boolean); is_flag {
		if flag {return {}, {}, "Glass must be an object or false."}
		return Glass{}, bit_set[Glass_Field]{.On}, ""
	}
	object, is_object := value.(json.Object)
	if !is_object {return {}, {}, "Glass must be an object or false."}
	glass = GLASS_DEFAULTS
	glass.on = true
	set = {.On}
	for key, entry in object {
		low, high := 0, 100
		switch key {
		case "brightness":
			glass.brightness, issue = glass_level(entry, key, low, high)
			if issue == "" {set += {.Brightness}}
		case "softness":
			glass.softness, issue = glass_level(entry, key, low, high)
			if issue == "" {set += {.Softness}}
		case "frost":
			low = 10
			glass.frost, issue = glass_level(entry, key, low, high)
			if issue == "" {set += {.Frost}}
		case:
			return {}, {}, fmt.tprintf("Unknown glass field: %s", key)
		}
		if issue != "" {return {}, {}, issue}
	}
	return
}

// One glass level, a whole percent within `low`..`high`; anything else is an issue.
@(private, require_results)
glass_level :: proc(value: json.Value, key: string, low, high: int) -> (level: int, issue: string) {
	number, is_number := value.(json.Float)
	if !is_number {return 0, fmt.tprintf("Glass %s must be a whole number.", key)}
	if number < f64(low) || number > f64(high) {
		return 0, fmt.tprintf("Glass %s must be between %d and %d.", key, low, high)
	}
	level = int(number)
	if number != f64(level) {return 0, fmt.tprintf("Glass %s must be a whole number.", key)}
	return
}

@(require_results)
file_parse :: proc(text: string) -> (theme: Layer, issue: string) {
	if len(text) > FILE_MAX_BYTES {return {}, FILE_SIZE_NOTICE}
	lexer := json.make_tokenizer(text, .JSON)
	depth, completed := 0, false
	previous := json.Token_Kind.Invalid
	for {
		token, token_error := json.get_token(&lexer)
		if token.kind == .EOF {break}
		if token_error != .None {return {}, "Invalid JSON theme file."}
		if completed {return {}, "Unexpected content after theme object."}
		if token.kind == .Open_Brace || token.kind == .Open_Bracket {depth += 1}
		if depth > 4 {return {}, "Theme JSON nesting is too deep."}
		if token.kind == .Close_Brace || token.kind == .Close_Bracket {
			if previous == .Comma {return {}, "Trailing commas are not valid JSON."}
			depth -= 1
			if depth == 0 {completed = true}
		}
		if token.kind == .String && token.text == `""` &&
		   (previous == .Open_Brace || previous == .Comma) {return {}, "Empty theme keys are invalid."}
		previous = token.kind
	}
	value, error := json.parse(text, spec = .JSON, allocator = context.temp_allocator)
	if error != .None {return {}, "Invalid JSON theme file."}
	defer json.destroy_value(value, context.temp_allocator)
	object, object_ok := value.(json.Object)
	if !object_ok {return {}, "Expected a theme object."}
	for key, entry in object {
		info, known := field_find(key)
		if !known {return {}, fmt.tprintf("Unknown theme field: %s", key)}
		switch info.kind {
		case .String:
			if _, ok := entry.(json.String); !ok {return {}, "Theme metadata must be strings."}
		case .Version:
			if version, ok := entry.(json.Float); !ok || version != 1 {
				return {}, "Expected theme version 1."
			}
		case .Colors, .Neovim, .Glass:
		}
	}
	id, id_ok := object["id"].(json.String)
	version, version_ok := object["version"].(json.Float)
	colors, colors_ok := object["colors"].(json.Object)
	if !id_ok || !id_valid(string(id)) {return {}, "Invalid theme ID."}
	if !version_ok || version != 1 {return {}, "Expected theme version 1."}
	if !colors_ok {return {}, "Expected a colors object."}
	if base, has_base := object["base"].(json.String); has_base {
		if !id_valid(string(base)) {return {}, "Invalid base theme ID."}
		// Temporary like the ID below.
		cloned, clone_error := strings.clone(legacy_base(string(base)), context.temp_allocator)
		if clone_error != nil {return {}, "Could not allocate base theme ID."}
		theme.base = cloned
	}
	if name, has_name := object["name"].(json.String); has_name && name != "" {
		cloned, clone_error := strings.clone(string(name), context.temp_allocator)
		if clone_error != nil {return {}, "Could not allocate theme name."}
		theme.name = cloned
	}
	for key, entry in colors {
		token, known := token_find(key)
		if !known {return {}, fmt.tprintf("Unknown theme color: %s", key)}
		color_text, ok := entry.(json.String)
		if !ok {return {}, fmt.tprintf("Expected a color string for %s", key)}
		value, problem := value_parse(token, string(color_text), .Strict)
		if problem != .None {
			if clause := link_issue(token, string(color_text), problem); clause != "" {
				return {}, fmt.tprintf("Invalid theme color: %s, %s", key, clause)
			}
			return {}, fmt.tprintf("Invalid theme color: %s", key)
		}
		theme.colors[token] = value.color
		if value.linked {theme.linked += {token}; theme.target[token] = value.target}
		theme.overrides += {token}
	}
	if loop := loop_text(theme.linked, &theme.target); loop != "" {
		return {}, fmt.tprintf("Theme colors follow each other in a loop: %s", loop)
	}
	if neovim, has_neovim := object["neovim"]; has_neovim {
		neovim_theme, neovim_issue := neovim_parse(neovim)
		if neovim_issue != "" {return {}, neovim_issue}
		theme.neovim = neovim_theme
	}
	if glass, has_glass := object["glass"]; has_glass {
		parsed, set, glass_issue := glass_parse(glass)
		if glass_issue != "" {return {}, glass_issue}
		theme.glass, theme.glass_set = parsed, set
	}
	// The caller consumes these temporary IDs before the next scratch reset.
	cloned, clone_error := strings.clone(string(id), context.temp_allocator)
	if clone_error != nil {return {}, "Could not allocate theme ID."}
	theme.id = cloned
	theme.base_set, theme.external = true, true
	return
}

// The bundled themes beside the running executable, in its `themes` folder. Temporary.
@(require_results)
bundled_directory :: proc() -> string {
	path, error := os.get_executable_directory(context.temp_allocator)
	if error != nil {return ""}
	return fmt.tprintf("%s/themes", path)
}

// The glass property at the top level: the object when the theme has glass on, false when a layer sets
// glass off over a glass base, and nothing when a complete file has no glass, since without a base it
// cannot inherit any.
@(private, require_results)
glass_write :: proc(b: ^strings.Builder, glass: Glass, set: bit_set[Glass_Field]) -> bool {
	if glass.on {
		return write_parts(
			b,
			"  \"glass\": {\n",
			fmt.tprintf("    \"brightness\": %d,\n", glass.brightness),
			fmt.tprintf("    \"softness\": %d,\n", glass.softness),
			fmt.tprintf("    \"frost\": %d\n", glass.frost),
			"  },\n",
		) == nil
	}
	if .On in set {return write_parts(b, "  \"glass\": false,\n") == nil}
	return true
}

// A complete theme file: every color of `theme` in token order, so it needs no base. A color that
// follows another is written as that color's key. Empty metadata is left out, and so is `neovim`
// without a colorscheme. `glass` and `glass_set` are a layer's glass when the caller has one; without
// them the resolved theme's own glass is written when it is on.
@(require_results)
file_text :: proc(
	id: string,
	theme: Theme,
	name := "",
	description := "",
	neovim := Neovim{},
	glass: Maybe(Glass) = nil,
	glass_set: bit_set[Glass_Field] = {},
	allocator := context.allocator,
) -> (
	string,
	bool,
) {
	if !id_valid(id) {return "", false}
	builder, error := strings.builder_make(context.temp_allocator)
	if error != nil {return "", false}
	defer strings.builder_destroy(&builder)
	if write_parts(&builder, "{\n  \"$schema\": \"./theme.schema.json\",\n  \"version\": 1,\n") != nil ||
	   !write_json_string(&builder, "  ", "id", id, ",\n") {return "", false}
	if name != "" && !write_json_string(&builder, "  ", "name", name, ",\n") {return "", false}
	if description != "" && !write_json_string(&builder, "  ", "description", description, ",\n") {
		return "", false
	}
	if !neovim_write(&builder, neovim) {return "", false}
	layer_glass := theme.glass
	if given, has_glass := glass.?; has_glass {layer_glass = given}
	if !glass_write(&builder, layer_glass, glass_set) {return "", false}
	if write_parts(&builder, "  \"colors\": {\n") != nil {return "", false}
	for info, token in TOKENS {
		separator := token == max(Token) ? "\n" : ",\n"
		linked := token in theme.linked
		value := value_text(token, {theme.colors[token], theme.target[token], linked})
		if !write_json_string(&builder, "    ", info.key, value, separator) {return "", false}
	}
	if write_parts(&builder, "  }\n}\n") != nil {return "", false}
	text, clone_error := strings.clone(strings.to_string(builder), allocator)
	return text, clone_error == nil
}

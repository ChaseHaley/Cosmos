package platform

import "cosmos:input"

// Chooses the backend at compile time: the Win32 one (`*_windows.odin`), or with
// -define:COSMOS_HEADLESS=true one that opens no window (WORK-349). Each backend file wraps its
// declarations in `when`, so release builds hold only the Win32 code and dispatch nothing at run time.
HEADLESS :: #config(COSMOS_HEADLESS, false)

Init_Result :: enum {
	Failed,
	Primary,
	Secondary,
}
Error :: enum {
	None,
	Invalid_Argument,
	Not_Initialized,
	Invalid_Window,
	Out_Of_Memory,
	Os,
	Queue_Full,
	// A service failed to start earlier and is not tried again.
	Unavailable,
}
// `dark` asks for the immersive dark frame; Windows that cannot draw one keeps the light frame.
Window_Desc :: struct {
	title:            string,
	width, height:    i32,
	hidden, inactive: bool,
	tabbed_title_bar: bool,
	dark:             bool,
}
// The system's appearance: whether apps should be dark, whether high contrast is on, and the accent
// colour as RGB, none when Windows records none.
Appearance :: struct {
	dark, high_contrast: bool,
	accent:              Maybe([3]u8),
}
// The window's own caption buttons, in their order from the left at the right edge of the title bar.
Caption_Button :: enum u8 {
	Minimize,
	Maximize,
	Close,
}
// Title bar geometry in 96-DPI pixels. The native hit test and the drawn caption both read it, so the
// buttons Windows reports and the buttons the app draws stay the same.
TITLE_BAR_HEIGHT :: 40
CAPTION_BUTTON_WIDTH :: 46
CAPTION_WIDTH :: CAPTION_BUTTON_WIDTH * len(Caption_Button)
// A window's restored rectangle in workspace coordinates, and whether it is maximized over it.
Window_Placement :: struct {
	left, top, right, bottom: i32,
	maximized:                bool,
}
// Names the target a notification click reports back; 0 means no target.
Notification_Token :: distinct u32
// Who Windows names as a notification's sender. The first notification_show registers it: the
// AppUserModelID on a Start menu shortcut to this executable and under HKCU\Software\Classes, with the
// display name and a sender image written from the executable's RCDATA resource 2 (a PNG) into the folder
// named here under %LOCALAPPDATA%. A legacy shortcut, when named, is deleted if it still points here.
Notification_Identity :: struct {
	app_user_model_id:    string,
	display_name:         string,
	icon_folder:          string,
	shortcut_name:        string,
	legacy_shortcut_name: string,
}
// Taskbar button progress. Paused and Error tint the bar; Indeterminate has no value.
Progress_State :: enum {
	None,
	Indeterminate,
	Normal,
	Paused,
	Error,
}
Cursor_Shape :: enum {
	Arrow,
	Text,
	Hand,
	Resize_Horizontal,
	Resize_Vertical,
	Resize_Northwest_Southeast,
	Resize_Northeast_Southwest,
	Resize_All,
	Hidden,
}
Tray_Menu_Item :: struct {
	id:                  u32,
	title:               string,
	disabled, separator: bool,
}
Resize_Event :: struct {
	window:        input.Window_Id,
	width, height: i32,
}
Dpi_Event :: struct {
	window: input.Window_Id,
	dpi:    u32,
}
Focus_Event :: struct {
	window:  input.Window_Id,
	focused: bool,
}
Mouse_Leave_Event :: struct {
	window: input.Window_Id,
}
Capture_Lost_Event :: struct {
	window: input.Window_Id,
}
Close_Request_Event :: struct {
	window: input.Window_Id,
}
Tray_Event :: struct {}
Tray_Menu_Event :: struct {
	id: u32,
}
// A click on a native notification raised by tray_notify, carrying back the token it was given.
Tray_Notification_Event :: struct {
	token: Notification_Token,
}
Notification_Error_Event :: struct {
	code: u32,
}
// Where a drag of files from the shell is over a window: it entered, moved to a point or left. Windows sends
// these while the pointer is held, before the drop that follows or the leave that cancels it.
Files_Drag_Phase :: enum u8 {
	Enter,
	Over,
	Leave,
}
// A drag of files over a window, at a point of its client area; Leave carries none.
Files_Drag_Event :: struct {
	window: input.Window_Id,
	phase:  Files_Drag_Phase,
	x, y:   i32,
}
// Files dropped from the shell at a point of the window's client area. `paths` joins every full path with
// '\n', which a file name cannot hold, and lives in the event queue's text storage until the next poll.
Files_Drop_Event :: struct {
	window: input.Window_Id,
	x, y:   i32,
	paths:  string,
}
Activate_Request_Event :: struct {}
Settings_Event :: struct {}
// A screen rectangle in virtual-desktop pixels; right and bottom are exclusive.
Screen_Rect :: struct {
	left, top, right, bottom: i32,
}
// How Windows places a desktop wallpaper image on a monitor (matches DESKTOP_WALLPAPER_POSITION).
Wallpaper_Position :: enum u8 {
	Center  = 0,
	Tile    = 1,
	Stretch = 2,
	Fit     = 3,
	Fill    = 4,
	Span    = 5,
}
// The desktop wallpaper behind a window's monitor: decoded premultiplied RGBA pixels (empty when the
// desktop uses only a solid color), its dimensions, the placement bounds in virtual-desktop pixels,
// Windows' placement mode, and the solid desktop background RGB color. `live` is true when the pixels
// are a capture of a live wallpaper app's desktop, which draws over the configured wallpaper file; the
// capture then holds only this monitor, Stretch places it, and `path` is empty.
Wallpaper :: struct {
	pixels:     []u8,
	width:      i32,
	height:     i32,
	bounds:     Screen_Rect,
	path:       string,
	position:   Wallpaper_Position,
	background: [3]u8,
	live:       bool,
}
// Frees the pixel buffer and path owned by `wallpaper`.
wallpaper_destroy :: proc(wallpaper: ^Wallpaper, allocator := context.allocator) {
	delete(wallpaper.pixels, allocator)
	delete(wallpaper.path, allocator)
	wallpaper^ = {}
}
// The system's appearance changed; one event per change, whatever number of windows the app has.
Appearance_Event :: struct {
	appearance: Appearance,
}
// The user's desktop wallpaper changed (WM_SETTINGCHANGE SPI_SETDESKWALLPAPER).
Wallpaper_Event :: struct {}
Wake_Event :: struct {}
Webview_Event :: struct {}
Window_Moved_Event :: struct {
	window: input.Window_Id,
}
// A window's accessibility tree is how screen readers and other assistive technologies learn what the
// app draws. The app describes it as a flat list of nodes with window_access_set, every frame it draws.
//
// Names one node; the app chooses it and keeps it the same for the same thing across frames. 0 is the
// window itself, the root every node without a parent belongs to.
Access_Id :: distinct u64
// What a node is to an assistive technology. Status is a notice that is read out when its name changes.
Access_Role :: enum u8 {
	Pane,
	Group,
	Text,
	Image,
	Button,
	Check_Box,
	Text_Field,
	Combo_Box,
	List,
	List_Item,
	Menu,
	Menu_Item,
	Dialog,
	Status,
}
// Checked applies to a Check_Box, Selected to a List_Item, Read_Only to a Text_Field's value. A Combo_Box,
// and a Menu_Item that opens a submenu, is Expanded or Collapsed.
Access_State :: enum u8 {
	Disabled,
	Focusable,
	Checked,
	Expanded,
	Collapsed,
	Selected,
	Read_Only,
}
// One thing the app draws. `bounds` is x, y, width and height in client pixels. Parents come before
// their children, and siblings are in reading order. `value` is the text of a Text_Field or the choice
// a Combo_Box shows.
Access_Node :: struct {
	id, parent:  Access_Id,
	role:        Access_Role,
	name, value: string,
	bounds:      [4]f32,
	states:      bit_set[Access_State;u16],
}
// What an assistive technology asked a node to do: press a Button or a Menu_Item, pick a List_Item
// (UI Automation's Select), toggle a Check_Box, or open or close a Combo_Box or a submenu.
Access_Action :: enum u8 {
	Invoke,
	Toggle,
	Expand,
	Collapse,
}
Access_Invoke_Event :: struct {
	window: input.Window_Id,
	id:     Access_Id,
	action: Access_Action,
}
// An assistive technology asked to move keyboard focus to a Focusable node.
Access_Focus_Event :: struct {
	window: input.Window_Id,
	id:     Access_Id,
}
Event :: union {
	input.Key_Event,
	input.Text_Event,
	input.Mouse_Button_Event,
	input.Mouse_Move_Event,
	Mouse_Leave_Event,
	input.Mouse_Wheel_Event,
	Resize_Event,
	Dpi_Event,
	Focus_Event,
	Capture_Lost_Event,
	Close_Request_Event,
	Tray_Event,
	Tray_Menu_Event,
	Tray_Notification_Event,
	Notification_Error_Event,
	Activate_Request_Event,
	Settings_Event,
	Appearance_Event,
	Wallpaper_Event,
	Files_Drag_Event,
	Files_Drop_Event,
	Wake_Event,
	Webview_Event,
	Window_Moved_Event,
	Access_Invoke_Event,
	Access_Focus_Event,
}

// Embedded web view handles (DirectComposition visual hosting on Windows; stubbed headless).
Webview_Host :: distinct rawptr
Webview_Env :: distinct rawptr
Webview :: distinct rawptr

// Matches COREWEBVIEW2_MOUSE_EVENT_KIND values in WebView2.h.
Webview_Mouse_Kind :: enum i32 {
	Horizontal_Wheel    = 0x020E,
	Left_Button_Double  = 0x0203,
	Left_Button_Down    = 0x0201,
	Left_Button_Up      = 0x0202,
	Leave               = 0x02A3,
	Middle_Button_Double = 0x0209,
	Middle_Button_Down  = 0x0207,
	Middle_Button_Up    = 0x0208,
	Move                = 0x0200,
	Right_Button_Double = 0x0206,
	Right_Button_Down   = 0x0204,
	Right_Button_Up     = 0x0205,
	Wheel               = 0x020A,
}

Webview_Accel_Proc :: proc "c"(
	user: rawptr,
	user_id: u32,
	vk: u32,
	kind: u32,
	lparam: i32,
) -> bool

// Why a page stopped: its renderer exited, the browser process exited (the view must be made again), or
// the renderer stopped responding.
Webview_Crash :: enum u8 {
	None,
	Renderer,
	Browser,
	Unresponsive,
}

// Something a page did that the app reports as a notice; the snapshot carries the oldest one.
Webview_Note_Kind :: enum i32 {
	None,
	Download_Started,
	Download_Done,
	Download_Failed,
	Permission_Denied,
}

// Matches COREWEBVIEW2_PERMISSION_KIND in WebView2.h.
Webview_Permission :: enum i32 {
	Unknown,
	Microphone,
	Camera,
	Geolocation,
	Notifications,
	Other_Sensors,
	Clipboard_Read,
	Multiple_Automatic_Downloads,
	File_Read_Write,
	Autoplay,
	Local_Fonts,
	Midi_System_Exclusive_Messages,
	Window_Management,
	Persistent_Storage,
}

Webview_Note :: struct {
	kind:   Webview_Note_Kind,
	// The permission for Permission_Denied, the interrupt reason for Download_Failed.
	detail: i32,
	// The file for downloads, the asking page for permissions.
	text:   string,
}

// Matches COREWEBVIEW2_PREFERRED_COLOR_SCHEME.
Webview_Color_Scheme :: enum i32 {
	Auto,
	Light,
	Dark,
}

// A view's state; the strings, favicon bytes and capture pixels are borrowed from the view until its next
// poll.
Webview_Snapshot :: struct {
	url:            string,
	title:          string,
	new_window_url: string,
	// PNG bytes, empty when the page has none; favicon_serial changes whenever they do.
	favicon:        []u8,
	favicon_serial: u32,
	// The last snapshot webview_capture asked for, premultiplied RGBA at capture_size; empty before the
	// first. capture_serial changes with each new one.
	capture:        []u8,
	capture_size:   [2]i32,
	capture_serial: u32,
	note:           Webview_Note,
	zoom:           f64,
	// Matches found by the find session and the 1-based selected one (-1 for none).
	find_count:     i32,
	find_index:     i32,
	cursor:         Cursor_Shape,
	crashed:        Webview_Crash,
	ready:          bool,
	failed:         bool,
	loading:        bool,
	can_back:       bool,
	can_forward:    bool,
	focused:        bool,
	dirty:          bool,
}

@(require_results)
clipboard_crlf :: proc(text: string, out: []u8) -> (string, bool) {
	n := 0
	for c, i in transmute([]u8)text {
		if c == '\n' && (i == 0 || text[i - 1] != '\r') {
			if n == len(out) {return "", false}
			out[n] = '\r'
			n += 1
		}
		if n == len(out) {return "", false}
		out[n] = c
		n += 1
	}
	return string(out[:n]), true
}

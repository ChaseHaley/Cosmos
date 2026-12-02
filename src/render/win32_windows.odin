#+private
package render

import win "core:sys/windows"
import "vendor:directx/dxgi"

foreign import dcomp_lib "system:dcomp.lib"

@(default_calling_convention = "system")
foreign dcomp_lib {
	DCompositionCreateDevice :: proc(
		dxgiDevice: ^dxgi.IDevice,
		iid: ^win.IID,
		dcompositionDevice: ^rawptr,
	) -> win.HRESULT ---
}

D2D_Rect_F :: struct {
	left, top, right, bottom: f32,
}

IDCompositionDevice_UUID := win.IID{
	0xC37EA93A, 0xE7AA, 0x450D, {0xB1, 0x6F, 0x97, 0x46, 0xCB, 0x04, 0x07, 0xF3},
}

IDCompositionDevice :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtable: ^IDCompositionDevice_VTable,
}

IDCompositionDevice_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	Commit: proc "system" (this: ^IDCompositionDevice) -> win.HRESULT,
	WaitForCommitCompletion: proc "system" (this: ^IDCompositionDevice) -> win.HRESULT,
	GetFrameStatistics: proc "system" (this: ^IDCompositionDevice, statistics: rawptr) -> win.HRESULT,
	CreateTargetForHwnd: proc "system" (
		this: ^IDCompositionDevice,
		hwnd: win.HWND,
		topmost: win.BOOL,
		target: ^^IDCompositionTarget,
	) -> win.HRESULT,
	CreateVisual: proc "system" (
		this: ^IDCompositionDevice,
		visual: ^^IDCompositionVisual,
	) -> win.HRESULT,
}

IDCompositionTarget :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtable: ^IDCompositionTarget_VTable,
}

IDCompositionTarget_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	SetRoot: proc "system" (
		this: ^IDCompositionTarget,
		visual: ^IDCompositionVisual,
	) -> win.HRESULT,
}

// Overloaded methods in dcomp.h appear in reverse declaration order in the MSVC COM vtable.
IDCompositionVisual :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtable: ^IDCompositionVisual_VTable,
}

IDCompositionVisual_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	SetOffsetX_Anim: proc "system" (this: ^IDCompositionVisual, anim: rawptr) -> win.HRESULT,
	SetOffsetX: proc "system" (this: ^IDCompositionVisual, offset_x: f32) -> win.HRESULT,
	SetOffsetY_Anim: proc "system" (this: ^IDCompositionVisual, anim: rawptr) -> win.HRESULT,
	SetOffsetY: proc "system" (this: ^IDCompositionVisual, offset_y: f32) -> win.HRESULT,
	SetTransform_Obj: proc "system" (this: ^IDCompositionVisual, transform: rawptr) -> win.HRESULT,
	SetTransform_Mat: proc "system" (this: ^IDCompositionVisual, mat: rawptr) -> win.HRESULT,
	SetTransformParent: proc "system" (this: ^IDCompositionVisual, visual: ^IDCompositionVisual) -> win.HRESULT,
	SetEffect: proc "system" (this: ^IDCompositionVisual, effect: rawptr) -> win.HRESULT,
	SetBitmapInterpolationMode: proc "system" (this: ^IDCompositionVisual, mode: i32) -> win.HRESULT,
	SetBorderMode: proc "system" (this: ^IDCompositionVisual, mode: i32) -> win.HRESULT,
	SetClip_Obj: proc "system" (this: ^IDCompositionVisual, clip: rawptr) -> win.HRESULT,
	SetClip_Rect: proc "system" (this: ^IDCompositionVisual, rect: ^D2D_Rect_F) -> win.HRESULT,
	SetContent: proc "system" (this: ^IDCompositionVisual, content: ^win.IUnknown) -> win.HRESULT,
}

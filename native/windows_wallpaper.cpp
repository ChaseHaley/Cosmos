#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wincodec.h>

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <string>

#ifndef PW_RENDERFULLCONTENT
#define PW_RENDERFULLCONTENT 0x00000002
#endif

namespace {

template <typename T>
class Com_Ptr {
public:
    Com_Ptr() noexcept = default;
    ~Com_Ptr() noexcept { reset(); }
    Com_Ptr(const Com_Ptr &) = delete;
    Com_Ptr &operator=(const Com_Ptr &) = delete;
    void reset() noexcept {
        if (ptr_) {
            ptr_->Release();
            ptr_ = nullptr;
        }
    }
    T *get() const noexcept { return ptr_; }
    T *operator->() const noexcept { return ptr_; }
    explicit operator bool() const noexcept { return ptr_ != nullptr; }
    T **put() noexcept {
        reset();
        return &ptr_;
    }

private:
    T *ptr_ = nullptr;
};

struct Co_Scope {
    bool active = false;
    Co_Scope() noexcept {
        HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        active = (hr == S_OK || hr == S_FALSE);
    }
    ~Co_Scope() noexcept {
        if (active) CoUninitialize();
    }
};

static char *wide_to_utf8_alloc(const wchar_t *text, int32_t *out_len) noexcept {
    *out_len = 0;
    if (!text || !text[0]) return nullptr;
    int needed = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
    if (needed <= 1) return nullptr;
    char *buf = static_cast<char *>(std::malloc(static_cast<size_t>(needed)));
    if (!buf) return nullptr;
    WideCharToMultiByte(CP_UTF8, 0, text, -1, buf, needed, nullptr, nullptr);
    *out_len = needed - 1;
    return buf;
}

static int64_t rect_overlap_area(const RECT &a, const RECT &b) noexcept {
    int64_t l = std::max(a.left, b.left);
    int64_t t = std::max(a.top, b.top);
    int64_t r = std::min(a.right, b.right);
    int64_t bt = std::min(a.bottom, b.bottom);
    if (r <= l || bt <= t) return 0;
    return (r - l) * (bt - t);
}

constexpr wchar_t kProgmanClass[] = L"Progman";
constexpr wchar_t kWorkerWClass[] = L"WorkerW";
constexpr wchar_t kShellViewClass[] = L"SHELLDLL_DefView";

static bool has_window_class(HWND hwnd, const wchar_t *cls) noexcept {
    wchar_t actual[64];
    if (GetClassNameW(hwnd, actual, static_cast<int>(sizeof(actual) / sizeof(actual[0]))) <= 0) {
        return false;
    }
    return std::wcscmp(actual, cls) == 0;
}

static DWORD window_process_id(HWND hwnd) noexcept {
    DWORD pid = 0;
    if (hwnd) GetWindowThreadProcessId(hwnd, &pid);
    return pid;
}

struct Host_Search {
    DWORD shell_pid = 0;
    HWND found = nullptr;
};

struct Descendant_Search {
    DWORD shell_pid = 0;
    bool found = false;
};

// Live wallpaper apps draw the desktop themselves, over the wallpaper file Windows has configured, so
// IDesktopWallpaper reports a picture that is not on screen. They render into a WorkerW the shell
// leaves below the desktop's own window tree; this finds that WorkerW.
static BOOL CALLBACK find_foreign_descendant_proc(HWND child, LPARAM param) noexcept {
    auto *search = reinterpret_cast<Descendant_Search *>(param);
    if (!IsWindowVisible(child)) return TRUE;
    DWORD pid = window_process_id(child);
    if (pid != 0 && pid != search->shell_pid) {
        search->found = true;
        return FALSE;
    }
    return TRUE;
}

// EnumChildWindows walks every descendant, so one visible window of another process anywhere below
// `host` marks it as holding something the shell does not draw.
static bool has_foreign_visible_descendant(HWND host, DWORD shell_pid) noexcept {
    if (!IsWindowVisible(host)) return false;
    Descendant_Search search{shell_pid};
    EnumChildWindows(host, find_foreign_descendant_proc, reinterpret_cast<LPARAM>(&search));
    return search.found;
}

// Windows 11 24H2 and later keep the live wallpaper app's WorkerW as a child of Progman.
static BOOL CALLBACK find_workerw_child_proc(HWND child, LPARAM param) noexcept {
    auto *search = reinterpret_cast<Host_Search *>(param);
    if (!has_window_class(child, kWorkerWClass)) return TRUE;
    if (has_foreign_visible_descendant(child, search->shell_pid)) {
        search->found = child;
        return FALSE;
    }
    return TRUE;
}

// Older Windows put the live wallpaper app's WorkerW at top level, behind the WorkerW that holds
// SHELLDLL_DefView.
static BOOL CALLBACK find_workerw_top_level_proc(HWND hwnd, LPARAM param) noexcept {
    auto *search = reinterpret_cast<Host_Search *>(param);
    if (!has_window_class(hwnd, kWorkerWClass)) return TRUE;
    if (!IsWindowVisible(hwnd)) return TRUE;
    if (FindWindowExW(hwnd, nullptr, kShellViewClass, nullptr) != nullptr) return TRUE;
    if (has_foreign_visible_descendant(hwnd, search->shell_pid)) {
        search->found = hwnd;
        return FALSE;
    }
    return TRUE;
}

static HWND find_live_wallpaper_host() noexcept {
    HWND progman = FindWindowW(kProgmanClass, nullptr);
    Host_Search search{window_process_id(progman), nullptr};
    if (progman) {
        EnumChildWindows(progman, find_workerw_child_proc, reinterpret_cast<LPARAM>(&search));
        if (search.found) return search.found;
    }
    EnumWindows(find_workerw_top_level_proc, reinterpret_cast<LPARAM>(&search));
    return search.found;
}

// A live wallpaper can paint a frame that happens to be black (a dark scene, or a frame the app has
// not drawn yet); sampling on a grid tells that apart from a WorkerW that captured as empty.
static bool region_has_visible_pixel(const uint8_t *src, size_t stride_px, int x, int y, int w,
                                     int h) noexcept {
    constexpr int kSamples = 32;
    int step_x = std::max(1, w / kSamples);
    int step_y = std::max(1, h / kSamples);
    for (int py = y; py < y + h; py += step_y) {
        for (int px = x; px < x + w; px += step_x) {
            const uint8_t *pixel = src + (static_cast<size_t>(py) * stride_px + px) * 4;
            if (pixel[0] > 8 || pixel[1] > 8 || pixel[2] > 8) return true;
        }
    }
    return false;
}

// Copies the BGRA region to opaque RGBA, box-filtering when it shrinks; WIC's Fant is the file-image
// equivalent, and a box average matches it closely enough for a downscaled backdrop.
static void sample_region_rgba(const uint8_t *src, size_t stride_px, int src_x, int src_y, int src_w,
                               int src_h, uint8_t *dst, int dst_w, int dst_h) noexcept {
    for (int dy = 0; dy < dst_h; ++dy) {
        int y0 = src_y + static_cast<int>(static_cast<int64_t>(dy) * src_h / dst_h);
        int y1 = src_y + static_cast<int>(static_cast<int64_t>(dy + 1) * src_h / dst_h);
        if (y1 <= y0) y1 = y0 + 1;
        for (int dx = 0; dx < dst_w; ++dx) {
            int x0 = src_x + static_cast<int>(static_cast<int64_t>(dx) * src_w / dst_w);
            int x1 = src_x + static_cast<int>(static_cast<int64_t>(dx + 1) * src_w / dst_w);
            if (x1 <= x0) x1 = x0 + 1;
            uint64_t r = 0, g = 0, b = 0;
            uint32_t count = 0;
            for (int y = y0; y < y1; ++y) {
                const uint8_t *row = src + (static_cast<size_t>(y) * stride_px + x0) * 4;
                for (int x = x0; x < x1; ++x, row += 4) {
                    b += row[0];
                    g += row[1];
                    r += row[2];
                    ++count;
                }
            }
            uint8_t *pixel = dst + (static_cast<size_t>(dy) * dst_w + dx) * 4;
            pixel[0] = static_cast<uint8_t>(r / count);
            pixel[1] = static_cast<uint8_t>(g / count);
            pixel[2] = static_cast<uint8_t>(b / count);
            pixel[3] = 255;
        }
    }
}

// Captures the live wallpaper host's desktop as the monitor's part of it. The result is a snapshot of
// the frame drawn when the backdrop loads; wallpaper_sync reads it again after wallpaper_invalidate.
static bool capture_live_wallpaper(HWND host, const RECT &monitor_rect, int32_t max_edge,
                                   uint8_t **out_pixels, int32_t *out_w, int32_t *out_h) noexcept {
    RECT host_rect{};
    if (!GetWindowRect(host, &host_rect)) return false;
    const int host_w = host_rect.right - host_rect.left;
    const int host_h = host_rect.bottom - host_rect.top;
    if (host_w <= 0 || host_h <= 0) return false;

    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = host_w;
    bmi.bmiHeader.biHeight = -host_h; // top-down, so row 0 is the top of the desktop
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    HDC screen = GetDC(nullptr);
    if (!screen) return false;
    HDC mem = CreateCompatibleDC(screen);
    void *bits = nullptr;
    HBITMAP dib = CreateDIBSection(screen, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
    ReleaseDC(nullptr, screen);
    HGDIOBJ previous = mem && dib ? SelectObject(mem, dib) : nullptr;
    bool captured = mem && dib && bits && previous && previous != HGDI_ERROR &&
                    PrintWindow(host, mem, PW_RENDERFULLCONTENT) != FALSE;
    bool ok = false;
    if (captured) {
        // Offset the monitor into the host's capture and clip when the host covers only part of it.
        int monitor_w = static_cast<int>(monitor_rect.right - monitor_rect.left);
        int monitor_h = static_cast<int>(monitor_rect.bottom - monitor_rect.top);
        int sx = static_cast<int>(monitor_rect.left - host_rect.left);
        int sy = static_cast<int>(monitor_rect.top - host_rect.top);
        int x0 = std::max(0, sx);
        int y0 = std::max(0, sy);
        int x1 = std::min(host_w, sx + monitor_w);
        int y1 = std::min(host_h, sy + monitor_h);
        int region_w = x1 - x0;
        int region_h = y1 - y0;
        if (region_w > 0 && region_h > 0) {
            const auto *src = static_cast<const uint8_t *>(bits);
            const size_t stride_px = static_cast<size_t>(host_w);
            int dst_w = region_w;
            int dst_h = region_h;
            if (max_edge > 0 && (region_w > max_edge || region_h > max_edge)) {
                double scale = static_cast<double>(max_edge) / std::max(region_w, region_h);
                dst_w = std::max(1, static_cast<int>(region_w * scale + 0.5));
                dst_h = std::max(1, static_cast<int>(region_h * scale + 0.5));
            }
            uint64_t bytes = static_cast<uint64_t>(dst_w) * static_cast<uint64_t>(dst_h) * 4;
            if (bytes > 0 && bytes <= 256ULL * 1024ULL * 1024ULL &&
                region_has_visible_pixel(src, stride_px, x0, y0, region_w, region_h)) {
                auto *pixels = static_cast<uint8_t *>(std::malloc(static_cast<size_t>(bytes)));
                if (pixels) {
                    sample_region_rgba(src, stride_px, x0, y0, region_w, region_h, pixels, dst_w,
                                       dst_h);
                    *out_pixels = pixels;
                    *out_w = static_cast<int32_t>(dst_w);
                    *out_h = static_cast<int32_t>(dst_h);
                    ok = true;
                }
            }
        }
    }
    if (mem && previous && previous != HGDI_ERROR) SelectObject(mem, previous);
    if (mem) DeleteDC(mem);
    if (dib) DeleteObject(dib);
    return ok;
}

static bool decode_wic_file(const wchar_t *path, int32_t max_edge, uint8_t **out_pixels,
                            int32_t *out_w, int32_t *out_h) noexcept {
    if (!path || !path[0]) return false;
    Com_Ptr<IWICImagingFactory> wic;
    HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(wic.put()));
    if (FAILED(hr) || !wic) return false;

    Com_Ptr<IWICBitmapDecoder> decoder;
    hr = wic->CreateDecoderFromFilename(path, nullptr, GENERIC_READ,
                                        WICDecodeMetadataCacheOnDemand, decoder.put());
    if (FAILED(hr) || !decoder) return false;

    Com_Ptr<IWICBitmapFrameDecode> frame;
    hr = decoder->GetFrame(0, frame.put());
    if (FAILED(hr) || !frame) return false;

    UINT orig_w = 0, orig_h = 0;
    if (FAILED(frame->GetSize(&orig_w, &orig_h)) || orig_w == 0 || orig_h == 0) return false;

    UINT dst_w = orig_w;
    UINT dst_h = orig_h;
    Com_Ptr<IWICBitmapSource> source;
    frame->QueryInterface(IID_PPV_ARGS(source.put()));

    if (max_edge > 0 && (orig_w > static_cast<UINT>(max_edge) || orig_h > static_cast<UINT>(max_edge))) {
        double scale = static_cast<double>(max_edge) / static_cast<double>(std::max(orig_w, orig_h));
        dst_w = std::max<UINT>(1, static_cast<UINT>(orig_w * scale + 0.5));
        dst_h = std::max<UINT>(1, static_cast<UINT>(orig_h * scale + 0.5));
        Com_Ptr<IWICBitmapScaler> scaler;
        if (SUCCEEDED(wic->CreateBitmapScaler(scaler.put())) && scaler &&
            SUCCEEDED(scaler->Initialize(source.get(), dst_w, dst_h, WICBitmapInterpolationModeFant))) {
            source.reset();
            scaler->QueryInterface(IID_PPV_ARGS(source.put()));
        } else {
            dst_w = orig_w;
            dst_h = orig_h;
        }
    }

    Com_Ptr<IWICFormatConverter> converter;
    hr = wic->CreateFormatConverter(converter.put());
    if (FAILED(hr) || !converter) return false;
    hr = converter->Initialize(source.get(), GUID_WICPixelFormat32bppPRGBA, WICBitmapDitherTypeNone,
                               nullptr, 0.0, WICBitmapPaletteTypeCustom);
    if (FAILED(hr)) return false;

    uint64_t stride = static_cast<uint64_t>(dst_w) * 4;
    uint64_t bytes = stride * static_cast<uint64_t>(dst_h);
    if (bytes == 0 || bytes > 256ULL * 1024ULL * 1024ULL) return false;
    auto *pixels = static_cast<uint8_t *>(std::malloc(static_cast<size_t>(bytes)));
    if (!pixels) return false;

    hr = converter->CopyPixels(nullptr, static_cast<UINT>(stride), static_cast<UINT>(bytes), pixels);
    if (FAILED(hr)) {
        std::free(pixels);
        return false;
    }
    *out_pixels = pixels;
    *out_w = static_cast<int32_t>(dst_w);
    *out_h = static_cast<int32_t>(dst_h);
    return true;
}

static std::wstring transcoded_wallpaper_path() noexcept {
    PWSTR roaming = nullptr;
    if (FAILED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr, &roaming)) || !roaming) {
        return {};
    }
    std::wstring path(roaming);
    CoTaskMemFree(roaming);
    path += L"\\Microsoft\\Windows\\Themes\\TranscodedWallpaper";
    return path;
}

} // namespace

struct Cosmos_Wallpaper_Data {
    uint8_t *pixels;
    int32_t width;
    int32_t height;
    int32_t bounds_left;
    int32_t bounds_top;
    int32_t bounds_right;
    int32_t bounds_bottom;
    char *path;
    int32_t path_len;
    uint8_t position;
    uint8_t live;
    uint8_t bg_r;
    uint8_t bg_g;
    uint8_t bg_b;
    uint8_t _pad;
};

extern "C" {

int32_t cosmos_wallpaper_read(HWND hwnd, int32_t max_edge, Cosmos_Wallpaper_Data *out) noexcept {
    if (!out) return E_INVALIDARG;
    std::memset(out, 0, sizeof(*out));
    out->position = static_cast<uint8_t>(DWPOS_FILL);

    RECT monitor_rect{};
    HMONITOR monitor = hwnd ? MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)
                            : MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    if (monitor && GetMonitorInfoW(monitor, &info)) {
        monitor_rect = info.rcMonitor;
    } else {
        monitor_rect = {0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
    }
    out->bounds_left = monitor_rect.left;
    out->bounds_top = monitor_rect.top;
    out->bounds_right = monitor_rect.right;
    out->bounds_bottom = monitor_rect.bottom;

    COLORREF bg = GetSysColor(COLOR_DESKTOP);
    out->bg_r = GetRValue(bg);
    out->bg_g = GetGValue(bg);
    out->bg_b = GetBValue(bg);

    // A live wallpaper app paints the desktop itself, hiding the configured wallpaper file, so capture
    // its window and return the monitor's part of that snapshot as Stretch so wallpaper_crop maps it
    // 1:1. Only when no app is found, or the capture is empty or black, does the file path below run.
    if (HWND live_host = find_live_wallpaper_host()) {
        if (capture_live_wallpaper(live_host, monitor_rect, max_edge, &out->pixels, &out->width,
                                   &out->height)) {
            out->position = static_cast<uint8_t>(DWPOS_STRETCH);
            out->live = 1;
            return S_OK;
        }
    }

    Co_Scope co;
    std::wstring wallpaper_path;

    Com_Ptr<IDesktopWallpaper> dw;
    HRESULT hr = CoCreateInstance(CLSID_DesktopWallpaper, nullptr, CLSCTX_ALL, IID_PPV_ARGS(dw.put()));
    if (SUCCEEDED(hr) && dw) {
        COLORREF dw_bg = 0;
        if (SUCCEEDED(dw->GetBackgroundColor(&dw_bg))) {
            out->bg_r = GetRValue(dw_bg);
            out->bg_g = GetGValue(dw_bg);
            out->bg_b = GetBValue(dw_bg);
        }
        DESKTOP_WALLPAPER_POSITION pos = DWPOS_FILL;
        if (SUCCEEDED(dw->GetPosition(&pos))) {
            out->position = static_cast<uint8_t>(pos);
            if (pos == DWPOS_SPAN) {
                int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
                int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
                out->bounds_left = vx;
                out->bounds_top = vy;
                out->bounds_right = vx + GetSystemMetrics(SM_CXVIRTUALSCREEN);
                out->bounds_bottom = vy + GetSystemMetrics(SM_CYVIRTUALSCREEN);
            }
        }
        UINT count = 0;
        if (SUCCEEDED(dw->GetMonitorDevicePathCount(&count)) && count > 0) {
            std::wstring best_id;
            int64_t best_area = -1;
            for (UINT i = 0; i < count; ++i) {
                LPWSTR id = nullptr;
                if (FAILED(dw->GetMonitorDevicePathAt(i, &id)) || !id) continue;
                RECT mr{};
                if (SUCCEEDED(dw->GetMonitorRECT(id, &mr))) {
                    int64_t area = rect_overlap_area(mr, monitor_rect);
                    if (EqualRect(&mr, &monitor_rect)) {
                        best_id = id;
                        CoTaskMemFree(id);
                        break;
                    }
                    if (area > best_area) {
                        best_area = area;
                        best_id = id;
                    }
                }
                CoTaskMemFree(id);
            }
            if (!best_id.empty()) {
                LPWSTR path_w = nullptr;
                if (SUCCEEDED(dw->GetWallpaper(best_id.c_str(), &path_w)) && path_w) {
                    if (path_w[0]) wallpaper_path = path_w;
                    CoTaskMemFree(path_w);
                }
            }
        }
        if (wallpaper_path.empty()) {
            LPWSTR path_w = nullptr;
            if (SUCCEEDED(dw->GetWallpaper(nullptr, &path_w)) && path_w) {
                if (path_w[0]) wallpaper_path = path_w;
                CoTaskMemFree(path_w);
            }
        }
    }

    if (wallpaper_path.empty()) {
        wchar_t spi_path[MAX_PATH]{};
        if (SystemParametersInfoW(SPI_GETDESKWALLPAPER, MAX_PATH, spi_path, 0) && spi_path[0]) {
            wallpaper_path = spi_path;
        }
    }

    if (!wallpaper_path.empty()) {
        out->path = wide_to_utf8_alloc(wallpaper_path.c_str(), &out->path_len);
        if (!decode_wic_file(wallpaper_path.c_str(), max_edge, &out->pixels, &out->width, &out->height)) {
            std::wstring fallback = transcoded_wallpaper_path();
            if (!fallback.empty()) {
                decode_wic_file(fallback.c_str(), max_edge, &out->pixels, &out->width, &out->height);
            }
        }
    }
    return S_OK;
}

void cosmos_wallpaper_free(Cosmos_Wallpaper_Data *data) noexcept {
    if (!data) return;
    std::free(data->pixels);
    std::free(data->path);
    std::memset(data, 0, sizeof(*data));
}

} // extern "C"

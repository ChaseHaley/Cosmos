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
#include <string>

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

// FreeRDP targets older Windows SDK interfaces by default. Only this
// Windows 10+ backend uses the newer COM and Media Foundation APIs.
#undef WINVER
#undef _WIN32_WINNT
#define WINVER 0x0a00
#define _WIN32_WINNT 0x0a00

#include "rdp_decoder_mf.h"
#include "rdp_shared_texture.h"

#include <objbase.h>
#include <d3d10_1.h>
#include <d3d11_4.h>
#include <dxgi1_2.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <wrl/client.h>

#include <cstring>
#include <new>

#if defined(_M_X64) || defined(__SSE2__) || (defined(_M_IX86_FP) && _M_IX86_FP >= 2)
#include <emmintrin.h>
#define ATERM_SSE2 1
#endif

#include <winpr/crt.h>
#include <winpr/wlog.h>

#include "h264.h"

using Microsoft::WRL::ComPtr;

struct AtermGpuDesktop {
  explicit AtermGpuDesktop(UINT64 luid) : adapter_luid(luid) {}
  const UINT64 adapter_luid;
  RdpSharedTexture output;
  ComPtr<ID3D11Texture2D> snapshot;
  ComPtr<ID3D11Texture2D> converted;
  ComPtr<ID3D11VideoProcessorEnumerator> enumerator;
  ComPtr<ID3D11VideoProcessor> processor;
  UINT source_width = 0, source_height = 0;
  bool valid = false;
  bool changed = false;
  bool failed = false;
};

namespace {
constexpr const char* kGraphicsLog = "atermius.rdp.graphics";

struct SurfaceUpdate {
  AtermGpuDesktop* desktop;
  UINT32 width, height;
  const RECTANGLE_16* rects;
  UINT32 count;
};

thread_local SurfaceUpdate texture_update = {};

// RDPGFX region rectangles of the AVC command decoded on this thread, one
// list per H.264 bitstream in decode order.
struct RegionScope {
  bool set, whole_rows;
  const RECTANGLE_16* rects[2];
  UINT32 counts[2];
  UINT32 next;
};

thread_local RegionScope region_scope = {};

constexpr UINT32 kMaxBoxes = 16;

// Parts of a decoded picture to read back, in luma samples. Their edges are
// even, so each box covers its 4:2:0 chroma samples too. whole reads back
// the full picture.
struct CopyPlan {
  bool whole = true;
  UINT32 count = 0;
  D3D11_BOX boxes[kMaxBoxes] = {};
};

constexpr GUID kH264Decoder = {
    0x62ce7e72, 0x4c71, 0x4d20, {0xb1, 0x5d, 0x45, 0x28, 0x31, 0xa8, 0x7d, 0x9d}};
constexpr UINT32 kMaxSide = 8192;
constexpr UINT32 kMaxPixels = 8192 * 4096;
constexpr UINT32 kMaxAccessUnit = 64 * 1024 * 1024;
constexpr LONGLONG kFrameDuration = 10000000 / 60;

thread_local UINT32 current_mode = ATERM_GRAPHICS_LEGACY;
thread_local AtermDecoderStats* current_stats = nullptr;

// Dart FFI calls can arrive on different worker threads. The decoder retains
// its MTA for its lifetime and each call joins the MTA for its own duration.
class Apartment {
 public:
  Apartment() : result(CoInitializeEx(nullptr, COINIT_MULTITHREADED)) {}
  ~Apartment() {
    if (SUCCEEDED(result)) CoUninitialize();
  }
  const HRESULT result;
};

struct Decoder {
  ~Decoder() {
    transform.Reset();
    staging.Reset();
    manager.Reset();
    context.Reset();
    device.Reset();
    if (mf_started) MFShutdown();
    if (mta) CoDecrementMTAUsage(mta);
  }

  CO_MTA_USAGE_COOKIE mta = nullptr;
  bool mf_started = false;
  ComPtr<IMFTransform> transform;
  ComPtr<IMFDXGIDeviceManager> manager;
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  ComPtr<ID3D11Texture2D> staging;
  UINT width = 0;
  UINT height = 0;
  UINT stride = 0;
  LONGLONG timestamp = 0;
};

HRESULT configure_output(Decoder& decoder) {
  for (DWORD index = 0; ; ++index) {
    ComPtr<IMFMediaType> type;
    HRESULT hr = decoder.transform->GetOutputAvailableType(0, index, &type);
    if (FAILED(hr)) return hr;
    GUID format = {};
    if (FAILED(type->GetGUID(MF_MT_SUBTYPE, &format)) || format != MFVideoFormat_NV12)
      continue;

    UINT32 width = 0, height = 0;
    hr = MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, &width, &height);
    if (FAILED(hr)) return hr;
    if (width < 2 || height < 2 || ((width | height) & 1) ||
        width > kMaxSide || height > kMaxSide || width * height > kMaxPixels)
      return MF_E_INVALIDMEDIATYPE;

    UINT32 stride = width;
    type->GetUINT32(MF_MT_DEFAULT_STRIDE, &stride);
    if (stride < width || stride > 65536) return MF_E_INVALIDMEDIATYPE;
    hr = decoder.transform->SetOutputType(0, type.Get(), 0);
    if (FAILED(hr)) return hr;

    decoder.width = width;
    decoder.height = height;
    decoder.stride = stride;
    return S_OK;
  }
}

UINT64 adapter_luid(const LUID& id) {
  return (UINT64{static_cast<UINT32>(id.HighPart)} << 32) | id.LowPart;
}

HRESULT d3d_status(const char* operation, HRESULT hr) {
  if (FAILED(hr))
    WLog_INFO(kGraphicsLog, "%s returned 0x%08x", operation, static_cast<unsigned>(hr));
  return hr;
}

HRESULT create_video_device(Decoder& decoder, IDXGIAdapter* adapter) {
  decoder.context.Reset();
  decoder.device.Reset();
  HRESULT hr = D3D11CreateDevice(adapter, adapter ? D3D_DRIVER_TYPE_UNKNOWN : D3D_DRIVER_TYPE_HARDWARE,
                                nullptr, D3D11_CREATE_DEVICE_VIDEO_SUPPORT, nullptr, 0,
                                D3D11_SDK_VERSION, &decoder.device, nullptr, &decoder.context);
  if (FAILED(hr)) return d3d_status("D3D11CreateDevice(VIDEO_SUPPORT)", hr);
  ComPtr<IDXGIDevice> dxgi;
  ComPtr<IDXGIAdapter> actual_adapter;
  DXGI_ADAPTER_DESC desc = {};
  if (SUCCEEDED(decoder.device.As(&dxgi)) && SUCCEEDED(dxgi->GetAdapter(&actual_adapter)) &&
      SUCCEEDED(actual_adapter->GetDesc(&desc))) {
    WLog_INFO(kGraphicsLog, "D3D11 adapter %ls (%04x:%04x LUID %08x:%08x)",
              desc.Description, desc.VendorId, desc.DeviceId,
              static_cast<unsigned>(desc.AdapterLuid.HighPart),
              static_cast<unsigned>(desc.AdapterLuid.LowPart));
  }

  ComPtr<ID3D11VideoDevice> video;
  hr = decoder.device.As(&video);
  if (FAILED(hr)) return d3d_status("QueryInterface(ID3D11VideoDevice)", hr);
  const UINT count = video->GetVideoDecoderProfileCount();
  WLog_INFO(kGraphicsLog, "D3D11 decoder profiles: %u", count);
  for (UINT i = 0; i < count; ++i) {
    GUID profile = {};
    if (FAILED(video->GetVideoDecoderProfile(i, &profile))) continue;
    if (profile != D3D11_DECODER_PROFILE_H264_VLD_NOFGT &&
        profile != D3D11_DECODER_PROFILE_H264_VLD_FGT) continue;
    BOOL supported = FALSE;
    hr = video->CheckVideoDecoderFormat(&profile, DXGI_FORMAT_NV12, &supported);
    if (FAILED(hr)) d3d_status("CheckVideoDecoderFormat(H.264, NV12)", hr);
    if (SUCCEEDED(hr) && supported) return S_OK;
  }
  return d3d_status("No H.264 VLD profile with NV12 output", MF_E_UNSUPPORTED_D3D_TYPE);
}

HRESULT attach_d3d(Decoder& decoder, IMFAttributes* attributes) {
  if (!MFGetAttributeUINT32(attributes, MF_SA_D3D11_AWARE, FALSE))
    return d3d_status("MFT MF_SA_D3D11_AWARE is absent or false", E_NOINTERFACE);

  ComPtr<IDXGIFactory1> factory;
  CreateDXGIFactory1(IID_PPV_ARGS(&factory));
  ComPtr<IDXGIAdapter1> preferred;
  if (texture_update.desktop && factory) {
    for (UINT i = 0; factory->EnumAdapters1(i, &preferred) == S_OK; ++i) {
      DXGI_ADAPTER_DESC1 desc = {};
      if (SUCCEEDED(preferred->GetDesc1(&desc)) &&
          adapter_luid(desc.AdapterLuid) == texture_update.desktop->adapter_luid) break;
      preferred.Reset();
    }
  }

  HRESULT hr = preferred ? create_video_device(decoder, preferred.Get()) : E_NOINTERFACE;
  if (FAILED(hr)) hr = create_video_device(decoder, nullptr);
  if (FAILED(hr) && factory) {
    const HRESULT default_error = hr;
    for (UINT i = 0; ; ++i) {
      ComPtr<IDXGIAdapter1> adapter;
      if (factory->EnumAdapters1(i, &adapter) != S_OK) break;
      DXGI_ADAPTER_DESC1 desc = {};
      if (FAILED(adapter->GetDesc1(&desc)) || (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) ||
          adapter.Get() == preferred.Get()) continue;
      if (SUCCEEDED(create_video_device(decoder, adapter.Get()))) {
        hr = S_OK;
        break;
      }
    }
    if (FAILED(hr)) return default_error;
  }
  if (FAILED(hr)) return hr;

  ComPtr<ID3D11Multithread> multithread11;
  if (SUCCEEDED(decoder.context.As(&multithread11))) {
    multithread11->SetMultithreadProtected(TRUE);
  } else {
    ComPtr<ID3D10Multithread> multithread10;
    hr = decoder.context.As(&multithread10);
    if (FAILED(hr)) hr = decoder.device.As(&multithread10);
    if (FAILED(hr)) return d3d_status("QueryInterface(D3D multithread protection)", hr);
    multithread10->SetMultithreadProtected(TRUE);
  }

  UINT token = 0;
  hr = MFCreateDXGIDeviceManager(&token, &decoder.manager);
  if (FAILED(hr)) return d3d_status("MFCreateDXGIDeviceManager", hr);
  hr = decoder.manager->ResetDevice(decoder.device.Get(), token);
  if (FAILED(hr)) return d3d_status("IMFDXGIDeviceManager::ResetDevice", hr);
  return d3d_status("MFT_MESSAGE_SET_D3D_MANAGER",
      decoder.transform->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER,
          reinterpret_cast<ULONG_PTR>(decoder.manager.Get())));
}

HRESULT start_decoder(Decoder& decoder, bool hardware) {
  HRESULT hr = CoIncrementMTAUsage(&decoder.mta);
  if (FAILED(hr)) return hr;
  hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
  if (FAILED(hr)) return hr;
  decoder.mf_started = true;
  hr = CoCreateInstance(kH264Decoder, nullptr, CLSCTX_INPROC_SERVER,
                        IID_PPV_ARGS(&decoder.transform));
  if (FAILED(hr)) return hr;

  ComPtr<IMFAttributes> attributes;
  hr = decoder.transform->GetAttributes(&attributes);
  if (FAILED(hr)) return hr;
  hr = attributes->SetUINT32(MF_LOW_LATENCY, TRUE);
  if (FAILED(hr)) return hr;
  if (hardware) {
    hr = attach_d3d(decoder, attributes.Get());
    if (FAILED(hr)) return hr;
  }

  ComPtr<IMFMediaType> input;
  hr = MFCreateMediaType(&input);
  if (FAILED(hr)) return hr;
  hr = input->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  if (FAILED(hr)) return hr;
  hr = input->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
  if (FAILED(hr)) return hr;
  hr = decoder.transform->SetInputType(0, input.Get(), 0);
  if (FAILED(hr)) return d3d_status("IMFTransform::SetInputType(H.264)", hr);
  hr = configure_output(decoder);
  if (FAILED(hr)) return d3d_status("Negotiating NV12 output", hr);
  hr = decoder.transform->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
  if (FAILED(hr)) return d3d_status("MFT_MESSAGE_NOTIFY_BEGIN_STREAMING", hr);
  return d3d_status("MFT_MESSAGE_NOTIFY_START_OF_STREAM",
      decoder.transform->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0));
}

HRESULT submit(Decoder& decoder, const BYTE* data, DWORD length) {
  ComPtr<IMFMediaBuffer> buffer;
  HRESULT hr = MFCreateMemoryBuffer(length, &buffer);
  if (FAILED(hr)) return hr;
  BYTE* dest = nullptr;
  hr = buffer->Lock(&dest, nullptr, nullptr);
  if (FAILED(hr)) return hr;
  memcpy(dest, data, length);
  hr = buffer->Unlock();
  if (FAILED(hr)) return hr;
  hr = buffer->SetCurrentLength(length);
  if (FAILED(hr)) return hr;

  ComPtr<IMFSample> sample;
  hr = MFCreateSample(&sample);
  if (FAILED(hr)) return hr;
  hr = sample->AddBuffer(buffer.Get());
  if (FAILED(hr)) return hr;
  hr = sample->SetSampleTime(decoder.timestamp);
  if (FAILED(hr)) return hr;
  hr = sample->SetSampleDuration(kFrameDuration);
  if (FAILED(hr)) return hr;
  hr = decoder.transform->ProcessInput(0, sample.Get(), 0);
  if (SUCCEEDED(hr)) decoder.timestamp += kFrameDuration;
  return hr;
}

HRESULT receive(Decoder& decoder, ComPtr<IMFSample>& sample) {
  MFT_OUTPUT_STREAM_INFO stream = {};
  HRESULT hr = decoder.transform->GetOutputStreamInfo(0, &stream);
  if (FAILED(hr)) return hr;
  if (!(stream.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES |
                          MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES))) {
    ComPtr<IMFMediaBuffer> buffer;
    // The dimensions were capped before accepting the output type.
    if (stream.cbSize == 0 || stream.cbSize > kMaxAccessUnit) return MF_E_INVALIDMEDIATYPE;
    hr = MFCreateAlignedMemoryBuffer(stream.cbSize,
                                    stream.cbAlignment ? stream.cbAlignment - 1 : 0, &buffer);
    if (FAILED(hr)) return hr;
    hr = MFCreateSample(&sample);
    if (FAILED(hr)) return hr;
    hr = sample->AddBuffer(buffer.Get());
    if (FAILED(hr)) return hr;
  }

  DWORD flags = 0;
  MFT_OUTPUT_DATA_BUFFER output = {};
  output.pSample = sample.Get();
  hr = decoder.transform->ProcessOutput(0, 1, &output, &flags);
  if (output.pEvents) output.pEvents->Release();
  if (output.pSample != sample.Get()) sample.Attach(output.pSample);
  if (SUCCEEDED(hr) && (output.dwStatus == MFT_OUTPUT_DATA_BUFFER_NO_SAMPLE || !sample))
    return MF_E_TRANSFORM_NEED_MORE_INPUT;
  return hr;
}

bool contains(const D3D11_BOX& outer, const D3D11_BOX& inner) {
  return outer.left <= inner.left && inner.right <= outer.right &&
         outer.top <= inner.top && inner.bottom <= outer.bottom;
}

D3D11_BOX bounds(const D3D11_BOX& a, const D3D11_BOX& b) {
  return {a.left < b.left ? a.left : b.left, a.top < b.top ? a.top : b.top, 0,
          a.right > b.right ? a.right : b.right, a.bottom > b.bottom ? a.bottom : b.bottom, 1};
}

// Joins boxes whose union is itself a box, so no sample is read back twice.
void add_box(CopyPlan& plan, D3D11_BOX box) {
  for (UINT32 i = 0; i < plan.count;) {
    const D3D11_BOX& other = plan.boxes[i];
    if (contains(other, box)) return;
    const bool stacked = other.left == box.left && other.right == box.right &&
                         other.top <= box.bottom && box.top <= other.bottom;
    const bool adjacent = other.top == box.top && other.bottom == box.bottom &&
                          other.left <= box.right && box.left <= other.right;
    if (contains(box, other) || stacked || adjacent) {
      box = bounds(box, other);
      plan.boxes[i] = plan.boxes[--plan.count];
      i = 0;
    } else {
      ++i;
    }
  }
  if (plan.count < kMaxBoxes) {
    plan.boxes[plan.count++] = box;
    return;
  }
  // Too many separate parts: read back their common bounds instead.
  for (UINT32 i = 0; i < plan.count; ++i) box = bounds(box, plan.boxes[i]);
  plan.count = 1;
  plan.boxes[0] = box;
}

// FreeRDP converts only the region rectangles of each bitstream
// (yuv420_context_decode, yuv444_context_decode). Its YUV primitives (generic,
// SSE4.1, NEON) read luma inside a rectangle and chroma inside its
// even-aligned bounds, so pixels elsewhere in the planes never reach the
// output. AVC444v2 also reads the right half of auxiliary rows, so AVC444
// keeps whole rows. A two-sample margin does not depend on how a primitive
// rounds odd edges.
CopyPlan plan_copy(UINT32 stream, UINT width, UINT height) {
  CopyPlan plan;
  const RegionScope& scope = region_scope;
  if (!scope.set || stream >= 2) return plan;
  plan.whole = false;
  for (UINT32 i = 0; i < scope.counts[stream]; ++i) {
    const RECTANGLE_16& r = scope.rects[stream][i];
    // FreeRDP rejects this update after decoding it. Keep the full copy.
    if (r.left >= r.right || r.top >= r.bottom || r.right > width || r.bottom > height)
      return CopyPlan{};
    const UINT left = r.left & ~1u, top = r.top & ~1u;
    const UINT right = (r.right + 1u) & ~1u, bottom = (r.bottom + 1u) & ~1u;
    D3D11_BOX box = {left > 2 ? left - 2 : 0, top > 2 ? top - 2 : 0, 0,
                     right + 2 < width ? right + 2 : width,
                     bottom + 2 < height ? bottom + 2 : height, 1};
    if (scope.whole_rows) {
      box.left = 0;
      box.right = width;
    }
    add_box(plan, box);
  }
  return plan;
}

// Sizes FreeRDP's I420 planes. Reallocated planes hold no earlier picture,
// so the read back then covers the whole picture.
HRESULT ensure_planes(H264_CONTEXT* h264, const Decoder& decoder, CopyPlan& plan) {
  const BYTE* const planes[3] = {h264->pYUVData[0], h264->pYUVData[1], h264->pYUVData[2]};
  const UINT32 stride = h264->iStride[0], width = h264->width, height = h264->height;
  if (!avc420_ensure_buffer(h264, decoder.width, decoder.width, decoder.height))
    return E_OUTOFMEMORY;
  if (planes[0] != h264->pYUVData[0] || planes[1] != h264->pYUVData[1] ||
      planes[2] != h264->pYUVData[2] || stride != h264->iStride[0] ||
      width != h264->width || height != h264->height)
    plan = CopyPlan{};
  return S_OK;
}

// De-interleaves NV12 chroma (UVUV...) into two I420 planes.
void split_uv(const BYTE* uv, BYTE* u, BYTE* v, UINT count) {
  UINT i = 0;
#if defined(ATERM_SSE2)
  const __m128i low = _mm_set1_epi16(0x00ff);
  for (; i + 16 <= count; i += 16) {
    const __m128i a = _mm_loadu_si128(reinterpret_cast<const __m128i*>(uv + 2 * i));
    const __m128i b = _mm_loadu_si128(reinterpret_cast<const __m128i*>(uv + 2 * i + 16));
    _mm_storeu_si128(reinterpret_cast<__m128i*>(u + i),
                     _mm_packus_epi16(_mm_and_si128(a, low), _mm_and_si128(b, low)));
    _mm_storeu_si128(reinterpret_cast<__m128i*>(v + i),
                     _mm_packus_epi16(_mm_srli_epi16(a, 8), _mm_srli_epi16(b, 8)));
  }
#endif
  for (; i < count; ++i) {
    u[i] = uv[2 * i];
    v[i] = uv[2 * i + 1];
  }
}

// FreeRDP's CPU AVC420 and AVC444 conversion expects planar I420 from both
// bitstreams. Call ensure_planes first.
HRESULT copy_planes(H264_CONTEXT* h264, const Decoder& decoder, const BYTE* source,
                    UINT pitch, UINT storage_height, size_t size, const CopyPlan& plan) {
  if (!source || pitch < decoder.width || storage_height < decoder.height ||
      size < static_cast<size_t>(pitch) * (storage_height + decoder.height / 2))
    return MF_E_BUFFERTOOSMALL;

  const D3D11_BOX whole = {0, 0, 0, decoder.width, decoder.height, 1};
  const D3D11_BOX* boxes = plan.whole ? &whole : plan.boxes;
  const UINT32 count = plan.whole ? 1 : plan.count;
  const BYTE* chroma = source + static_cast<size_t>(pitch) * storage_height;
  for (UINT32 i = 0; i < count; ++i) {
    const D3D11_BOX& box = boxes[i];
    for (UINT row = box.top; row < box.bottom; ++row)
      memcpy(h264->pYUVData[0] + static_cast<size_t>(h264->iStride[0]) * row + box.left,
             source + static_cast<size_t>(pitch) * row + box.left, box.right - box.left);
    for (UINT row = box.top / 2; row < box.bottom / 2; ++row)
      split_uv(chroma + static_cast<size_t>(pitch) * row + box.left,
               h264->pYUVData[1] + static_cast<size_t>(h264->iStride[1]) * row + box.left / 2,
               h264->pYUVData[2] + static_cast<size_t>(h264->iStride[2]) * row + box.left / 2,
               (box.right - box.left) / 2);
  }
  h264->YUVWidth = decoder.width;
  h264->YUVHeight = decoder.height;
  return S_OK;
}

HRESULT compose_texture(Decoder& decoder, ID3D11Texture2D* source, UINT slice,
                        const D3D11_TEXTURE2D_DESC& desc, const SurfaceUpdate& update) {
  auto& desktop = *update.desktop;
  // Qualify a new canvas with a complete update. Once qualified, patch only
  // RDPGFX's dirty rectangles, even though the H.264 sample covers the surface.
  if (!update.count || update.width > decoder.width || update.height > decoder.height)
    return S_FALSE;
  bool whole = false;
  for (UINT32 i = 0; i < update.count; ++i) {
    const auto& r = update.rects[i];
    if (r.left >= r.right || r.top >= r.bottom ||
        r.right > update.width || r.bottom > update.height) return S_FALSE;
    if (!r.left && !r.top && r.right == update.width && r.bottom == update.height)
      whole = true;
  }
  const bool compatible = desktop.output.Matches(decoder.device.Get(), update.width, update.height)
      && desktop.source_width == desc.Width && desktop.source_height == desc.Height;
  if ((!compatible || !desktop.valid) && !whole) return S_FALSE;

  ComPtr<ID3D11VideoDevice> video;
  ComPtr<ID3D11VideoContext> video_context;
  HRESULT hr = decoder.device.As(&video);
  if (FAILED(hr)) return hr;
  hr = decoder.context.As(&video_context);
  if (FAILED(hr)) return hr;
  if (!compatible) {
    ComPtr<IDXGIDevice> dxgi;
    ComPtr<IDXGIAdapter> adapter;
    DXGI_ADAPTER_DESC adapter_desc = {};
    if (FAILED(decoder.device.As(&dxgi)) || FAILED(dxgi->GetAdapter(&adapter)) ||
        FAILED(adapter->GetDesc(&adapter_desc)) ||
        adapter_luid(adapter_desc.AdapterLuid) != desktop.adapter_luid)
      return DXGI_ERROR_UNSUPPORTED;
    hr = desktop.output.Prepare(decoder.device.Get(), update.width, update.height);
    if (FAILED(hr)) return hr;
    desktop.converted.Reset();
    desktop.processor.Reset();
    desktop.enumerator.Reset();
    D3D11_VIDEO_PROCESSOR_CONTENT_DESC content = {};
    content.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
    content.InputWidth = desc.Width;
    content.InputHeight = desc.Height;
    content.OutputWidth = update.width;
    content.OutputHeight = update.height;
    content.InputFrameRate = content.OutputFrameRate = {60, 1};
    content.Usage = D3D11_VIDEO_USAGE_PLAYBACK_NORMAL;
    hr = video->CreateVideoProcessorEnumerator(&content, &desktop.enumerator);
    if (FAILED(hr)) return hr;
    hr = video->CreateVideoProcessor(desktop.enumerator.Get(), 0, &desktop.processor);
    if (FAILED(hr)) return hr;
    hr = decoder.device->CreateTexture2D(&desktop.output.desc, nullptr, &desktop.converted);
    if (FAILED(hr)) return hr;
    desktop.source_width = desc.Width;
    desktop.source_height = desc.Height;
  }

  D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC input_desc = {};
  input_desc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
  input_desc.Texture2D.ArraySlice = slice;
  ComPtr<ID3D11VideoProcessorInputView> input;
  hr = video->CreateVideoProcessorInputView(source, desktop.enumerator.Get(), &input_desc, &input);
  if (FAILED(hr)) return hr;
  D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC output_desc = {};
  output_desc.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
  ComPtr<ID3D11VideoProcessorOutputView> output;
  hr = video->CreateVideoProcessorOutputView(desktop.converted.Get(), desktop.enumerator.Get(),
                                            &output_desc, &output);
  if (FAILED(hr)) return hr;
  const RECT region = {0, 0, static_cast<LONG>(update.width), static_cast<LONG>(update.height)};
  auto* processor = desktop.processor.Get();
  video_context->VideoProcessorSetStreamSourceRect(processor, 0, TRUE, &region);
  video_context->VideoProcessorSetStreamDestRect(processor, 0, TRUE, &region);
  video_context->VideoProcessorSetOutputTargetRect(processor, TRUE, &region);
  D3D11_VIDEO_PROCESSOR_COLOR_SPACE yuv = {};
  // Match FreeRDP's desktop AVC420 conversion (full-range BT.709).
  yuv.YCbCr_Matrix = 1;
  yuv.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_0_255;
  video_context->VideoProcessorSetStreamColorSpace(processor, 0, &yuv);
  D3D11_VIDEO_PROCESSOR_COLOR_SPACE rgb = {};
  rgb.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_0_255;
  video_context->VideoProcessorSetOutputColorSpace(processor, &rgb);
  D3D11_VIDEO_PROCESSOR_STREAM stream = {};
  stream.Enable = TRUE;
  stream.pInputSurface = input.Get();
  hr = video_context->VideoProcessorBlt(processor, output.Get(), 0, 1, &stream);
  if (FAILED(hr)) return hr;
  for (UINT32 i = 0; i < update.count; ++i) {
    const auto& r = update.rects[i];
    const D3D11_BOX box = {r.left, r.top, 0, r.right, r.bottom, 1};
    decoder.context->CopySubresourceRegion(desktop.output.canvas.Get(), 0, r.left, r.top, 0,
                                           desktop.converted.Get(), 0, &box);
  }
  return S_OK;
}

HRESULT copy_texture(H264_CONTEXT* h264, Decoder& decoder, IMFDXGIBuffer* buffer,
                     const CopyPlan& plan, UINT32& backend) {
  ComPtr<ID3D11Texture2D> source;
  HRESULT hr = buffer->GetResource(IID_PPV_ARGS(&source));
  if (FAILED(hr)) return hr;

  ComPtr<ID3D11Device> owner;
  source->GetDevice(&owner);
  if (!decoder.device || owner.Get() != decoder.device.Get()) return E_UNEXPECTED;

  D3D11_TEXTURE2D_DESC desc = {};
  source->GetDesc(&desc);
  if (desc.Format != DXGI_FORMAT_NV12 || desc.Width < decoder.width ||
      desc.Height < decoder.height || desc.Width > kMaxSide || desc.Height > kMaxSide)
    return MF_E_INVALIDMEDIATYPE;

  UINT subresource = 0;
  hr = buffer->GetSubresourceIndex(&subresource);
  if (FAILED(hr)) return hr;
  if (subresource >= desc.MipLevels * desc.ArraySize || desc.MipLevels != 1)
    return MF_E_INVALIDMEDIATYPE;
  const bool decode_target = (desc.BindFlags & D3D11_BIND_DECODER) != 0;
  if (decode_target && texture_update.desktop && !texture_update.desktop->failed) {
    auto& desktop = *texture_update.desktop;
    const HRESULT result = compose_texture(decoder, source.Get(), subresource, desc, texture_update);
    desktop.valid = result == S_OK;
    desktop.changed = desktop.valid;
    desktop.failed = FAILED(result);
    if (desktop.failed) d3d_status("Composing DXVA texture", result);
  } else {
    aterm_gpu_desktop_invalidate(texture_update.desktop);
  }

  D3D11_TEXTURE2D_DESC previous = {};
  if (decoder.staging) decoder.staging->GetDesc(&previous);
  if (previous.Width != desc.Width || previous.Height != desc.Height) {
    decoder.staging.Reset();
    desc.ArraySize = 1;
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    desc.MiscFlags = 0;
    hr = decoder.device->CreateTexture2D(&desc, nullptr, &decoder.staging);
    if (FAILED(hr)) return hr;
  }

  if (plan.whole) {
    decoder.context->CopySubresourceRegion(decoder.staging.Get(), 0, 0, 0, 0,
                                           source.Get(), subresource, nullptr);
  } else {
    // Staging samples outside the boxes are stale and are never read. NV12
    // boxes need even edges; each also copies its chroma rows.
    for (UINT32 i = 0; i < plan.count; ++i) {
      const D3D11_BOX& box = plan.boxes[i];
      decoder.context->CopySubresourceRegion(decoder.staging.Get(), 0, box.left, box.top, 0,
                                             source.Get(), subresource, &box);
    }
  }
  D3D11_MAPPED_SUBRESOURCE map = {};
  hr = decoder.context->Map(decoder.staging.Get(), 0, D3D11_MAP_READ, 0, &map);
  if (FAILED(hr)) return hr;
  hr = copy_planes(h264, decoder, static_cast<BYTE*>(map.pData), map.RowPitch, desc.Height,
                   static_cast<size_t>(map.RowPitch) * (desc.Height + desc.Height / 2), plan);
  decoder.context->Unmap(decoder.staging.Get(), 0);
  backend = decode_target ? ATERM_DECODER_MF_DXVA : ATERM_DECODER_MF_GPU_SURFACE;
  return hr;
}

HRESULT decode(H264_CONTEXT* h264, Decoder& decoder, const BYTE* data, UINT32 length,
               UINT32 stream) {
  if (decoder.device) {
    const HRESULT removed = decoder.device->GetDeviceRemovedReason();
    if (FAILED(removed)) return removed;
  }

  HRESULT hr = submit(decoder, data, length);
  if (FAILED(hr)) return hr;
  ComPtr<IMFSample> sample;
  hr = receive(decoder, sample);
  if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
    sample.Reset();
    hr = configure_output(decoder);
    if (FAILED(hr)) return hr;
    hr = receive(decoder, sample);
  }
  if (FAILED(hr)) return hr;

  CopyPlan plan = plan_copy(stream, decoder.width, decoder.height);
  hr = ensure_planes(h264, decoder, plan);
  if (FAILED(hr)) return hr;
  ComPtr<IMFMediaBuffer> buffer;
  hr = sample->GetBufferByIndex(0, &buffer);
  if (FAILED(hr)) return hr;
  ComPtr<IMFDXGIBuffer> dxgi;
  UINT32 backend = ATERM_DECODER_MF_SOFTWARE;
  if (SUCCEEDED(buffer.As(&dxgi))) {
    hr = copy_texture(h264, decoder, dxgi.Get(), plan, backend);
  } else {
    aterm_gpu_desktop_invalidate(texture_update.desktop);
    BYTE* source = nullptr;
    DWORD bytes = 0;
    hr = buffer->Lock(&source, nullptr, &bytes);
    if (FAILED(hr)) return hr;
    hr = copy_planes(h264, decoder, source, decoder.stride, decoder.height, bytes, plan);
    const HRESULT unlocked = buffer->Unlock();
    if (SUCCEEDED(hr)) hr = unlocked;
  }

  if (SUCCEEDED(hr) && current_stats) {
    current_stats->backend = backend;
    if (backend == ATERM_DECODER_MF_DXVA)
      ++current_stats->hardware_frames;
    else if (backend == ATERM_DECODER_MF_GPU_SURFACE)
      ++current_stats->other_gpu_frames;
    else
      ++current_stats->software_frames;
  }
  return hr;
}

BOOL mf_init(H264_CONTEXT* h264) {
  // The per-surface context is created and reset before its first packet.
  // Defer opening the decoder until then and keep FreeRDP's planes in I420.
  return !h264->Compressor && !h264->hwAccel;
}

void mf_uninit(H264_CONTEXT* h264) {
  Apartment apartment;
  delete static_cast<Decoder*>(h264->pSystemData);
  h264->pSystemData = nullptr;
  for (size_t plane = 0; plane < 3; ++plane) {
    winpr_aligned_free(h264->pYUVData[plane]);
    winpr_aligned_free(h264->pOldYUVData[plane]);
    h264->pYUVData[plane] = nullptr;
    h264->pOldYUVData[plane] = nullptr;
    h264->iStride[plane] = 0;
  }
}

HRESULT ensure_decoder(H264_CONTEXT* h264) {
  if (h264->pSystemData) return S_OK;
  if (current_mode == ATERM_GRAPHICS_AUTO || current_mode == ATERM_GRAPHICS_AVC420 ||
      current_mode == ATERM_GRAPHICS_AVC444) {
    auto* decoder = new (std::nothrow) Decoder();
    if (!decoder) return E_OUTOFMEMORY;
    const HRESULT hr = start_decoder(*decoder, true);
    if (SUCCEEDED(hr)) {
      h264->pSystemData = decoder;
      return S_OK;
    }
    delete decoder;
    if (current_stats) current_stats->hardware_init_error = static_cast<UINT32>(hr);
  }

  auto* decoder = new (std::nothrow) Decoder();
  if (!decoder) return E_OUTOFMEMORY;
  const HRESULT hr = start_decoder(*decoder, false);
  if (SUCCEEDED(hr)) h264->pSystemData = decoder;
  else delete decoder;
  return hr;
}

int mf_decompress(H264_CONTEXT* h264, const BYTE* data, UINT32 length) {
  // FreeRDP decodes the bitstreams of a command in order, one call each.
  const UINT32 stream = region_scope.next++;
  if (length == 0) return 0;
  Apartment apartment;
  HRESULT hr = apartment.result;
  if (SUCCEEDED(hr)) {
    hr = length <= kMaxAccessUnit && data ? ensure_decoder(h264) : E_INVALIDARG;
    if (SUCCEEDED(hr))
      hr = decode(h264, *static_cast<Decoder*>(h264->pSystemData), data, length, stream);
  }
  if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) return 0;
  if (FAILED(hr)) {
    if (current_stats) current_stats->error = static_cast<UINT32>(hr);
    return -1;
  }
  return 1;
}
}  // namespace

extern "C" const H264_CONTEXT_SUBSYSTEM g_Subsystem_MF = {
    "Atermius Media Foundation", mf_init, mf_uninit, mf_decompress, nullptr};

UINT32 aterm_mf_probe(void) {
  Apartment apartment;
  if (FAILED(apartment.result)) return static_cast<UINT32>(apartment.result);
  Decoder decoder;
  return static_cast<UINT32>(start_decoder(decoder, false));
}

void aterm_mf_decode_scope(UINT32 mode, AtermDecoderStats* stats) {
  current_mode = mode;
  current_stats = stats;
}

AtermGpuDesktop* aterm_gpu_desktop_new(UINT64 adapter_luid) {
  return new (std::nothrow) AtermGpuDesktop(adapter_luid);
}

void aterm_gpu_desktop_free(AtermGpuDesktop* desktop) {
  delete desktop;
}

void aterm_gpu_desktop_invalidate(AtermGpuDesktop* desktop) {
  if (desktop) {
    desktop->valid = false;
    desktop->changed = false;
    desktop->snapshot.Reset();
  }
}

void* aterm_gpu_desktop_snapshot(AtermGpuDesktop* desktop) {
  if (!desktop || !desktop->valid) return nullptr;
  if (desktop->changed) {
    desktop->snapshot = desktop->output.Snapshot();
    desktop->changed = false;
    if (!desktop->snapshot) {
      desktop->failed = true;
      aterm_gpu_desktop_invalidate(desktop);
    }
  }
  return desktop->snapshot.Get();
}

void aterm_mf_texture_scope(AtermGpuDesktop* desktop, UINT32 width, UINT32 height,
                            const RECTANGLE_16* rects, UINT32 count) {
  texture_update = {desktop, width, height, rects, count};
}

void aterm_mf_region_scope(BOOL whole_rows, const RECTANGLE_16* rects, UINT32 count,
                           const RECTANGLE_16* aux_rects, UINT32 aux_count) {
  if ((!rects && count) || (!aux_rects && aux_count)) {
    region_scope = {};
    return;
  }
  region_scope = {true, whole_rows != FALSE, {rects, aux_rects}, {count, aux_count}, 0};
}

void aterm_mf_region_scope_end(void) {
  region_scope = {};
}

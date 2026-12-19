// FreeRDP targets older Windows SDK interfaces by default. Only this
// Windows 10+ backend uses the newer COM and Media Foundation APIs.
#undef WINVER
#undef _WIN32_WINNT
#define WINVER 0x0a00
#define _WIN32_WINNT 0x0a00

#include "rdp_decoder_mf.h"

#include <objbase.h>
#include <d3d10_1.h>
#include <d3d11.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <wrl/client.h>

#include <cstring>
#include <new>

#include <winpr/crt.h>

#include "h264.h"

namespace {
using Microsoft::WRL::ComPtr;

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

HRESULT attach_d3d(Decoder& decoder, IMFAttributes* attributes) {
  if (!MFGetAttributeUINT32(attributes, MF_SA_D3D11_AWARE, FALSE)) return E_NOINTERFACE;

  HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
                                D3D11_CREATE_DEVICE_VIDEO_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
                                &decoder.device, nullptr, &decoder.context);
  if (FAILED(hr)) return hr;

  ComPtr<ID3D11VideoDevice> video;
  hr = decoder.device.As(&video);
  if (FAILED(hr)) return hr;
  BOOL supported = FALSE;
  hr = video->CheckVideoDecoderFormat(&D3D11_DECODER_PROFILE_H264_VLD_NOFGT, DXGI_FORMAT_NV12,
                                     &supported);
  if (FAILED(hr)) return hr;
  if (!supported) return MF_E_UNSUPPORTED_D3D_TYPE;

  ComPtr<ID3D10Multithread> multithread;
  hr = decoder.device.As(&multithread);
  if (FAILED(hr)) return hr;
  multithread->SetMultithreadProtected(TRUE);

  UINT token = 0;
  hr = MFCreateDXGIDeviceManager(&token, &decoder.manager);
  if (FAILED(hr)) return hr;
  hr = decoder.manager->ResetDevice(decoder.device.Get(), token);
  if (FAILED(hr)) return hr;
  return decoder.transform->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER,
      reinterpret_cast<ULONG_PTR>(decoder.manager.Get()));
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
  if (FAILED(hr)) return hr;
  hr = configure_output(decoder);
  if (FAILED(hr)) return hr;
  hr = decoder.transform->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
  if (FAILED(hr)) return hr;
  return decoder.transform->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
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

// FreeRDP's CPU AVC444 compositor expects planar I420 from both bitstreams.
HRESULT copy_planes(H264_CONTEXT* h264, const Decoder& decoder, const BYTE* source,
                    UINT pitch, UINT storage_height, size_t size) {
  if (!source || pitch < decoder.width || storage_height < decoder.height ||
      size < static_cast<size_t>(pitch) * (storage_height + decoder.height / 2))
    return MF_E_BUFFERTOOSMALL;
  if (!avc420_ensure_buffer(h264, decoder.width, decoder.width, decoder.height))
    return E_OUTOFMEMORY;

  for (UINT row = 0; row < decoder.height; ++row)
    memcpy(h264->pYUVData[0] + h264->iStride[0] * row,
           source + static_cast<size_t>(pitch) * row, decoder.width);

  source += static_cast<size_t>(pitch) * storage_height;
  for (UINT row = 0; row < decoder.height / 2; ++row) {
    const BYTE* uv = source + static_cast<size_t>(pitch) * row;
    BYTE* u = h264->pYUVData[1] + h264->iStride[1] * row;
    BYTE* v = h264->pYUVData[2] + h264->iStride[2] * row;
    for (UINT column = 0; column < decoder.width / 2; ++column) {
      u[column] = uv[column * 2];
      v[column] = uv[column * 2 + 1];
    }
  }
  h264->YUVWidth = decoder.width;
  h264->YUVHeight = decoder.height;
  return S_OK;
}

HRESULT copy_texture(H264_CONTEXT* h264, Decoder& decoder, IMFDXGIBuffer* buffer,
                     UINT32& backend) {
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

  decoder.context->CopySubresourceRegion(decoder.staging.Get(), 0, 0, 0, 0,
                                         source.Get(), subresource, nullptr);
  D3D11_MAPPED_SUBRESOURCE map = {};
  hr = decoder.context->Map(decoder.staging.Get(), 0, D3D11_MAP_READ, 0, &map);
  if (FAILED(hr)) return hr;
  hr = copy_planes(h264, decoder, static_cast<BYTE*>(map.pData), map.RowPitch, desc.Height,
                   static_cast<size_t>(map.RowPitch) * (desc.Height + desc.Height / 2));
  decoder.context->Unmap(decoder.staging.Get(), 0);
  backend = decode_target ? ATERM_DECODER_MF_DXVA : ATERM_DECODER_MF_GPU_SURFACE;
  return hr;
}

HRESULT decode(H264_CONTEXT* h264, Decoder& decoder, const BYTE* data, UINT32 length) {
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

  ComPtr<IMFMediaBuffer> buffer;
  hr = sample->GetBufferByIndex(0, &buffer);
  if (FAILED(hr)) return hr;
  ComPtr<IMFDXGIBuffer> dxgi;
  UINT32 backend = ATERM_DECODER_MF_SOFTWARE;
  if (SUCCEEDED(buffer.As(&dxgi))) {
    hr = copy_texture(h264, decoder, dxgi.Get(), backend);
  } else {
    BYTE* source = nullptr;
    DWORD bytes = 0;
    hr = buffer->Lock(&source, nullptr, &bytes);
    if (FAILED(hr)) return hr;
    hr = copy_planes(h264, decoder, source, decoder.stride, decoder.height, bytes);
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
  if (current_mode == ATERM_GRAPHICS_AVC420 || current_mode == ATERM_GRAPHICS_AVC444) {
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
  if (length == 0) return 0;
  Apartment apartment;
  HRESULT hr = apartment.result;
  if (SUCCEEDED(hr)) {
    hr = length <= kMaxAccessUnit && data ? ensure_decoder(h264) : E_INVALIDARG;
    if (SUCCEEDED(hr))
      hr = decode(h264, *static_cast<Decoder*>(h264->pSystemData), data, length);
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

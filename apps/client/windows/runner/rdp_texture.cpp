#include "rdp_texture.h"

#include <d3d11.h>
#include <dxgi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <wrl/client.h>

#include <mutex>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <cstring>

#if defined(_M_X64)
#include <emmintrin.h>
#endif

#include "../../native/desktop/rdp_shared_texture.h"

namespace {
using Microsoft::WRL::ComPtr;
using flutter::EncodableValue;

// GDI orders can leave the alpha byte undefined. ANGLE samples premultiplied
// BGRA, so each copied pixel gets an opaque alpha.
void CopyOpaque(uint8_t* dst, const uint8_t* src, uint32_t pixels) {
  uint32_t i = 0;
#if defined(_M_X64)
  const __m128i alpha = _mm_set1_epi32(static_cast<int>(0xff000000u));
  for (; i + 4 <= pixels; i += 4) {
    const __m128i bgra = _mm_loadu_si128(reinterpret_cast<const __m128i*>(src + i * 4));
    _mm_storeu_si128(reinterpret_cast<__m128i*>(dst + i * 4), _mm_or_si128(bgra, alpha));
  }
#endif
  for (; i < pixels; ++i) {
    std::memcpy(dst + i * 4, src + i * 4, 3);
    dst[i * 4 + 3] = 255;
  }
}

struct Frame {
  ComPtr<ID3D11Texture2D> texture;
  FlutterDesktopGpuSurfaceDescriptor descriptor = {};
};

struct Texture {
  FlutterDesktopTextureRegistrarRef registrar = nullptr;
  ComPtr<IDXGIAdapter> adapter;
  int64_t id = -1;

  std::mutex producer_mutex;
  RdpSharedTexture upload;
  ComPtr<ID3D11Device> upload_device;
  std::vector<uint8_t> pixels;

  std::mutex frame_mutex;
  std::shared_ptr<Frame> latest;
  std::shared_ptr<Frame> imported;
  bool closed = false;

  static const FlutterDesktopGpuSurfaceDescriptor* Acquire(size_t, size_t, void* data) {
    auto& texture = *static_cast<Texture*>(data);
    std::lock_guard lock(texture.frame_mutex);
    if (!texture.latest || texture.closed) return nullptr;
    // ANGLE takes its own reference during import. Keep the prior handle
    // alive until the next import, so that a handle cannot be recycled while
    // the embedder still uses it to identify its current EGL surface.
    texture.imported = texture.latest;
    return &texture.imported->descriptor;
  }

  bool Publish(ID3D11Texture2D* surface) {
    auto frame = std::make_shared<Frame>();
    frame->texture = surface;
    ComPtr<IDXGIResource> resource;
    HANDLE shared = nullptr;
    if (FAILED(frame->texture.As(&resource)) ||
        FAILED(resource->GetSharedHandle(&shared)) || !shared) return false;
    D3D11_TEXTURE2D_DESC desc = {};
    surface->GetDesc(&desc);
    frame->descriptor.struct_size = sizeof(frame->descriptor);
    frame->descriptor.handle = shared;
    frame->descriptor.width = frame->descriptor.visible_width = desc.Width;
    frame->descriptor.height = frame->descriptor.visible_height = desc.Height;
    frame->descriptor.format = kFlutterDesktopPixelFormatBGRA8888;
    std::lock_guard lock(frame_mutex);
    if (closed) return false;
    latest = std::move(frame);
    return FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(registrar, id);
  }
};

std::mutex registry_mutex;
std::unordered_map<int64_t, std::shared_ptr<Texture>> registry;

std::shared_ptr<Texture> Find(int64_t id) {
  std::lock_guard lock(registry_mutex);
  const auto it = registry.find(id);
  return it == registry.end() ? nullptr : it->second;
}

void Unregister(int64_t id) {
  std::shared_ptr<Texture> state;
  {
    std::lock_guard lock(registry_mutex);
    auto node = registry.extract(id);
    if (node.empty()) return;
    state = std::move(node.mapped());
  }
  // A Dart worker can be uploading, and the raster callback may be active.
  // Only the unregister completion releases the callback's state.
  {
    std::lock_guard lock(state->frame_mutex);
    state->closed = true;
  }
  auto* retained = new std::shared_ptr<Texture>(std::move(state));
  FlutterDesktopTextureRegistrarUnregisterExternalTexture(
      (*retained)->registrar, id,
      [](void* data) { delete static_cast<std::shared_ptr<Texture>*>(data); },
      retained);
}

}  // namespace

struct RdpTextureChannel::State {
  explicit State(flutter::FlutterEngine* engine)
      : registrar(engine->GetRegistrarForPlugin("AtermiusRdpTexture")),
        channel(engine->messenger(), "atermius/rdp_texture",
                &flutter::StandardMethodCodec::GetInstance()) {
    channel.SetMethodCallHandler([this](const auto& call, auto result) {
      if (call.method_name() == "create") {
        auto texture = std::make_shared<Texture>();
        if (!FlutterDesktopPluginRegistrarGetGraphicsAdapter(registrar, &texture->adapter)) {
          result->Success();
          return;
        }
        DXGI_ADAPTER_DESC desc = {};
        if (FAILED(texture->adapter->GetDesc(&desc))) {
          result->Success();
          return;
        }
        texture->registrar = FlutterDesktopRegistrarGetTextureRegistrar(registrar);
        FlutterDesktopTextureInfo info = {};
        info.type = kFlutterDesktopGpuSurfaceTexture;
        info.gpu_surface_config.struct_size = sizeof(info.gpu_surface_config);
        info.gpu_surface_config.type = kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle;
        info.gpu_surface_config.callback = Texture::Acquire;
        info.gpu_surface_config.user_data = texture.get();
        texture->id = FlutterDesktopTextureRegistrarRegisterExternalTexture(texture->registrar, &info);
        if (texture->id < 0) {
          result->Success();
          return;
        }
        {
          std::lock_guard lock(registry_mutex);
          registry.emplace(texture->id, texture);
        }
        ids.insert(texture->id);
        const uint64_t luid = (uint64_t{static_cast<uint32_t>(desc.AdapterLuid.HighPart)} << 32) |
                              desc.AdapterLuid.LowPart;
        result->Success(EncodableValue(flutter::EncodableList{
            EncodableValue(texture->id), EncodableValue(static_cast<int64_t>(luid))}));
      } else if (call.method_name() == "dispose") {
        const auto* argument = call.arguments();
        if (argument && (std::holds_alternative<int64_t>(*argument) ||
                         std::holds_alternative<int32_t>(*argument))) {
          const auto id = argument->LongValue();
          if (ids.erase(id)) Unregister(id);
        }
        result->Success();
      } else {
        result->NotImplemented();
      }
    });
  }

  ~State() {
    channel.SetMethodCallHandler(nullptr);
    for (auto id : ids) Unregister(id);
  }

  FlutterDesktopPluginRegistrarRef registrar;
  flutter::MethodChannel<EncodableValue> channel;
  std::unordered_set<int64_t> ids;
};

RdpTextureChannel::RdpTextureChannel(flutter::FlutterEngine* engine)
    : state_(std::make_unique<State>(engine)) {}
RdpTextureChannel::~RdpTextureChannel() = default;

extern "C" __declspec(dllexport) int aterm_rdp_texture_present(
    int64_t id, ID3D11Texture2D* shared, const uint8_t* bgra, const uint32_t* info) {
  const auto texture = Find(id);
  if (!texture) return 0;
  std::lock_guard lock(texture->producer_mutex);
  if (shared) {
    texture->upload.canvas.Reset();
    if (texture->Publish(shared)) return 2;
  }

  const uint32_t w = info[0], h = info[1], stride = info[2];
  if (!bgra || !w || !h || w > 8192 || h > 8192 || w * h > 8192 * 4096 ||
      stride < w * 4 || stride > 65536) return 0;
  if (!texture->upload_device &&
      FAILED(D3D11CreateDevice(texture->adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                              D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
                              &texture->upload_device, nullptr, nullptr))) return 0;
  const bool full = !texture->upload.Matches(texture->upload_device.Get(), w, h);
  if (FAILED(texture->upload.Prepare(texture->upload_device.Get(), w, h))) return 0;
  const uint32_t x = full ? 0 : info[4], y = full ? 0 : info[5];
  const uint32_t rw = full ? w : info[6], rh = full ? h : info[7];
  if (!rw || !rh || x >= w || y >= h || rw > w - x || rh > h - y) return 0;
  const D3D11_BOX bounds = {x, y, 0, x + rw, y + rh, 1};
  texture->pixels.resize(static_cast<size_t>(rw) * rh * 4);
  for (UINT row = 0; row < rh; ++row)
    CopyOpaque(texture->pixels.data() + static_cast<size_t>(row) * rw * 4,
               bgra + static_cast<size_t>(stride) * (y + row) + x * 4, rw);
  texture->upload.context->UpdateSubresource(texture->upload.canvas.Get(), 0, &bounds,
                                            texture->pixels.data(), rw * 4, 0);
  auto snapshot = texture->upload.Snapshot();
  return snapshot && texture->Publish(snapshot.Get()) ? 1 : 0;
}

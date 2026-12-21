#ifndef ATERMIUS_RDP_SHARED_TEXTURE_H
#define ATERMIUS_RDP_SHARED_TEXTURE_H

#include <d3d11_4.h>
#include <wrl/client.h>

#include <cstdint>

// The producer owns the mutable desktop. Each exported texture is an
// immutable snapshot for ANGLE on another D3D11 device on the same adapter.
// Snapshots are not recycled: the producer cannot tell when ANGLE's device
// has finished sampling a texture it has replaced.
struct RdpSharedTexture {
  struct Event {
    HANDLE handle = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    Event() = default;
    Event(const Event&) = delete;
    Event& operator=(const Event&) = delete;
    ~Event() {
      if (handle) CloseHandle(handle);
    }
  };

  Microsoft::WRL::ComPtr<ID3D11Device> device;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> context;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> canvas;
  Microsoft::WRL::ComPtr<ID3D11Query> ready;
  // D3D11.4 fence, when the driver has one: the wait blocks on an event
  // instead of spinning. Without it the event query is polled.
  Microsoft::WRL::ComPtr<ID3D11Fence> fence;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext4> signaller;
  Event fence_event;
  UINT64 fence_value = 0;
  D3D11_TEXTURE2D_DESC desc = {};

  bool Matches(ID3D11Device* owner, UINT width, UINT height) const {
    return canvas && device.Get() == owner && desc.Width == width && desc.Height == height;
  }

  HRESULT Prepare(ID3D11Device* owner, UINT width, UINT height) {
    if (Matches(owner, width, height)) return S_OK;
    canvas.Reset();
    ready.Reset();
    fence.Reset();
    signaller.Reset();
    fence_value = 0;
    device = owner;
    owner->GetImmediateContext(&context);
    desc = {};
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
    D3D11_QUERY_DESC query = {D3D11_QUERY_EVENT, 0};
    HRESULT hr = device->CreateQuery(&query, &ready);
    if (FAILED(hr)) return hr;
    Microsoft::WRL::ComPtr<ID3D11Device5> device5;
    if (!fence_event.handle || FAILED(device.As(&device5)) || FAILED(context.As(&signaller)) ||
        FAILED(device5->CreateFence(0, D3D11_FENCE_FLAG_NONE, IID_PPV_ARGS(&fence)))) {
      fence.Reset();
      signaller.Reset();
    }
    return device->CreateTexture2D(&desc, nullptr, &canvas);
  }

  Microsoft::WRL::ComPtr<ID3D11Texture2D> Snapshot() {
    return Snapshot(device ? device->GetDeviceRemovedReason() : E_POINTER);
  }

  Microsoft::WRL::ComPtr<ID3D11Texture2D> Snapshot(HRESULT device_status) {
    if (FAILED(device_status) || !canvas) return {};
    Microsoft::WRL::ComPtr<ID3D11Texture2D> frame;
    D3D11_TEXTURE2D_DESC shared = desc;
    shared.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
    if (FAILED(device->CreateTexture2D(&shared, nullptr, &frame))) return {};
    context->CopyResource(frame.Get(), canvas.Get());
    // Marking the Flutter texture available is not a GPU fence. Wait for
    // writes to finish before giving ANGLE the handle, including on WARP.
    const ULONGLONG start = GetTickCount64();
    if (fence && SUCCEEDED(signaller->Signal(fence.Get(), fence_value + 1))) {
      const UINT64 value = ++fence_value;
      context->Flush();
      for (;;) {
        // UINT64_MAX means the device was removed.
        const UINT64 done = fence->GetCompletedValue();
        if (done == UINT64_MAX) return {};
        if (done >= value) return frame;
        const ULONGLONG waited = GetTickCount64() - start;
        if (waited >= 40 || FAILED(fence->SetEventOnCompletion(value, fence_event.handle)))
          return {};
        // The auto-reset event can still hold an earlier, abandoned value.
        WaitForSingleObject(fence_event.handle, static_cast<DWORD>(40 - waited));
      }
    }
    context->End(ready.Get());
    context->Flush();
    do {
      const HRESULT hr = context->GetData(ready.Get(), nullptr, 0,
                                          D3D11_ASYNC_GETDATA_DONOTFLUSH);
      if (hr == S_OK) return frame;
      if (FAILED(hr)) break;
      SwitchToThread();
    } while (GetTickCount64() - start < 40);
    return {};
  }
};

#endif

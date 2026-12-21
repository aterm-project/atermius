// Compile with cl /EHsc /std:c++17 rdp_shared_texture_test.cpp d3d11.lib dxgi.lib.
#include <dxgi1_2.h>
#include <cstdio>
#include <initializer_list>

#include "../../apps/client/native/desktop/rdp_shared_texture.h"

using Microsoft::WRL::ComPtr;

static bool verify(ID3D11Device* consumer, ID3D11Texture2D* frame, UINT width, UINT height,
                   UINT32 outer, UINT32 center) {
  if (!frame) return false;
  ComPtr<IDXGIResource> resource;
  HANDLE handle = nullptr;
  if (FAILED(frame->QueryInterface(IID_PPV_ARGS(&resource))) ||
      FAILED(resource->GetSharedHandle(&handle))) return false;
  ComPtr<ID3D11Texture2D> imported;
  if (FAILED(consumer->OpenSharedResource(handle, IID_PPV_ARGS(&imported)))) return false;
  D3D11_TEXTURE2D_DESC desc = {};
  imported->GetDesc(&desc);
  if (desc.Width != width || desc.Height != height) return false;
  desc.Usage = D3D11_USAGE_STAGING;
  desc.BindFlags = 0;
  desc.MiscFlags = 0;
  desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  ComPtr<ID3D11Texture2D> staging;
  if (FAILED(consumer->CreateTexture2D(&desc, nullptr, &staging))) return false;
  ComPtr<ID3D11DeviceContext> commands;
  consumer->GetImmediateContext(&commands);
  commands->CopyResource(staging.Get(), imported.Get());
  D3D11_MAPPED_SUBRESOURCE map = {};
  if (FAILED(commands->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &map))) return false;
  auto* start = static_cast<const BYTE*>(map.pData);
  const auto* first = reinterpret_cast<const UINT32*>(start);
  const auto* row = reinterpret_cast<const UINT32*>(start + (height / 2) * map.RowPitch);
  const bool correct = first[0] == outer && row[width / 2] == center;
  commands->Unmap(staging.Get(), 0);
  return correct;
}

// use_fence false drops the D3D11 fence so that the event query is tested.
static bool run(bool use_fence) {
  // WARP keeps this test independent of a video decode adapter. A second
  // D3D11 device represents ANGLE importing the immutable DXGI handle.
  ComPtr<ID3D11Device> producer, consumer;
  for (auto* device : {producer.GetAddressOf(), consumer.GetAddressOf()}) {
    if (FAILED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr,
                                 D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
                                 device, nullptr, nullptr))) return false;
  }

  constexpr UINT32 base = 0xff1020b0, patch = 0xffc04010;
  RdpSharedTexture desktop;
  if (FAILED(desktop.Prepare(producer.Get(), 8, 8))) return false;
  if (!use_fence) desktop.fence.Reset();
  printf("Snapshot wait: %s\n", desktop.fence ? "D3D11 fence event" : "event query");
  UINT32 initial[64];
  for (auto& pixel : initial) pixel = base;
  desktop.context->UpdateSubresource(desktop.canvas.Get(), 0, nullptr, initial, 8 * 4, 0);
  auto old = desktop.Snapshot();
  const D3D11_BOX rect = {4, 4, 0, 5, 5, 1};
  desktop.context->UpdateSubresource(desktop.canvas.Get(), 0, &rect, &patch, 4, 0);
  auto increment = desktop.Snapshot();
  if (!verify(consumer.Get(), old.Get(), 8, 8, base, base) ||
      !verify(consumer.Get(), increment.Get(), 8, 8, base, patch)) return false;

  // Held snapshots keep their own pixels while later ones are taken.
  ComPtr<ID3D11Texture2D> held[6];
  UINT32 colors[6];
  for (UINT32 i = 0; i < 6; ++i) {
    colors[i] = 0xff000000 | (0x203040 * (i + 1));
    desktop.context->UpdateSubresource(desktop.canvas.Get(), 0, &rect, &colors[i], 4, 0);
    held[i] = desktop.Snapshot();
  }
  for (UINT32 i = 0; i < 6; ++i)
    if (!verify(consumer.Get(), held[i].Get(), 8, 8, base, colors[i])) return false;

  if (FAILED(desktop.Prepare(producer.Get(), 4, 6))) return false;
  if (!use_fence) desktop.fence.Reset();
  desktop.context->UpdateSubresource(desktop.canvas.Get(), 0, nullptr, initial, 4 * 4, 0);
  auto resized = desktop.Snapshot();
  if (!verify(consumer.Get(), resized.Get(), 4, 6, base, base) ||
      !verify(consumer.Get(), increment.Get(), 8, 8, base, patch) ||
      !verify(consumer.Get(), held[0].Get(), 8, 8, base, colors[0])) return false;

  // Simulate the error returned by GetDeviceRemovedReason in the producer.
  // The previously imported snapshot must survive rejection of a new frame.
  if (desktop.Snapshot(DXGI_ERROR_DEVICE_REMOVED) ||
      !verify(consumer.Get(), resized.Get(), 4, 6, base, base)) return false;
  puts("Simulated DXGI_ERROR_DEVICE_REMOVED rejected the next snapshot");
  return true;
}

int main() {
  const bool ok = run(true) && run(false);
  puts(ok ? "DXGI sharing, incremental pixels, resize, lifetime and device removal PASS"
          : "DXGI shared texture test FAILED");
  return ok ? 0 : 1;
}

#include "file_drag_out.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <ole2.h>
#include <shldisp.h>
#include <shlobj.h>

#include <utility>

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

// Posted by "start" so DoDragDrop runs from the window's message loop.
constexpr UINT kStartDragMessage = WM_APP + 0x4D1;
// At most what Dart offers in one drag.
constexpr size_t kMaxPaths = 64;
// Where the view's drag is released: far from any drop target.
constexpr SHORT kNowhere = -32000;

std::wstring Utf16FromUtf8(const std::string &utf8) {
  if (utf8.empty())
    return std::wstring();
  const int length =
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
                          static_cast<int>(utf8.size()), nullptr, 0);
  if (length <= 0)
    return std::wstring();
  std::wstring utf16(length, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
                      static_cast<int>(utf8.size()), utf16.data(), length);
  return utf16;
}

const EncodableValue *Lookup(const EncodableMap &map, const char *name) {
  const auto item = map.find(EncodableValue(name));
  return item == map.end() ? nullptr : &item->second;
}

std::optional<int64_t> IntOf(const EncodableValue *value) {
  if (!value)
    return std::nullopt;
  if (const auto value32 = std::get_if<int32_t>(value))
    return *value32;
  if (const auto value64 = std::get_if<int64_t>(value))
    return *value64;
  return std::nullopt;
}

// A DROPFILES block (CF_HDROP) naming [paths].
HGLOBAL DropFiles(const std::vector<std::wstring> &paths) {
  size_t characters = 1;
  for (const auto &path : paths)
    characters += path.size() + 1;
  const size_t size = sizeof(DROPFILES) + characters * sizeof(wchar_t);
  HGLOBAL memory = GlobalAlloc(GHND, size);
  if (!memory)
    return nullptr;
  auto *drop = static_cast<DROPFILES *>(GlobalLock(memory));
  if (!drop) {
    GlobalFree(memory);
    return nullptr;
  }
  drop->pFiles = sizeof(DROPFILES);
  drop->fWide = TRUE;
  auto *text = reinterpret_cast<wchar_t *>(reinterpret_cast<BYTE *>(drop) +
                                           sizeof(DROPFILES));
  for (const auto &path : paths) {
    memcpy(text, path.c_str(), (path.size() + 1) * sizeof(wchar_t));
    text += path.size() + 1;
  }
  *text = L'\0';
  GlobalUnlock(memory);
  return memory;
}

HGLOBAL DropEffect(DWORD effect) {
  HGLOBAL memory = GlobalAlloc(GHND, sizeof(DWORD));
  if (!memory)
    return nullptr;
  auto *value = static_cast<DWORD *>(GlobalLock(memory));
  if (!value) {
    GlobalFree(memory);
    return nullptr;
  }
  *value = effect;
  GlobalUnlock(memory);
  return memory;
}

} // namespace

// The dragged entries for the receiver. Lives on this (the UI) thread's
// apartment: receivers in other processes reach it through COM, which
// dispatches their calls here from the message loop.
class FileDragDataObject final : public IDataObject,
                                 public IDataObjectAsyncCapability {
public:
  enum class Produced { kNotAsked, kRunning, kComplete, kFailed };

  FileDragDataObject(FileDragOut *owner, int64_t id,
                     std::vector<std::wstring> paths)
      : owner_(owner), id_(id), paths_(std::move(paths)),
        preferred_effect_(RegisterClipboardFormatW(L"Preferred DropEffect")) {
  }

  int64_t id() const { return id_; }
  Produced produced() const { return produced_; }
  void set_produced(Produced produced) { produced_ = produced; }
  void Dropped() { dropped_ = true; }
  void Detach() { owner_ = nullptr; }

  // IUnknown
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void **object) override {
    if (!object)
      return E_POINTER;
    if (riid == IID_IUnknown || riid == IID_IDataObject) {
      *object = static_cast<IDataObject *>(this);
    } else if (riid == __uuidof(IDataObjectAsyncCapability)) {
      *object = static_cast<IDataObjectAsyncCapability *>(this);
    } else {
      *object = nullptr;
      return E_NOINTERFACE;
    }
    AddRef();
    return S_OK;
  }
  ULONG STDMETHODCALLTYPE AddRef() override {
    return InterlockedIncrement(&references_);
  }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG left = InterlockedDecrement(&references_);
    if (left == 0) {
      if (owner_)
        owner_->Forget(this);
      delete this;
    }
    return left;
  }

  // IDataObject
  HRESULT STDMETHODCALLTYPE GetData(FORMATETC *format,
                                    STGMEDIUM *medium) override {
    if (!format || !medium)
      return E_INVALIDARG;
    if (!(format->tymed & TYMED_HGLOBAL) ||
        format->dwAspect != DVASPECT_CONTENT) {
      return DV_E_FORMATETC;
    }
    HGLOBAL memory = nullptr;
    if (format->cfFormat == CF_HDROP) {
      // Before the drop the receiver only looks at the names. Once dropped,
      // the files must exist when this returns.
      if (dropped_ && (!owner_ || !owner_->Produce(this)))
        return E_FAIL;
      memory = DropFiles(paths_);
    } else if (format->cfFormat == preferred_effect_) {
      memory = DropEffect(DROPEFFECT_COPY);
    } else {
      return DV_E_FORMATETC;
    }
    if (!memory)
      return E_OUTOFMEMORY;
    medium->tymed = TYMED_HGLOBAL;
    medium->hGlobal = memory;
    medium->pUnkForRelease = nullptr;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC *, STGMEDIUM *) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC *format) override {
    if (!format)
      return E_INVALIDARG;
    if (format->dwAspect != DVASPECT_CONTENT ||
        !(format->tymed & TYMED_HGLOBAL)) {
      return DV_E_FORMATETC;
    }
    return format->cfFormat == CF_HDROP ||
                   format->cfFormat == preferred_effect_
               ? S_OK
               : DV_E_FORMATETC;
  }
  HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC *,
                                                  FORMATETC *out) override {
    if (out)
      out->ptd = nullptr;
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE SetData(FORMATETC *, STGMEDIUM *, BOOL) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD direction,
                                          IEnumFORMATETC **formats) override {
    if (!formats)
      return E_INVALIDARG;
    *formats = nullptr;
    if (direction != DATADIR_GET)
      return E_NOTIMPL;
    FORMATETC offered[2] = {
        {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL},
        {static_cast<CLIPFORMAT>(preferred_effect_), nullptr, DVASPECT_CONTENT,
         -1, TYMED_HGLOBAL},
    };
    return SHCreateStdEnumFmtEtc(preferred_effect_ ? 2 : 1, offered, formats);
  }
  HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC *, DWORD, IAdviseSink *,
                                    DWORD *) override {
    return OLE_E_ADVISENOTSUPPORTED;
  }
  HRESULT STDMETHODCALLTYPE DUnadvise(DWORD) override {
    return OLE_E_ADVISENOTSUPPORTED;
  }
  HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA **) override {
    return OLE_E_ADVISENOTSUPPORTED;
  }

  // IDataObjectAsyncCapability: the Explorer asks for the files after the
  // drop returned and copies them on its own thread.
  HRESULT STDMETHODCALLTYPE SetAsyncMode(BOOL async) override {
    async_ = async;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE GetAsyncMode(BOOL *async) override {
    if (!async)
      return E_INVALIDARG;
    *async = async_;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE StartOperation(IBindCtx *) override {
    in_operation_ = TRUE;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE InOperation(BOOL *in_operation) override {
    if (!in_operation)
      return E_INVALIDARG;
    *in_operation = in_operation_;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE EndOperation(HRESULT, IBindCtx *, DWORD) override {
    in_operation_ = FALSE;
    if (owner_)
      owner_->Finished(id_);
    return S_OK;
  }

private:
  ~FileDragDataObject() = default;

  LONG references_ = 1;
  FileDragOut *owner_;
  const int64_t id_;
  const std::vector<std::wstring> paths_;
  const UINT preferred_effect_;
  bool dropped_ = false;
  Produced produced_ = Produced::kNotAsked;
  BOOL async_ = TRUE;
  BOOL in_operation_ = FALSE;
};

namespace {

// Ends the OLE drag on release (a drop) or Esc, and gives the drag back to
// the view when the pointer returns over it.
class FileDragSource final : public IDropSource {
public:
  FileDragSource(FileDragOut *owner, FileDragDataObject *data)
      : owner_(owner), data_(data) {}

  bool reentered() const { return reentered_; }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void **object) override {
    if (!object)
      return E_POINTER;
    if (riid == IID_IUnknown || riid == IID_IDropSource) {
      *object = static_cast<IDropSource *>(this);
      AddRef();
      return S_OK;
    }
    *object = nullptr;
    return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override {
    return InterlockedIncrement(&references_);
  }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG left = InterlockedDecrement(&references_);
    if (left == 0)
      delete this;
    return left;
  }

  HRESULT STDMETHODCALLTYPE QueryContinueDrag(BOOL escape,
                                              DWORD keys) override {
    if (escape)
      return DRAGDROP_S_CANCEL;
    if (!(keys & MK_LBUTTON)) {
      data_->Dropped();
      return DRAGDROP_S_DROP;
    }
    if (owner_->OverView()) {
      reentered_ = true;
      return DRAGDROP_S_CANCEL;
    }
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE GiveFeedback(DWORD) override {
    return DRAGDROP_S_USEDEFAULTCURSORS;
  }

private:
  ~FileDragSource() = default;

  LONG references_ = 1;
  FileDragOut *owner_;
  FileDragDataObject *data_;
  bool reentered_ = false;
};

} // namespace

FileDragOut::FileDragOut(flutter::BinaryMessenger *messenger, HWND window,
                         HWND view)
    : window_(window), view_(view), alive_(std::make_shared<bool>(true)) {
  // DoDragDrop needs OLE on this thread (COM alone is not enough).
  ole_initialized_ = SUCCEEDED(OleInitialize(nullptr));
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "atermius/file_drag_out",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        if (call.method_name() == "start") {
          result->Success(EncodableValue(Start(call.arguments())));
        } else {
          result->NotImplemented();
        }
      });
}

FileDragOut::~FileDragOut() {
  *alive_ = false;
  channel_->SetMethodCallHandler(nullptr);
  for (auto *data : live_)
    data->Detach();
  live_.clear();
  if (ole_initialized_)
    OleUninitialize();
}

bool FileDragOut::Start(const EncodableValue *arguments) {
  const auto map = arguments ? std::get_if<EncodableMap>(arguments) : nullptr;
  if (!map || dragging_ || waiting_ > 0 || pending_ || !ole_initialized_)
    return false;
  const auto id = IntOf(Lookup(*map, "id"));
  const auto paths_value = Lookup(*map, "paths");
  const auto paths =
      paths_value ? std::get_if<EncodableList>(paths_value) : nullptr;
  if (!id || !paths || paths->empty() || paths->size() > kMaxPaths)
    return false;
  Request request;
  request.id = *id;
  for (const auto &value : *paths) {
    const auto text = std::get_if<std::string>(&value);
    if (!text)
      return false;
    auto path = Utf16FromUtf8(*text);
    // Absolute drive or UNC paths only.
    if (path.size() < 3 ||
        !((path[1] == L':' && path[2] == L'\\') ||
          (path[0] == L'\\' && path[1] == L'\\'))) {
      return false;
    }
    request.paths.push_back(std::move(path));
  }
  if (!ButtonHeld())
    return false;
  pending_ = std::move(request);
  if (!PostMessage(window_, kStartDragMessage, 0, 0)) {
    pending_.reset();
    return false;
  }
  return true;
}

std::optional<LRESULT> FileDragOut::HandleMessage(UINT message, WPARAM,
                                                  LPARAM) {
  if (message != kStartDragMessage)
    return std::nullopt;
  RunDrag();
  return 0;
}

bool FileDragOut::ButtonHeld() const {
  // The physical button behind the primary (left) one.
  const int key = GetSystemMetrics(SM_SWAPBUTTON) ? VK_RBUTTON : VK_LBUTTON;
  return (GetAsyncKeyState(key) & 0x8000) != 0;
}

bool FileDragOut::OverView() const {
  POINT point{};
  if (!GetCursorPos(&point))
    return false;
  const HWND hit = WindowFromPoint(point);
  return hit && (hit == view_ || IsChild(view_, hit));
}

void FileDragOut::RunDrag() {
  if (!pending_)
    return;
  const Request request = std::move(*pending_);
  pending_.reset();
  // A nested loop (a modal dialog, or GetData waiting for Dart) must not
  // start another drag.
  if (dragging_ || waiting_ > 0 || !ButtonHeld()) {
    ReleaseView();
    Notify("ended", request.id, "cancelled");
    return;
  }
  auto *data = new FileDragDataObject(this, request.id, request.paths);
  auto *source = new FileDragSource(this, data);
  live_.insert(data);
  // The view tracks the mouse leaving it and would end its pointer (and
  // with it the in-window drag) once OLE holds the mouse outside.
  TRACKMOUSEEVENT stop{sizeof(stop), TME_LEAVE | TME_CANCEL, view_, 0};
  TrackMouseEvent(&stop);
  dragging_ = true;
  const auto alive = alive_;
  DWORD effect = DROPEFFECT_NONE;
  const HRESULT result =
      DoDragDrop(data, source, DROPEFFECT_COPY, &effect);
  const bool reentered = source->reentered();
  source->Release();
  if (!*alive) {
    // The window went during the drag.
    data->Release();
    return;
  }
  dragging_ = false;
  const char *outcome = reentered                   ? "reentered"
                        : result == DRAGDROP_S_DROP ? "dropped"
                                                    : "cancelled";
  if (reentered && ButtonHeld()) {
    // The held button's moves and release go to the view again.
    SetCapture(view_);
  } else {
    ReleaseView();
  }
  // Watching for the mouse leaving the view again, as the view itself did.
  TRACKMOUSEEVENT track{sizeof(track), TME_LEAVE, view_, 0};
  TrackMouseEvent(&track);
  // The receiver keeps its own reference while it copies.
  data->Release();
  Notify("ended", request.id, outcome);
}

void FileDragOut::ReleaseView() {
  // Far from every drop target, so the in-window drag ends as cancelled.
  SendMessage(view_, WM_LBUTTONUP, 0,
              MAKELPARAM(static_cast<WORD>(kNowhere),
                         static_cast<WORD>(kNowhere)));
}

bool FileDragOut::Produce(FileDragDataObject *data) {
  using Produced = FileDragDataObject::Produced;
  if (data->produced() == Produced::kNotAsked) {
    data->set_produced(Produced::kRunning);
    // Kept alive until Dart answers, whatever the receiver does meanwhile.
    data->AddRef();
    auto answer = [data](bool complete) {
      data->set_produced(complete ? Produced::kComplete : Produced::kFailed);
      data->Release();
    };
    channel_->InvokeMethod(
        "produce",
        std::make_unique<EncodableValue>(EncodableMap{
            {EncodableValue("id"), EncodableValue(data->id())}}),
        std::make_unique<flutter::MethodResultFunctions<EncodableValue>>(
            [answer](const EncodableValue *value) {
              const auto complete =
                  value ? std::get_if<bool>(value) : nullptr;
              answer(complete && *complete);
            },
            [answer](const std::string &, const std::string &,
                     const EncodableValue *) { answer(false); },
            [answer]() { answer(false); }));
  }
  // The receiver waits in GetData. Dart runs on this thread, so the loop
  // keeps every message flowing until the download is done or failed.
  const auto alive = alive_;
  data->AddRef();
  ++waiting_;
  bool quit = false;
  WPARAM quit_code = 0;
  while (data->produced() == Produced::kRunning && *alive && !quit) {
    MsgWaitForMultipleObjectsEx(0, nullptr, INFINITE, QS_ALLINPUT,
                                MWMO_INPUTAVAILABLE);
    MSG message;
    while (PeekMessage(&message, nullptr, 0, 0, PM_REMOVE)) {
      if (message.message == WM_QUIT) {
        quit = true;
        quit_code = message.wParam;
        break;
      }
      TranslateMessage(&message);
      DispatchMessage(&message);
      if (data->produced() != Produced::kRunning || !*alive)
        break;
    }
  }
  if (*alive)
    --waiting_;
  // The application is closing: the outer loop ends as it would have.
  if (quit)
    PostQuitMessage(static_cast<int>(quit_code));
  const bool complete = data->produced() == Produced::kComplete;
  data->Release();
  return complete;
}

void FileDragOut::Finished(int64_t id) { Notify("finished", id, nullptr); }

void FileDragOut::Forget(FileDragDataObject *data) { live_.erase(data); }

void FileDragOut::Notify(const char *method, int64_t id, const char *result) {
  if (!channel_)
    return;
  EncodableMap arguments{{EncodableValue("id"), EncodableValue(id)}};
  if (result)
    arguments[EncodableValue("result")] = EncodableValue(result);
  channel_->InvokeMethod(method,
                         std::make_unique<EncodableValue>(std::move(arguments)));
}

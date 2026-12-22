// Atermius direct RDP engine. Each instance belongs to one Dart worker isolate.
// FreeRDP (Apache-2.0) performs protocol negotiation, NLA, TLS, raster decoding
// and the device/audio/camera virtual channels.
#include <stdlib.h>
#include <stdio.h>
#include <ctype.h>
#include <string.h>
#include <limits.h>
#include <freerdp/freerdp.h>
#include <freerdp/settings.h>
#include <freerdp/addin.h>
#include <freerdp/client/channels.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/graphics.h>
#include <freerdp/codec/color.h>
#include <freerdp/input.h>
#include <freerdp/client/cmdline.h>
#include <freerdp/client/disp.h>
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
#include <freerdp/client/rdpgfx.h>
#include <freerdp/codecs.h>
#include <freerdp/gdi/gfx.h>
#include "rdp_decoder_mf.h"
#endif
#include <freerdp/transport_io.h>
#if defined(ATERMIUS_RDP_NATIVE_TOUCH)
#include <freerdp/client/rdpei.h>
#endif
#include <freerdp/client/cliprdr.h>
#include <freerdp/channels/channels.h>
#include <freerdp/channels/rdpdr.h>
#if defined(ATERMIUS_RDP_DEVICES)
#include <freerdp/client/rdpdr.h>
#endif
#if defined(ATERMIUS_RDP_USB)
#include <urbdrc_main.h>
#if defined(_WIN32)
int aterm_usb_list_windows(char* out, unsigned capacity);
#else
#include <unistd.h>
#endif
#endif
#include <winpr/synch.h>
#include <winpr/interlocked.h>
#include <winpr/sysinfo.h>
#include <winpr/wlog.h>
#include <openssl/pem.h>
#include <openssl/x509.h>
#include <openssl/crypto.h>
#if defined(_WIN32) && defined(ATERMIUS_RDP_AUDIO)
#include <mmsystem.h>
// A Windows client without a capture endpoint (a VM or server without a sound
// device) makes FreeRDP's winmm audin backend fail while channels connect, and
// FreeRDP then aborts the whole connection (ERRCONNECT_POST_CONNECT_FAILED,
// 0x20003). Such a client connects without capture instead. Playback does not
// need this: freerdp_audio.cmake keeps the channel without a device.
static BOOL win_audio_in_available(void) { return waveInGetNumDevs() > 0; }
#endif
#if defined(__APPLE__) && defined(ATERMIUS_RDP_AUDIO)
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
void aterm_ios_audio_begin(void); // audio_session_ios.m
void aterm_ios_audio_end(void);
#define ATERMIUS_IOS_AUDIO
#endif
#endif
#ifdef _WIN32
#define API __declspec(dllexport)
#else
#define API __attribute__((visibility("default")))
#endif
#if defined(__ANDROID__)
#include <sys/stat.h>
#include <pthread.h>
#include <jni.h>
// WinPR's Android string conversion (libwinpr/crt/unicode_android.c) asserts a
// JavaVM, which only WinPR's own JNI_OnLoad (libwinpr/utils/android.c, exported
// through android/exports.map) records. The app runs it with
// System.loadLibrary("atermius_rdp"); a dart:ffi dlopen alone never does. Until
// then the engine refuses to start instead of aborting the process.
extern JavaVM* jniVm;
static int jvm_ready(void) { return __atomic_load_n(&jniVm, __ATOMIC_ACQUIRE) != NULL; }
// FreeRDP refuses to create settings without HOME (upstream aFreeRDP sets it to
// the app files directory); Android app processes have none. Dart passes an
// app-private directory before the first connection. An existing HOME is kept.
static pthread_mutex_t home_lock = PTHREAD_MUTEX_INITIALIZER;
API int aterm_rdp_set_home(const char* dir) {
  if (!jvm_ready()) return 0;
  if (!dir || dir[0] != '/' || strlen(dir) >= PATH_MAX) return 0;
  struct stat st;
  if (stat(dir, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;
  pthread_mutex_lock(&home_lock);
  const char* current = getenv("HOME");
  int ok = (current && *current) ? 1 : setenv("HOME", dir, 0) == 0;
  pthread_mutex_unlock(&home_lock);
  return ok;
}
#elif defined(__APPLE__)
#include <TargetConditionals.h>
#include <sys/stat.h>
#include <pthread.h>
// On iOS/macOS sandboxed containers, point XDG_CONFIG_HOME (and missing HOME)
// to an app-writable Application Support directory so FreeRDP never tries to
// mkdir inside an unwritable container root.
static pthread_mutex_t home_lock = PTHREAD_MUTEX_INITIALIZER;
API int aterm_rdp_set_home(const char* dir) {
  if (!dir || dir[0] != '/' || strlen(dir) >= PATH_MAX) return 0;
  struct stat st;
  if (stat(dir, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;
  pthread_mutex_lock(&home_lock);
  const char* xdg = getenv("XDG_CONFIG_HOME");
  int ok = (xdg && *xdg) ? 1 : setenv("XDG_CONFIG_HOME", dir, 0) == 0;
  const char* current = getenv("HOME");
  if (!current || !*current) {
    ok = ok && (setenv("HOME", dir, 0) == 0);
  }
  pthread_mutex_unlock(&home_lock);
  return ok;
}
#endif

// Feature bits; must match lib/desktop/rdp_features.dart.
#define FEATURE_CONFIG_V1 (1u << 0)
#define FEATURE_DRIVE (1u << 1)
#define FEATURE_PRINTER (1u << 2)
#define FEATURE_SMARTCARD (1u << 3)
#define FEATURE_AUDIO_OUT (1u << 4)
#define FEATURE_AUDIO_IN (1u << 5)
#define FEATURE_MULTIMON (1u << 6)
#define FEATURE_FILE_CLIPBOARD (1u << 7)
#define FEATURE_CAMERA (1u << 8)
#define FEATURE_USB (1u << 9)
#define FEATURE_NATIVE_TOUCH (1u << 10)
#define FEATURE_SSH_TUNNEL (1u << 11)
#define FEATURE_DRIVE_HOTPLUG (1u << 12)  // drives and USB devices while connected

#define MAX_DESKTOP_SIDE 8192u
#define MAX_DESKTOP_PIXELS (8192u * 4096u)
#define MAX_DRIVES 32
#define MAX_DRIVE_PATH 259  // UTF-8 bytes; FreeRDP keeps strnlen(path, MAX_PATH=260)
#define MAX_PRINTERS 1
#define MAX_MONITORS 16
#define MAX_USB 16
#define MAX_FILELIST_ITEMS 4096u
#define FILE_DESCRIPTOR_SIZE 592u
#define MAX_EVENT_BYTES (64u * 1024u * 1024u)
#define MAX_FILE_CHUNK (8u * 1024u * 1024u)
#define LOCAL_FILES_FORMAT_ID 0xC0A0u
#define FILE_GROUP_DESCRIPTOR_W "FileGroupDescriptorW"

// Events delivered to Dart through aterm_rdp_next_event.
#define EVENT_FILE_REQUEST 1  // server reads one of our offered files
#define EVENT_FILE_DATA 2     // server answered our FileContentsRequest

#if defined(ATERMIUS_RDP_CAMERA) && defined(_WIN32)
extern UINT VCAPITYPE aterm_camera_mf_entry(void* entryPoints);
#endif

// System backends of the media channels. CMakeLists.txt refuses
// ATERMIUS_RDP_AUDIO/CAMERA where none exists, so a reported feature bit
// always has a backend.
#if defined(_WIN32)
#define AUDIO_SUBSYSTEM "sys:winmm"
#define CAMERA_SUBSYSTEM "sys:mf"      // camera_mf.c, via aterm_addin_provider
#elif defined(__ANDROID__)
#define AUDIO_SUBSYSTEM "sys:opensles" // OpenSL ES, API 9+ (never AAudio: API 26+)
#define CAMERA_SUBSYSTEM "sys:android" // NDK Camera2 + MediaCodec H.264, API 24
#elif defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#define AUDIO_SUBSYSTEM "sys:ios" // RemoteIO audio unit
#else
#define AUDIO_SUBSYSTEM "sys:mac" // AVAudioEngine
#endif
#endif
// The microphone has a backend on Windows and Android only.
#if defined(ATERMIUS_RDP_AUDIO) && !defined(__APPLE__)
#define ATERMIUS_RDP_AUDIO_IN
#endif
#if defined(ATERMIUS_RDP_AUDIO) && !defined(AUDIO_SUBSYSTEM)
#error "ATERMIUS_RDP_AUDIO has no backend on this platform"
#endif
#if defined(ATERMIUS_RDP_CAMERA) && !defined(CAMERA_SUBSYSTEM)
#error "ATERMIUS_RDP_CAMERA has no backend on this platform"
#endif

static INIT_ONCE provider_once = INIT_ONCE_STATIC_INIT;
static PVIRTUALCHANNELENTRY aterm_addin_provider(LPCSTR name, LPCSTR subsystem, LPCSTR type,
                                                 DWORD flags) {
#if defined(ATERMIUS_RDP_CAMERA) && defined(_WIN32)
  // The Media Foundation camera HAL lives in this DLL rather than in the
  // FreeRDP static table; every other addin resolves exactly as before.
  // Android's Camera2 HAL is in that static table (rdpecam "android").
  if (name && subsystem && strcmp(name, "rdpecam") == 0 && strcmp(subsystem, "mf") == 0)
    return (PVIRTUALCHANNELENTRY)(void*)aterm_camera_mf_entry;
#endif
  return freerdp_channels_load_static_addin_entry(name, subsystem, type, flags);
}
static BOOL CALLBACK initialize_provider(PINIT_ONCE once, PVOID parameter, PVOID* context) {
  (void)once; (void)parameter; (void)context;
  return freerdp_register_addin_provider(aterm_addin_provider, 0) == CHANNEL_RC_OK;
}

typedef struct AtermEvent {
  struct AtermEvent* next;
  UINT32 type, stream, a, b, c;
  UINT32 length;
  BYTE data[];
} AtermEvent;

typedef struct {
  char name[32];
  char* path;
} DriveConfig;

typedef struct {
  INT32 x, y, width, height;
  BOOL primary;
} MonitorConfig;

typedef struct {
  UINT32 width, height, scale, ssh_tunnel_port;
  BOOL dynamic_resolution, clipboard, clipboard_files, microphone, smartcards, cameras;
  UINT32 audio;     // 0 local, 1 remote, 2 off
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
  UINT32 graphics;
#endif
  UINT32 printers;  // 0 off, 1 named default, 2 all
  char* printer_name;
  DriveConfig drives[MAX_DRIVES];
  UINT32 drive_count;
  MonitorConfig monitors[MAX_MONITORS];
  UINT32 monitor_count;
  char usb[MAX_USB][10];
  UINT32 usb_count;
  // Load the channel although nothing is redirected yet.
  BOOL drive_hotplug, usb_hotplug;
} AtermConfig;

typedef struct {
  rdpContext context;
  pTCPConnect tcp_connect;
  UINT32 ssh_tunnel_port;
  UINT32 revision, clipboard_revision, files_revision;
  UINT32 buttons;
  // Sound (see "sound" below): set from two threads, read with Interlocked.
  volatile LONG audio_gain, audio_devices, audio_negotiated, audio_failed, audio_session;
  BOOL audio_local;
  UINT64 audio_checked;
  BOOL connected, pin_set, disp_ready, certificate_rejected;
  BOOL clipboard_enabled, clipboard_ready, files_enabled, server_files;
  BYTE pin[32], rejected_certificate[32];
#if defined(ATERMIUS_RDP_NATIVE_TOUCH)
  RdpeiClientContext* touch;
  BOOL touch_ready;
  struct { BOOL active; INT32 x, y; } contacts[10];
#endif
  DispClientContext* disp;
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
  RdpgfxClientContext* gfx;
  pcRdpgfxSurfaceCommand gfx_surface_command;
  pcRdpgfxCreateSurface gfx_create_surface;
  UINT32 graphics_requested, graphics_active, gfx_caps, gfx_flags, gfx_codec, gfx_failure;
  AtermDecoderStats decoder;
  AtermGpuDesktop* gpu_desktop;
  BOOL gpu_command, gfx_paint;
  pcRdpgfxUpdateSurfaces gfx_update_surfaces;
  pcRdpgfxUpdateSurfaceArea gfx_update_area;
  pcRdpgfxResetGraphics gfx_reset;
  pcRdpgfxDeleteSurface gfx_delete_surface;
  pcRdpgfxMapSurfaceToOutput gfx_map;
  pcRdpgfxMapSurfaceToScaledOutput gfx_scaled_map;
#endif
  CliprdrClientContext* clip;
  CRITICAL_SECTION lock;
  BYTE* local_clipboard;
  UINT32 local_clipboard_len;
  BYTE* remote_clipboard;
  UINT32 remote_clipboard_len;
  BYTE* local_files;  // CLIPRDR_FILELIST we offer (cItems + descriptors)
  UINT32 local_files_len;
  BYTE* remote_files;  // CLIPRDR_FILELIST the server offers
  UINT32 remote_files_len;
  UINT32 pending_format, queued_text_format, queued_files_format;
  BOOL pending_format_stale;
  AtermEvent *events_head, *events_tail;
  UINT32 event_bytes, event_count;
  INT32 dirty_x0, dirty_y0, dirty_x1, dirty_y1;
  UINT32 scale;
  BYTE* cursor_pixels;
  UINT32 cursor_revision, cursor_kind, cursor_width, cursor_height;
  UINT32 cursor_hot_x, cursor_hot_y, pointer_revision, pointer_x, pointer_y;
  UINT32 server_os;  // see aterm_rdp_server_os
#if defined(ATERMIUS_RDP_DEVICES)
  RdpdrClientContext* rdpdr;  // drives added while connected
#endif
#if defined(ATERMIUS_RDP_USB)
  URBDRC_PLUGIN* urbdrc;  // while its channel can take devices
#endif
} AtermContext;

// FreeRDP owns the pointer cache. Keep its decoded shape separate from the
// framebuffer: the client renders it at the latest local mouse position.
typedef struct { rdpPointer pointer; BYTE* pixels; } AtermPointer;
static BOOL pointer_new(rdpContext* context, rdpPointer* pointer) {
  AtermPointer* p = (AtermPointer*)pointer;
  if (!pointer->width || !pointer->height || pointer->width > 512 ||
      pointer->height > 512 || pointer->xPos >= pointer->width ||
      pointer->yPos >= pointer->height) return FALSE;
  p->pixels = calloc((size_t)pointer->width * pointer->height, 4);
  if (!p->pixels) return FALSE;
  if (!freerdp_image_copy_from_pointer_data(p->pixels, PIXEL_FORMAT_BGRA32, 0, 0, 0,
      pointer->width, pointer->height, pointer->xorMaskData, pointer->lengthXorMask,
      pointer->andMaskData, pointer->lengthAndMask, pointer->xorBpp,
      context->gdi ? &context->gdi->palette : NULL)) {
    free(p->pixels); p->pixels = NULL; return FALSE;
  }
  return TRUE;
}
static void pointer_free(rdpContext* context, rdpPointer* pointer) {
  (void)context;
  free(((AtermPointer*)pointer)->pixels);
  ((AtermPointer*)pointer)->pixels = NULL;
}
static BOOL pointer_set(rdpContext* context, rdpPointer* pointer) {
  AtermContext* c = (AtermContext*)context;
  AtermPointer* p = (AtermPointer*)pointer;
  if (!p->pixels) return FALSE;
  size_t length = (size_t)pointer->width * pointer->height * 4;
  BYTE* copy = malloc(length);
  if (!copy) return FALSE;
  memcpy(copy, p->pixels, length);
  EnterCriticalSection(&c->lock);
  free(c->cursor_pixels); c->cursor_pixels = copy;
  c->cursor_width = pointer->width; c->cursor_height = pointer->height;
  c->cursor_hot_x = pointer->xPos; c->cursor_hot_y = pointer->yPos;
  c->cursor_kind = 2; c->cursor_revision++;
  LeaveCriticalSection(&c->lock);
  return TRUE;
}
static BOOL pointer_system(rdpContext* context, UINT32 kind) {
  AtermContext* c = (AtermContext*)context;
  EnterCriticalSection(&c->lock);
  free(c->cursor_pixels); c->cursor_pixels = NULL;
  c->cursor_kind = kind; c->cursor_revision++;
  LeaveCriticalSection(&c->lock);
  return TRUE;
}
static BOOL pointer_null(rdpContext* c) { return pointer_system(c, 1); }
static BOOL pointer_default(rdpContext* c) { return pointer_system(c, 0); }
static BOOL pointer_position(rdpContext* context, UINT32 x, UINT32 y) {
  AtermContext* c = (AtermContext*)context;
  EnterCriticalSection(&c->lock);
  c->pointer_x = x; c->pointer_y = y; c->pointer_revision++;
  LeaveCriticalSection(&c->lock);
  return TRUE;
}
static void register_pointer(rdpContext* c) {
  rdpPointer pointer = { 0 };
  pointer.size = sizeof(AtermPointer);
  pointer.New = pointer_new; pointer.Free = pointer_free;
  pointer.Set = pointer_set; pointer.SetNull = pointer_null;
  pointer.SetDefault = pointer_default; pointer.SetPosition = pointer_position;
  graphics_register_pointer(c->graphics, &pointer);
}

static void mark_dirty(AtermContext* c, INT32 x, INT32 y, INT32 w, INT32 h) {
  if (w <= 0 || h <= 0) return;
  if (c->dirty_x1 <= c->dirty_x0 || c->dirty_y1 <= c->dirty_y0) {
    c->dirty_x0 = x; c->dirty_y0 = y; c->dirty_x1 = x + w; c->dirty_y1 = y + h;
    return;
  }
  if (x < c->dirty_x0) c->dirty_x0 = x;
  if (y < c->dirty_y0) c->dirty_y0 = y;
  if (x + w > c->dirty_x1) c->dirty_x1 = x + w;
  if (y + h > c->dirty_y1) c->dirty_y1 = y + h;
}

static BOOL begin_paint(rdpContext* c) {
  c->gdi->primary->hdc->hwnd->invalid->null = TRUE;
  return TRUE;
}
static BOOL end_paint(rdpContext* c) {
  HGDI_RGN invalid = c->gdi->primary->hdc->hwnd->invalid;
  if (!invalid->null) {
    AtermContext* a = (AtermContext*)c;
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
    if (!a->gfx_paint) aterm_gpu_desktop_invalidate(a->gpu_desktop);
#endif
    a->revision++;
    mark_dirty(a, invalid->x, invalid->y, invalid->w, invalid->h);
  }
  return TRUE;
}
// ---- sound ----------------------------------------------------------------
// Called by FreeRDP's rdpsnd channel (freerdp_audio.cmake), from its playing
// thread. The mute and volume of this device, 0..1000:
UINT32 atermius_audio_gain(void* context);
UINT32 atermius_audio_devices(void* context);
void atermius_audio_event(void* context, UINT32 event);
UINT32 atermius_audio_gain(void* context) {
  return (UINT32)InterlockedCompareExchange(&((AtermContext*)context)->audio_gain, 0, 0);
}
// 0 while a Windows client has no output device; a change reopens the output.
UINT32 atermius_audio_devices(void* context) {
  return (UINT32)InterlockedCompareExchange(&((AtermContext*)context)->audio_devices, 0, 0);
}
// 1 the server negotiated sound, 2 the output opened, 3 it did not.
void atermius_audio_event(void* context, UINT32 event) {
  AtermContext* c = (AtermContext*)context;
  InterlockedExchange(&c->audio_negotiated, 1);
  if (event != 1) InterlockedExchange(&c->audio_failed, event == 3);
#if defined(ATERMIUS_IOS_AUDIO)
  if (event == 2 && InterlockedExchange(&c->audio_session, 1) == 0) aterm_ios_audio_begin();
#endif
}
static void refresh_audio_devices(AtermContext* c) {
  LONG devices = 1;
#if defined(_WIN32) && defined(ATERMIUS_RDP_AUDIO)
  devices = waveOutGetNumDevs() > 0;
#endif
  InterlockedExchange(&c->audio_devices, devices);
}
// Thread safe and valid at any time, also before the server opens the channel.
// Silence is written like sound, so the channel keeps running; the server's own
// volume is multiplied by this one.
API int aterm_rdp_set_audio_gain(void* handle, UINT32 gain) {
  if (!handle) return 0;
  InterlockedExchange(&((AtermContext*)handle)->audio_gain, (LONG)(gain > 1000 ? 1000 : gain));
  return 1;
}
// 0 nothing known (not asked for, or the server has not negotiated sound),
// 1 sound plays here, 2 this device has no output. For the worker's tick.
API int aterm_rdp_audio_state(void* handle) {
  AtermContext* c = (AtermContext*)handle;
  if (!c || !c->audio_local) return 0;
  const UINT64 now = GetTickCount64();
  if (now - c->audio_checked >= 1000) {
    c->audio_checked = now;
    refresh_audio_devices(c);
  }
  if (!atermius_audio_devices(c)) return 2;
  if (InterlockedCompareExchange(&c->audio_failed, 0, 0)) return 2;
  return InterlockedCompareExchange(&c->audio_negotiated, 0, 0) ? 1 : 0;
}

static BOOL desktop_size_valid(UINT32 w, UINT32 h) {
  return w && h && w <= MAX_DESKTOP_SIDE && h <= MAX_DESKTOP_SIDE &&
         (UINT64)w * h <= MAX_DESKTOP_PIXELS;
}
static BOOL resize_desktop(rdpContext* c) {
  UINT32 w = freerdp_settings_get_uint32(c->settings, FreeRDP_DesktopWidth);
  UINT32 h = freerdp_settings_get_uint32(c->settings, FreeRDP_DesktopHeight);
  if (!desktop_size_valid(w, h)) return FALSE;
  AtermContext* a = (AtermContext*)c;
  a->revision++;
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
  aterm_gpu_desktop_invalidate(a->gpu_desktop);
#endif
  if (!gdi_resize(c->gdi, w, h)) return FALSE;
  a->dirty_x0 = 0; a->dirty_y0 = 0; a->dirty_x1 = (INT32)w; a->dirty_y1 = (INT32)h;
  return TRUE;
}
// Only the TCP dial goes to loopback. TLS verification and CredSSP keep the
// desktop's actual hostname and port, even when it only resolves on the bastion.
static int connect_ssh_tunnel(rdpContext* context, rdpSettings* settings,
                              const char* hostname, int port, DWORD timeout) {
  AtermContext* c = (AtermContext*)context;
  (void)hostname; (void)port;
  return c->tcp_connect(context, settings, "127.0.0.1", (int)c->ssh_tunnel_port, timeout);
}
static int verify_certificate(freerdp* instance, const BYTE* pem, size_t length,
                              const char* host, UINT16 port, DWORD flags) {
  AtermContext* c = (AtermContext*)instance->context;
  // Never approve here. Return the rejected leaf fingerprint to Flutter so the
  // user can explicitly approve and save it, then retry with that exact pin.
  // Redirect/gateway identities must not be saved as the original Host's pin.
  if (!host || port != freerdp_settings_get_uint32(c->context.settings, FreeRDP_ServerPort) ||
      strcmp(host, freerdp_settings_get_string(c->context.settings, FreeRDP_ServerHostname)) != 0 ||
      (flags & (VERIFY_CERT_FLAG_GATEWAY | VERIFY_CERT_FLAG_REDIRECT)) || length > INT_MAX) return 0;
  BIO* bio = BIO_new_mem_buf(pem, (int)length);
  if (!bio) return 0;
  X509* certificate = PEM_read_bio_X509(bio, NULL, NULL, NULL);
  BIO_free(bio);
  if (!certificate) return 0;
  BYTE digest[EVP_MAX_MD_SIZE]; unsigned int count = 0;
  int parsed = X509_digest(certificate, EVP_sha256(), digest, &count) && count == 32;
  int valid = parsed && c->pin_set && CRYPTO_memcmp(digest, c->pin, 32) == 0;
  if (parsed && !valid) {
    memcpy(c->rejected_certificate, digest, 32);
    c->certificate_rejected = TRUE;
  }
  X509_free(certificate);
  return valid ? 2 : 0;
}
static BOOL authenticate(freerdp* instance, char** user, char** password,
                         char** domain, rdp_auth_reason reason) {
  (void)instance; (void)user; (void)password; (void)domain; (void)reason;
  return FALSE; // never read stdin or display a blocking native password dialog
}
static UINT disp_caps(DispClientContext* disp, UINT32 count, UINT32 a, UINT32 b) {
  (void)count; (void)a; (void)b;
  ((AtermContext*)disp->custom)->disp_ready = TRUE;
  return CHANNEL_RC_OK;
}

// ---- events -------------------------------------------------------------
// Caller holds c->lock. Over-budget data is replaced by a failure marker so the
// Dart side fails the transfer instead of waiting forever.
static void push_event(AtermContext* c, UINT32 type, UINT32 stream, UINT32 a, UINT32 b,
                       UINT32 cval, const BYTE* data, UINT32 length) {
  if (c->event_count >= 4096) return;
  if (c->event_bytes + length > MAX_EVENT_BYTES) { data = NULL; length = 0; a = 0; }
  AtermEvent* e = (AtermEvent*)calloc(1, sizeof(AtermEvent) + length);
  if (!e) return;
  e->type = type; e->stream = stream; e->a = a; e->b = b; e->c = cval; e->length = length;
  if (length) memcpy(e->data, data, length);
  if (c->events_tail) c->events_tail->next = e; else c->events_head = e;
  c->events_tail = e;
  c->event_bytes += length; c->event_count++;
}
static void free_events(AtermContext* c) {
  AtermEvent* e = c->events_head;
  while (e) {
    AtermEvent* next = e->next;
    SecureZeroMemory(e->data, e->length);
    free(e);
    e = next;
  }
  c->events_head = c->events_tail = NULL;
  c->event_bytes = c->event_count = 0;
}

// ---- clipboard (MS-RDPECLIP) --------------------------------------------
// Data responses carry no request ID. Finish any outstanding request before
// asking for the newest clipboard's formats, even when the format ID repeats.
static void replace_remote_formats(AtermContext* c) {
  c->pending_format_stale = c->pending_format != 0;
  c->queued_text_format = c->queued_files_format = 0;
}

static UINT send_local_format_list(AtermContext* c) {
  CLIPRDR_FORMAT formats[1] = {0};
  CLIPRDR_FORMAT_LIST list = {0};
  if (c->local_files) {
    formats[0].formatId = LOCAL_FILES_FORMAT_ID;
    formats[0].formatName = FILE_GROUP_DESCRIPTOR_W;
    list.numFormats = 1;
  } else if (c->local_clipboard) {
    formats[0].formatId = CF_UNICODETEXT;
    list.numFormats = 1;
  }
  list.formats = formats;
  UINT rc = c->clip->ClientFormatList(c->clip, &list);
  if (rc == CHANNEL_RC_OK && list.numFormats) replace_remote_formats(c);
  return rc;
}
static UINT clip_ready(CliprdrClientContext* clip, const CLIPRDR_MONITOR_READY* ready) {
  (void)ready;
  AtermContext* c = (AtermContext*)clip->custom;
  CLIPRDR_GENERAL_CAPABILITY_SET general = {0};
  general.capabilitySetType = CB_CAPSTYPE_GENERAL;
  general.capabilitySetLength = 12;
  general.version = CB_CAPS_VERSION_2;
  general.generalFlags = CB_USE_LONG_FORMAT_NAMES;
  // No clip-data locking: transfers address the current list only.
  if (c->files_enabled)
    general.generalFlags |= CB_STREAM_FILECLIP_ENABLED | CB_FILECLIP_NO_FILE_PATHS |
                            CB_HUGE_FILE_SUPPORT_ENABLED;
  CLIPRDR_CAPABILITIES caps = {0};
  caps.cCapabilitiesSets = 1;
  caps.capabilitySets = (CLIPRDR_CAPABILITY_SET*)&general;
  UINT rc = clip->ClientCapabilities(clip, &caps);
  if (rc != CHANNEL_RC_OK) return rc;
  EnterCriticalSection(&c->lock);
  c->clipboard_ready = TRUE;
  rc = send_local_format_list(c);
  LeaveCriticalSection(&c->lock);
  return rc;
}
static UINT clip_server_caps(CliprdrClientContext* clip, const CLIPRDR_CAPABILITIES* caps) {
  AtermContext* c = (AtermContext*)clip->custom;
  BOOL files = FALSE;
  for (UINT32 i = 0; caps && i < caps->cCapabilitiesSets; i++) {
    const CLIPRDR_CAPABILITY_SET* set = &caps->capabilitySets[i];
    if (set->capabilitySetType == CB_CAPSTYPE_GENERAL) {
      const CLIPRDR_GENERAL_CAPABILITY_SET* g = (const CLIPRDR_GENERAL_CAPABILITY_SET*)set;
      files = (g->generalFlags & CB_STREAM_FILECLIP_ENABLED) != 0;
    }
  }
  EnterCriticalSection(&c->lock);
  c->server_files = files;
  LeaveCriticalSection(&c->lock);
  return CHANNEL_RC_OK;
}
static UINT request_next_format(AtermContext* c) {
  if (c->pending_format) return CHANNEL_RC_OK;
  UINT32* next = c->queued_text_format ? &c->queued_text_format : &c->queued_files_format;
  if (!*next) return CHANNEL_RC_OK;
  CLIPRDR_FORMAT_DATA_REQUEST request = {0};
  request.requestedFormatId = c->pending_format = *next;
  *next = 0;
  UINT rc = c->clip->ClientFormatDataRequest(c->clip, &request);
  if (rc != CHANNEL_RC_OK) c->pending_format = 0;
  return rc;
}
static UINT clip_formats(CliprdrClientContext* clip, const CLIPRDR_FORMAT_LIST* list) {
  AtermContext* c = (AtermContext*)clip->custom;
  CLIPRDR_FORMAT_LIST_RESPONSE response = {0}; response.common.msgFlags = CB_RESPONSE_OK;
  EnterCriticalSection(&c->lock);
  UINT rc = clip->ClientFormatListResponse(clip, &response);
  if (rc != CHANNEL_RC_OK) {
    LeaveCriticalSection(&c->lock);
    return rc;
  }
  replace_remote_formats(c);
  for (UINT32 i = 0; i < list->numFormats; i++) {
    const CLIPRDR_FORMAT* f = &list->formats[i];
    if (f->formatId == CF_UNICODETEXT) c->queued_text_format = CF_UNICODETEXT;
    else if (c->files_enabled && f->formatName &&
             strcmp(f->formatName, FILE_GROUP_DESCRIPTOR_W) == 0)
      c->queued_files_format = f->formatId;
  }
  // A new remote list replaces the previous remote files immediately.
  if (c->remote_files) { free(c->remote_files); c->remote_files = NULL; }
  c->remote_files_len = 0;
  c->files_revision++;
  rc = request_next_format(c);
  LeaveCriticalSection(&c->lock);
  return rc;
}
static UINT clip_data(CliprdrClientContext* clip, const CLIPRDR_FORMAT_DATA_RESPONSE* data) {
  AtermContext* c = (AtermContext*)clip->custom;
  EnterCriticalSection(&c->lock);
  const UINT32 format = c->pending_format_stale ? 0 : c->pending_format;
  c->pending_format = 0;
  c->pending_format_stale = FALSE;
  const BOOL ok = (data->common.msgFlags & CB_RESPONSE_OK) &&
                  (!data->common.dataLen || data->requestedFormatData);
  if (ok && format == CF_UNICODETEXT && data->common.dataLen <= 131074 &&
      !(data->common.dataLen & 1)) {
    free(c->remote_clipboard); c->remote_clipboard = NULL; c->remote_clipboard_len = 0;
    if (data->common.dataLen) {
      c->remote_clipboard = (BYTE*)malloc(data->common.dataLen);
      if (c->remote_clipboard) {
        memcpy(c->remote_clipboard, data->requestedFormatData, data->common.dataLen);
        c->remote_clipboard_len = data->common.dataLen;
      }
    }
    c->clipboard_revision++;
  } else if (ok && format && format != CF_UNICODETEXT && data->common.dataLen >= 4) {
    UINT32 items = 0;
    memcpy(&items, data->requestedFormatData, 4);  // little-endian on all targets
    if (items <= MAX_FILELIST_ITEMS &&
        data->common.dataLen == 4 + items * FILE_DESCRIPTOR_SIZE) {
      free(c->remote_files);
      c->remote_files = (BYTE*)malloc(data->common.dataLen);
      if (c->remote_files) {
        memcpy(c->remote_files, data->requestedFormatData, data->common.dataLen);
        c->remote_files_len = data->common.dataLen;
      }
      c->files_revision++;
    }
  }
  UINT rc = request_next_format(c);
  LeaveCriticalSection(&c->lock);
  return rc;
}
static UINT clip_request(CliprdrClientContext* clip, const CLIPRDR_FORMAT_DATA_REQUEST* request) {
  AtermContext* c = (AtermContext*)clip->custom;
  CLIPRDR_FORMAT_DATA_RESPONSE response = {0};
  EnterCriticalSection(&c->lock);
  response.common.msgFlags = CB_RESPONSE_FAIL;
  if (request->requestedFormatId == CF_UNICODETEXT && c->local_clipboard) {
    response.common.msgFlags = CB_RESPONSE_OK;
    response.common.dataLen = c->local_clipboard_len;
    response.requestedFormatData = c->local_clipboard;
  } else if (request->requestedFormatId == LOCAL_FILES_FORMAT_ID && c->local_files) {
    response.common.msgFlags = CB_RESPONSE_OK;
    response.common.dataLen = c->local_files_len;
    response.requestedFormatData = c->local_files;
  }
  UINT rc = clip->ClientFormatDataResponse(clip, &response);
  LeaveCriticalSection(&c->lock);
  return rc;
}
static UINT clip_file_request(CliprdrClientContext* clip,
                              const CLIPRDR_FILE_CONTENTS_REQUEST* request) {
  AtermContext* c = (AtermContext*)clip->custom;
  EnterCriticalSection(&c->lock);
  UINT32 items = 0;
  if (c->local_files) memcpy(&items, c->local_files, 4);
  const BOOL valid = c->local_files && request->listIndex < items &&
                     (request->dwFlags == FILECONTENTS_SIZE ||
                      request->dwFlags == FILECONTENTS_RANGE);
  if (valid) {
    // Dart reads the file and answers through aterm_rdp_file_response.
    BYTE position[8];
    memcpy(position, &request->nPositionLow, 4);
    memcpy(position + 4, &request->nPositionHigh, 4);
    push_event(c, EVENT_FILE_REQUEST, request->streamId, request->listIndex, request->dwFlags,
               request->cbRequested, position, 8);
  }
  LeaveCriticalSection(&c->lock);
  if (valid) return CHANNEL_RC_OK;
  CLIPRDR_FILE_CONTENTS_RESPONSE response = {0};
  response.common.msgFlags = CB_RESPONSE_FAIL;
  response.streamId = request->streamId;
  return clip->ClientFileContentsResponse(clip, &response);
}
static UINT clip_file_response(CliprdrClientContext* clip,
                               const CLIPRDR_FILE_CONTENTS_RESPONSE* response) {
  AtermContext* c = (AtermContext*)clip->custom;
  EnterCriticalSection(&c->lock);
  const BOOL ok = (response->common.msgFlags & CB_RESPONSE_OK) &&
                  response->cbRequested <= MAX_FILE_CHUNK &&
                  (!response->cbRequested || response->requestedData);
  push_event(c, EVENT_FILE_DATA, response->streamId, ok ? 1 : 0, 0, 0,
             ok ? response->requestedData : NULL, ok ? response->cbRequested : 0);
  LeaveCriticalSection(&c->lock);
  return CHANNEL_RC_OK;
}
#if defined(ATERMIUS_RDP_NATIVE_TOUCH)
static UINT touch_ready(RdpeiClientContext* context) {
  AtermContext* c = context->custom;
  EnterCriticalSection(&c->lock);
  if (c->touch == context) c->touch_ready = TRUE;
  LeaveCriticalSection(&c->lock);
  return CHANNEL_RC_OK;
}
static UINT touch_suspended(RdpeiClientContext* context) {
  AtermContext* c = context->custom;
  EnterCriticalSection(&c->lock);
  c->touch_ready = FALSE;
  memset(c->contacts, 0, sizeof(c->contacts));
  LeaveCriticalSection(&c->lock);
  return CHANNEL_RC_OK;
}
#endif
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
static AtermContext* gfx_session(RdpgfxClientContext* gfx) {
  return (AtermContext*)((rdpGdi*)gfx->custom)->context;
}

static UINT gfx_reject_open(RdpgfxClientContext* gfx, BOOL* advertise, BOOL* send_acks) {
  (void)gfx;
  *advertise = FALSE;
  *send_acks = FALSE;
  return ERROR_INTERNAL_ERROR;
}

static UINT gfx_caps_confirm(RdpgfxClientContext* gfx, const RDPGFX_CAPS_CONFIRM_PDU* pdu) {
  AtermContext* c = gfx_session(gfx);
  c->gfx_caps = pdu->capsSet->version;
  c->gfx_flags = pdu->capsSet->flags;
  WLog_INFO("atermius.rdp.graphics", "RDPGFX confirmed version 0x%08x flags 0x%08x",
            (unsigned)c->gfx_caps, (unsigned)c->gfx_flags);
  return CHANNEL_RC_OK;
}

static UINT gfx_create_surface(RdpgfxClientContext* gfx, const RDPGFX_CREATE_SURFACE_PDU* pdu) {
  // FreeRDP pads both axes to 16 before allocating the surface.
  if (!desktop_size_valid((pdu->width + 15u) & ~15u, (pdu->height + 15u) & ~15u))
    return ERROR_INVALID_DATA;
  AtermContext* c = gfx_session(gfx);
  aterm_gpu_desktop_invalidate(c->gpu_desktop);
  return c->gfx_create_surface(gfx, pdu);
}

static UINT gfx_delete_surface(RdpgfxClientContext* gfx, const RDPGFX_DELETE_SURFACE_PDU* pdu) {
  AtermContext* c = gfx_session(gfx);
  aterm_gpu_desktop_invalidate(c->gpu_desktop);
  return c->gfx_delete_surface(gfx, pdu);
}

static UINT gfx_reset(RdpgfxClientContext* gfx, const RDPGFX_RESET_GRAPHICS_PDU* pdu) {
  AtermContext* c = gfx_session(gfx);
  aterm_gpu_desktop_invalidate(c->gpu_desktop);
  return c->gfx_reset(gfx, pdu);
}

static UINT gfx_map(RdpgfxClientContext* gfx, const RDPGFX_MAP_SURFACE_TO_OUTPUT_PDU* pdu) {
  AtermContext* c = gfx_session(gfx);
  aterm_gpu_desktop_invalidate(c->gpu_desktop);
  return c->gfx_map(gfx, pdu);
}

static UINT gfx_scaled_map(RdpgfxClientContext* gfx, const RDPGFX_MAP_SURFACE_TO_SCALED_OUTPUT_PDU* pdu) {
  AtermContext* c = gfx_session(gfx);
  aterm_gpu_desktop_invalidate(c->gpu_desktop);
  return c->gfx_scaled_map(gfx, pdu);
}

static UINT gfx_update_area(RdpgfxClientContext* gfx, UINT16 surface, UINT32 count,
                            const RECTANGLE_16* rects) {
  AtermContext* c = gfx_session(gfx);
  if (!c->gpu_command) aterm_gpu_desktop_invalidate(c->gpu_desktop);
  return c->gfx_update_area ? c->gfx_update_area(gfx, surface, count, rects) : CHANNEL_RC_OK;
}

static UINT gfx_update_surfaces(RdpgfxClientContext* gfx) {
  AtermContext* c = gfx_session(gfx);
  c->gfx_paint = TRUE;
  const UINT status = c->gfx_update_surfaces(gfx);
  c->gfx_paint = FALSE;
  if (status != CHANNEL_RC_OK) aterm_gpu_desktop_invalidate(c->gpu_desktop);
  return status;
}

static BOOL gfx_texture_eligible(AtermContext* c, const RDPGFX_SURFACE_COMMAND* cmd) {
  // AVC444 carries packed chroma. Only AVC420 samples can go straight
  // through the NV12 video processor. Other updates invalidate this canvas.
  if (!c->gpu_desktop || cmd->codecId != RDPGFX_CODECID_AVC420 || !cmd->extra ||
      cmd->surfaceId > UINT16_MAX) return FALSE;
  RdpgfxClientContext* gfx = c->gfx;
  UINT16 *ids = NULL, count = 0;
  const UINT result = gfx->GetSurfaceIds(gfx, &ids, &count);
  free(ids);
  if (result != CHANNEL_RC_OK || count != 1) return FALSE;
  const gdiGfxSurface* surface = gfx->GetSurfaceData(gfx, (UINT16)cmd->surfaceId);
  const rdpGdi* gdi = c->context.gdi;
  return surface && surface->outputMapped && !surface->windowMapped &&
      !surface->outputOriginX && !surface->outputOriginY &&
      surface->mappedWidth == (UINT32)gdi->width && surface->mappedHeight == (UINT32)gdi->height &&
      surface->outputTargetWidth == surface->mappedWidth &&
      surface->outputTargetHeight == surface->mappedHeight;
}

// FreeRDP converts only the region rectangles of each bitstream, so the
// decoder reads back only that part of a decoded picture.
static void gfx_region_scope(const RDPGFX_SURFACE_COMMAND* cmd) {
  if (!cmd->extra) return;
  if (cmd->codecId == RDPGFX_CODECID_AVC420) {
    const RDPGFX_AVC420_BITMAP_STREAM* stream = cmd->extra;
    aterm_mf_region_scope(FALSE, stream->meta.regionRects, stream->meta.numRegionRects, NULL, 0);
  } else {
    // Luma and chroma bitstreams are decoded in this order (avc444_decompress).
    const RDPGFX_AVC444_BITMAP_STREAM* stream = cmd->extra;
    aterm_mf_region_scope(TRUE, stream->bitstream[0].meta.regionRects,
                          stream->bitstream[0].meta.numRegionRects,
                          stream->bitstream[1].meta.regionRects,
                          stream->bitstream[1].meta.numRegionRects);
  }
}

static UINT gfx_surface_command(RdpgfxClientContext* gfx, const RDPGFX_SURFACE_COMMAND* cmd) {
  AtermContext* c = gfx_session(gfx);
  const BOOL avc = cmd->codecId == RDPGFX_CODECID_AVC420 ||
                   cmd->codecId == RDPGFX_CODECID_AVC444 ||
                   cmd->codecId == RDPGFX_CODECID_AVC444v2;
  const UINT32 previous_backend = c->decoder.backend;
  const UINT32 previous_codec = c->gfx_codec;
  c->gfx_codec = cmd->codecId;
  if (avc) {
    aterm_mf_decode_scope(c->graphics_active, &c->decoder);
    gfx_region_scope(cmd);
  }
  c->gpu_command = gfx_texture_eligible(c, cmd);
  if (c->gpu_command) {
    const RDPGFX_AVC420_BITMAP_STREAM* stream = cmd->extra;
    aterm_mf_texture_scope(c->gpu_desktop, (UINT32)c->context.gdi->width,
        (UINT32)c->context.gdi->height, stream->meta.regionRects, stream->meta.numRegionRects);
  } else {
    aterm_gpu_desktop_invalidate(c->gpu_desktop);
  }
  const UINT status = c->gfx_surface_command(gfx, cmd);
  if (c->gpu_command) {
    c->gpu_command = FALSE;
    aterm_mf_texture_scope(NULL, 0, 0, NULL, 0);
  }
  if (status != CHANNEL_RC_OK || c->decoder.error)
    aterm_gpu_desktop_invalidate(c->gpu_desktop);
  if (avc) {
    aterm_mf_region_scope_end();
    aterm_mf_decode_scope(ATERM_GRAPHICS_LEGACY, NULL);
    // FreeRDP ignores decoder errors so a bad update can be dropped. A failed
    // transform has lost its reference pictures. Request a fresh connection
    // using legacy graphics so the desktop can be repainted from scratch.
    if (c->decoder.error || status != CHANNEL_RC_OK) {
      c->gfx_failure = c->decoder.error ? c->decoder.error : HRESULT_FROM_WIN32(status);
      WLog_WARN("atermius.rdp.graphics", "AVC stream failed with 0x%08x",
                (unsigned)c->gfx_failure);
      return ERROR_INTERNAL_ERROR;
    }
    if (c->decoder.backend &&
        (previous_backend != c->decoder.backend || previous_codec != c->gfx_codec)) {
      WLog_INFO("atermius.rdp.graphics",
                "codec 0x%x decoder %u DXVA samples %u CPU samples %u other DXGI samples %u "
                "D3D setup 0x%08x output GDI/BGRA",
                (unsigned)c->gfx_codec, (unsigned)c->decoder.backend,
                (unsigned)c->decoder.hardware_frames, (unsigned)c->decoder.software_frames,
                (unsigned)c->decoder.other_gpu_frames, (unsigned)c->decoder.hardware_init_error);
    }
  }
  return status;
}
#endif

static void channel_connected(void* ctx, const ChannelConnectedEventArgs* event) {
  AtermContext* c = (AtermContext*)ctx;
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
  if (strcmp(event->name, RDPGFX_DVC_CHANNEL_NAME) == 0) {
    RdpgfxClientContext* gfx = (RdpgfxClientContext*)event->pInterface;
    if (!gdi_graphics_pipeline_init(c->context.gdi, gfx)) {
      if (gfx) {
        freerdp_client_codecs_free(gfx->codecs);
        gfx->codecs = NULL;
        gfx->OnOpen = gfx_reject_open;
      }
      if (c->context.gdi) c->context.gdi->gfx = NULL;
      c->gfx_failure = E_FAIL;
      setChannelError(&c->context, ERROR_INTERNAL_ERROR, "RDPGFX initialization failed");
      return;
    }
    c->gfx = gfx;
    c->gfx_create_surface = gfx->CreateSurface;
    c->gfx_surface_command = gfx->SurfaceCommand;
    gfx->CapsConfirm = gfx_caps_confirm;
    gfx->CreateSurface = gfx_create_surface;
    gfx->SurfaceCommand = gfx_surface_command;
    if (c->gpu_desktop) {
      c->gfx_reset = gfx->ResetGraphics;
      c->gfx_delete_surface = gfx->DeleteSurface;
      c->gfx_map = gfx->MapSurfaceToOutput;
      c->gfx_scaled_map = gfx->MapSurfaceToScaledOutput;
      c->gfx_update_area = gfx->UpdateSurfaceArea;
      c->gfx_update_surfaces = gfx->UpdateSurfaces;
      gfx->ResetGraphics = gfx_reset;
      gfx->DeleteSurface = gfx_delete_surface;
      gfx->MapSurfaceToOutput = gfx_map;
      gfx->MapSurfaceToScaledOutput = gfx_scaled_map;
      gfx->UpdateSurfaceArea = gfx_update_area;
      gfx->UpdateSurfaces = gfx_update_surfaces;
    }
    return;
  }
#endif
#if defined(ATERMIUS_RDP_NATIVE_TOUCH)
  if (strcmp(event->name, RDPEI_DVC_CHANNEL_NAME) == 0) {
    EnterCriticalSection(&c->lock);
    c->touch = (RdpeiClientContext*)event->pInterface;
    c->touch_ready = FALSE;
    memset(c->contacts, 0, sizeof(c->contacts));
    c->touch->custom = c;
    c->touch->Ready = touch_ready;
    c->touch->SuspendTouch = touch_suspended;
    c->touch->ResumeTouch = touch_ready;
    LeaveCriticalSection(&c->lock);
  }
#endif
#if defined(ATERMIUS_RDP_DEVICES)
  if (strcmp(event->name, RDPDR_SVC_CHANNEL_NAME) == 0) {
    EnterCriticalSection(&c->lock);
    c->rdpdr = (RdpdrClientContext*)event->pInterface;
    LeaveCriticalSection(&c->lock);
  }
#endif
  if (strcmp(event->name, DISP_DVC_CHANNEL_NAME) == 0) {
    c->disp = (DispClientContext*)event->pInterface;
    c->disp->custom = c; c->disp->DisplayControlCaps = disp_caps;
  } else if (strcmp(event->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) {
    c->clip = (CliprdrClientContext*)event->pInterface;
    c->clip->custom = c;
    c->clip->MonitorReady = clip_ready;
    c->clip->ServerCapabilities = clip_server_caps;
    c->clip->ServerFormatList = clip_formats;
    c->clip->ServerFormatDataResponse = clip_data;
    c->clip->ServerFormatDataRequest = clip_request;
    c->clip->ServerFileContentsRequest = clip_file_request;
    c->clip->ServerFileContentsResponse = clip_file_response;
  }
}
static void channel_disconnected(void* ctx, const ChannelDisconnectedEventArgs* event) {
  AtermContext* c = (AtermContext*)ctx;
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
  if (strcmp(event->name, RDPGFX_DVC_CHANNEL_NAME) == 0) {
    if (c->gfx) {
      gdi_graphics_pipeline_uninit(c->context.gdi, c->gfx);
      c->gfx = NULL;
      aterm_gpu_desktop_invalidate(c->gpu_desktop);
      if (c->connected && c->gfx_caps && !c->gfx_failure)
        c->gfx_failure = HRESULT_FROM_WIN32(ERROR_CONNECTION_ABORTED);
    }
    return;
  }
#endif
#if defined(ATERMIUS_RDP_NATIVE_TOUCH)
  if (strcmp(event->name, RDPEI_DVC_CHANNEL_NAME) == 0) {
    EnterCriticalSection(&c->lock);
    c->touch = NULL;
    c->touch_ready = FALSE;
    memset(c->contacts, 0, sizeof(c->contacts));
    LeaveCriticalSection(&c->lock);
  }
#endif
#if defined(ATERMIUS_RDP_DEVICES)
  if (strcmp(event->name, RDPDR_SVC_CHANNEL_NAME) == 0) {
    EnterCriticalSection(&c->lock);
    c->rdpdr = NULL;
    LeaveCriticalSection(&c->lock);
  }
#endif
  if (strcmp(event->name, DISP_DVC_CHANNEL_NAME) == 0) { c->disp = NULL; c->disp_ready = FALSE; }
  if (strcmp(event->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) {
    EnterCriticalSection(&c->lock);
    c->clip = NULL;
    c->clipboard_ready = FALSE;
    c->pending_format = 0;
    replace_remote_formats(c);
    LeaveCriticalSection(&c->lock);
  }
}
static BOOL pre_connect(freerdp* instance) {
  rdpContext* c = instance->context;
  PubSub_SubscribeChannelConnected(c->pubSub, channel_connected);
  PubSub_SubscribeChannelDisconnected(c->pubSub, channel_disconnected);
  return TRUE;
}
static BOOL load_channels(freerdp* instance) {
  rdpContext* c = instance->context;
  return freerdp_client_load_addins(c->channels, c->settings);
}
static BOOL post_connect(freerdp* instance) {
  rdpContext* c = instance->context;
  UINT32 width = freerdp_settings_get_uint32(c->settings, FreeRDP_DesktopWidth);
  UINT32 height = freerdp_settings_get_uint32(c->settings, FreeRDP_DesktopHeight);
  if (!desktop_size_valid(width, height)) return FALSE;
  if (!gdi_init(instance, PIXEL_FORMAT_BGRA32) || !resize_desktop(c)) return FALSE;
  register_pointer(c);
  c->update->BeginPaint = begin_paint;
  c->update->EndPaint = end_paint;
  c->update->DesktopResize = resize_desktop;
  ((AtermContext*)c)->connected = TRUE;
  return TRUE;
}
static void post_disconnect(freerdp* instance) {
  AtermContext* c = (AtermContext*)instance->context;
  c->connected = FALSE;
  PubSub_UnsubscribeChannelConnected(c->context.pubSub, channel_connected);
  PubSub_UnsubscribeChannelDisconnected(c->context.pubSub, channel_disconnected);
  gdi_free(instance);
}

// ---- configuration --------------------------------------------------------
static void config_free(AtermConfig* cfg) {
  for (UINT32 i = 0; i < cfg->drive_count; i++) free(cfg->drives[i].path);
  free(cfg->printer_name);
  memset(cfg, 0, sizeof(*cfg));
}
static BOOL parse_u32(const char* v, UINT32 min, UINT32 max, UINT32* out) {
  if (!*v) return FALSE;
  UINT64 n = 0;
  for (const char* p = v; *p; p++) {
    if (*p < '0' || *p > '9') return FALSE;
    n = n * 10 + (UINT64)(*p - '0');
    if (n > max) return FALSE;
  }
  if (n < min) return FALSE;
  *out = (UINT32)n;
  return TRUE;
}
static BOOL parse_i32(const char* v, INT32 min, INT32 max, INT32* out) {
  BOOL negative = *v == '-';
  UINT32 n = 0;
  if (!parse_u32(negative ? v + 1 : v, 0, 0x7fffffff, &n)) return FALSE;
  INT64 value = negative ? -(INT64)n : (INT64)n;
  if (value < min || value > max) return FALSE;
  *out = (INT32)value;
  return TRUE;
}
static BOOL parse_bool(const char* v, BOOL* out) {
  if (strcmp(v, "0") == 0) { *out = FALSE; return TRUE; }
  if (strcmp(v, "1") == 0) { *out = TRUE; return TRUE; }
  return FALSE;
}
static BOOL safe_text(const char* v, size_t max) {
  size_t n = strlen(v);
  if (!n || n > max) return FALSE;
  for (const unsigned char* p = (const unsigned char*)v; *p; p++)
    if (*p < 32 || *p == 127 || *p == '|') return FALSE;
  return TRUE;
}
// A folder mapping by name and path. A longer path would be silently truncated
// by FreeRDP's drive channel; "*" (every local drive, with hotplug) and "%"
// (home) are FreeRDP wildcards; only explicit folders are mapped.
static BOOL drive_text_valid(const char* name, const char* path) {
  if (!safe_text(name, 31) || !safe_text(path, MAX_DRIVE_PATH) || strcmp(path, "*") == 0 ||
      strcmp(path, "%") == 0)
    return FALSE;
  for (const char* q = name; *q; q++)
    if (!isalnum((unsigned char)*q) && *q != ' ' && *q != '_' && *q != '-') return FALSE;
  return TRUE;
}
// Strict line parser; unknown keys or malformed values reject the session so
// a UI/engine mismatch cannot silently drop a user's choice.
static BOOL parse_config(const char* text, AtermConfig* cfg) {
  memset(cfg, 0, sizeof(*cfg));
  cfg->width = 1280; cfg->height = 800; cfg->scale = 100;
  cfg->dynamic_resolution = TRUE; cfg->clipboard = TRUE;
  if (!text || strlen(text) > 65536) return FALSE;
  BOOL versioned = FALSE;
  const char* p = text;
  char line[2048];
  while (*p) {
    const char* end = strchr(p, '\n');
    size_t n = end ? (size_t)(end - p) : strlen(p);
    if (n >= sizeof(line)) return FALSE;
    memcpy(line, p, n); line[n] = '\0';
    p += n + (end ? 1 : 0);
    if (!n) continue;
    char* eq = strchr(line, '=');
    if (!eq) return FALSE;
    *eq = '\0';
    const char* k = line; const char* v = eq + 1;
    UINT32 u = 0;
    if (strcmp(k, "version") == 0) { if (strcmp(v, "1") != 0) return FALSE; versioned = TRUE; }
    else if (strcmp(k, "ssh_tunnel_port") == 0) {
      if (cfg->ssh_tunnel_port || !parse_u32(v, 1, 65535, &cfg->ssh_tunnel_port)) return FALSE;
    }
    else if (strcmp(k, "width") == 0) { if (!parse_u32(v, 200, MAX_DESKTOP_SIDE, &cfg->width)) return FALSE; }
    else if (strcmp(k, "height") == 0) { if (!parse_u32(v, 200, MAX_DESKTOP_SIDE, &cfg->height)) return FALSE; }
    else if (strcmp(k, "scale") == 0) { if (!parse_u32(v, 100, 500, &cfg->scale)) return FALSE; }
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
    else if (strcmp(k, "graphics") == 0) {
      if (strcmp(v, "legacy") == 0) cfg->graphics = ATERM_GRAPHICS_LEGACY;
      else if (strcmp(v, "auto") == 0) cfg->graphics = ATERM_GRAPHICS_AUTO;
      else if (strcmp(v, "avc420") == 0) cfg->graphics = ATERM_GRAPHICS_AVC420;
      else if (strcmp(v, "avc444") == 0) cfg->graphics = ATERM_GRAPHICS_AVC444;
      else if (strcmp(v, "software") == 0) cfg->graphics = ATERM_GRAPHICS_AVC444_SOFTWARE;
      else return FALSE;
    }
#endif
    else if (strcmp(k, "dynamic_resolution") == 0) { if (!parse_bool(v, &cfg->dynamic_resolution)) return FALSE; }
    else if (strcmp(k, "clipboard") == 0) { if (!parse_bool(v, &cfg->clipboard)) return FALSE; }
    else if (strcmp(k, "clipboard_files") == 0) { if (!parse_bool(v, &cfg->clipboard_files)) return FALSE; }
    else if (strcmp(k, "audio") == 0) { if (!parse_u32(v, 0, 2, &cfg->audio)) return FALSE; }
    else if (strcmp(k, "microphone") == 0) { if (!parse_bool(v, &cfg->microphone)) return FALSE; }
    else if (strcmp(k, "printers") == 0) { if (!parse_u32(v, 0, 2, &cfg->printers)) return FALSE; }
    else if (strcmp(k, "printer_name") == 0) {
      if (!safe_text(v, 256) || cfg->printer_name) return FALSE;
      cfg->printer_name = _strdup(v);
      if (!cfg->printer_name) return FALSE;
    }
    else if (strcmp(k, "smartcards") == 0) { if (!parse_bool(v, &cfg->smartcards)) return FALSE; }
    else if (strcmp(k, "cameras") == 0) { if (!parse_bool(v, &cfg->cameras)) return FALSE; }
    else if (strcmp(k, "drive") == 0) {
      char* bar = strchr((char*)v, '|');
      if (!bar || cfg->drive_count >= MAX_DRIVES) return FALSE;
      *bar = '\0';
      const char* name = v; const char* path = bar + 1;
      if (!drive_text_valid(name, path)) return FALSE;
      DriveConfig* d = &cfg->drives[cfg->drive_count];
      strcpy(d->name, name);
      d->path = _strdup(path);
      if (!d->path) return FALSE;
      cfg->drive_count++;
    }
    else if (strcmp(k, "monitor") == 0) {
      if (cfg->monitor_count >= MAX_MONITORS) return FALSE;
      MonitorConfig* m = &cfg->monitors[cfg->monitor_count];
      char* fields[5]; int count = 0; char* cursor = (char*)v;
      while (count < 5) {
        fields[count++] = cursor;
        char* bar = strchr(cursor, '|');
        if (!bar) break;
        *bar = '\0'; cursor = bar + 1;
      }
      UINT32 w = 0, h = 0, primary = 0;
      if (count != 5 || !parse_i32(fields[0], -32766, 32766, &m->x) ||
          !parse_i32(fields[1], -32766, 32766, &m->y) || !parse_u32(fields[2], 200, 8192, &w) ||
          !parse_u32(fields[3], 200, 8192, &h) || !parse_u32(fields[4], 0, 1, &primary))
        return FALSE;
      m->width = (INT32)w; m->height = (INT32)h; m->primary = primary == 1;
      cfg->monitor_count++;
    }
    else if (strcmp(k, "drive_hotplug") == 0) { if (!parse_bool(v, &cfg->drive_hotplug)) return FALSE; }
    else if (strcmp(k, "usb_hotplug") == 0) { if (!parse_bool(v, &cfg->usb_hotplug)) return FALSE; }
    else if (strcmp(k, "usb") == 0) {
      if (cfg->usb_count >= MAX_USB || strlen(v) != 9 || v[4] != ':') return FALSE;
      for (int i = 0; i < 9; i++)
        if (i != 4 && !isxdigit((unsigned char)v[i])) return FALSE;
      strcpy(cfg->usb[cfg->usb_count++], v);
    }
    else return FALSE;
    (void)u;
  }
  if (!versioned) return FALSE;
  if (cfg->monitor_count) {
    UINT32 primaries = 0;
    for (UINT32 i = 0; i < cfg->monitor_count; i++) primaries += cfg->monitors[i].primary ? 1 : 0;
    if (primaries != 1) return FALSE;
  }
  if (cfg->printers == 1 && !cfg->printer_name) return FALSE;
  return TRUE;
}

static BOOL add_redirection(rdpSettings* s, UINT32 type, size_t count, const char* const args[]) {
  RDPDR_DEVICE* device = freerdp_device_new(type, count, args);
  if (!device) return FALSE;
  if (!freerdp_device_collection_add(s, device)) { freerdp_device_free(device); return FALSE; }
  return TRUE;
}

static BOOL apply_monitors(rdpSettings* s, const AtermConfig* cfg) {
  INT32 left = 0, top = 0, right = 0, bottom = 0;
  if (!freerdp_settings_set_pointer_len(s, FreeRDP_MonitorDefArray, NULL, cfg->monitor_count))
    return FALSE;
  for (UINT32 i = 0; i < cfg->monitor_count; i++) {
    const MonitorConfig* m = &cfg->monitors[i];
    rdpMonitor* out =
        (rdpMonitor*)freerdp_settings_get_pointer_array_writable(s, FreeRDP_MonitorDefArray, i);
    if (!out) return FALSE;
    memset(out, 0, sizeof(*out));
    out->x = m->x; out->y = m->y; out->width = m->width; out->height = m->height;
    out->is_primary = m->primary ? 1 : 0;
    out->orig_screen = i;
    out->attributes.desktopScaleFactor = cfg->scale;
    out->attributes.deviceScaleFactor = cfg->scale >= 180 ? 180 : cfg->scale >= 140 ? 140 : 100;
    if (i == 0 || m->x < left) left = m->x;
    if (i == 0 || m->y < top) top = m->y;
    if (i == 0 || m->x + m->width > right) right = m->x + m->width;
    if (i == 0 || m->y + m->height > bottom) bottom = m->y + m->height;
  }
  const UINT32 w = (UINT32)(right - left), h = (UINT32)(bottom - top);
  if (!desktop_size_valid(w, h)) return FALSE;
  return freerdp_settings_set_uint32(s, FreeRDP_MonitorCount, cfg->monitor_count) &&
         freerdp_settings_set_bool(s, FreeRDP_UseMultimon, TRUE) &&
         freerdp_settings_set_bool(s, FreeRDP_ForceMultimon, TRUE) &&
         freerdp_settings_set_uint32(s, FreeRDP_DesktopWidth, w) &&
         freerdp_settings_set_uint32(s, FreeRDP_DesktopHeight, h);
}

API UINT32 aterm_rdp_features(void) {
  UINT32 bits = FEATURE_CONFIG_V1 | FEATURE_FILE_CLIPBOARD | FEATURE_SSH_TUNNEL;
#if defined(ATERMIUS_RDP_DEVICES)
  bits |= FEATURE_DRIVE | FEATURE_DRIVE_HOTPLUG;
#endif
#if defined(ATERMIUS_RDP_PRINTER)
  bits |= FEATURE_PRINTER;
#endif
#if defined(ATERMIUS_RDP_SMARTCARD)
  bits |= FEATURE_SMARTCARD;
#endif
#if defined(ATERMIUS_RDP_AUDIO)
  bits |= FEATURE_AUDIO_OUT;
#endif
#if defined(ATERMIUS_RDP_AUDIO_IN)
  bits |= FEATURE_AUDIO_IN;
#endif
  bits |= FEATURE_MULTIMON;
#if defined(ATERMIUS_RDP_CAMERA)
  // On Android every library of the camera path exists from API 24, the
  // engine's minimum, so the bit needs no device check. Frames reach the
  // server only through the device's MediaCodec H.264 encoder; without one
  // rdpecam drops them and the session is unaffected.
  bits |= FEATURE_CAMERA;
#endif
#if defined(ATERMIUS_RDP_USB)
  bits |= FEATURE_USB;
#endif
#if defined(ATERMIUS_RDP_NATIVE_TOUCH)
  bits |= FEATURE_NATIVE_TOUCH;
#endif
  return bits;
}

API void* aterm_rdp_create_ex(const char* host, int port, const char* user,
                              const char* password, const char* pin, const char* config) {
  if (!host || !*host || port < 1 || port > 65535 || !user || !password || !pin) return NULL;
#if defined(__ANDROID__)
  if (!jvm_ready()) return NULL;
#endif
  AtermConfig cfg;
  if (!parse_config(config, &cfg)) { config_free(&cfg); return NULL; }
  const UINT32 features = aterm_rdp_features();
  if ((cfg.drive_count && !(features & FEATURE_DRIVE)) ||
      (cfg.printers && !(features & FEATURE_PRINTER)) ||
      (cfg.smartcards && !(features & FEATURE_SMARTCARD)) ||
      (cfg.audio == 0 && !(features & FEATURE_AUDIO_OUT)) ||
      (cfg.microphone && !(features & FEATURE_AUDIO_IN)) ||
      (cfg.cameras && !(features & FEATURE_CAMERA)) ||
      ((cfg.usb_count || cfg.usb_hotplug) && !(features & FEATURE_USB)) ||
      (cfg.drive_hotplug && !(features & FEATURE_DRIVE))) {
    // Refuse instead of silently dropping a requested redirection.
    config_free(&cfg);
    return NULL;
  }
  if (!InitOnceExecuteOnce(&provider_once, initialize_provider, NULL, NULL)) { config_free(&cfg); return NULL; }
  freerdp* instance = freerdp_new();
  if (!instance) { config_free(&cfg); return NULL; }
  instance->ContextSize = sizeof(AtermContext);
  instance->LoadChannels = load_channels;
  instance->PreConnect = pre_connect; instance->PostConnect = post_connect;
  instance->PostDisconnect = post_disconnect;
  instance->VerifyX509Certificate = verify_certificate;
  instance->AuthenticateEx = authenticate;
  if (!freerdp_context_new(instance)) { freerdp_free(instance); config_free(&cfg); return NULL; }
  AtermContext* c = (AtermContext*)instance->context;
  InitializeCriticalSection(&c->lock);
  c->clipboard_enabled = cfg.clipboard;
  c->files_enabled = cfg.clipboard && cfg.clipboard_files;
  c->scale = cfg.scale;
  c->audio_gain = 1000;
  rdpSettings* s = c->context.settings;
  if (*pin) {
    if (strlen(pin) != 64) goto fail;
    for (int i = 0; i < 32; i++) {
      unsigned int value;
      if (!isxdigit((unsigned char)pin[i * 2]) || !isxdigit((unsigned char)pin[i * 2 + 1])) goto fail;
      if (sscanf(pin + i * 2, "%2x", &value) != 1) goto fail;
      c->pin[i] = (BYTE)value;
    }
    c->pin_set = TRUE;
  }
  #define STR(k,v) if (!freerdp_settings_set_string(s, FreeRDP_##k, v)) goto fail
  #define NUM(k,v) if (!freerdp_settings_set_uint32(s, FreeRDP_##k, v)) goto fail
  #define BOOLVAL(k,v) if (!freerdp_settings_set_bool(s, FreeRDP_##k, v)) goto fail
  STR(ServerHostname, host); NUM(ServerPort, (UINT32)port);
  if (cfg.ssh_tunnel_port) {
    const rdpTransportIo* defaults = freerdp_get_io_callbacks(&c->context);
    if (!defaults || !defaults->TCPConnect) goto fail;
    rdpTransportIo io = *defaults;
    c->ssh_tunnel_port = cfg.ssh_tunnel_port;
    c->tcp_connect = io.TCPConnect;
    io.TCPConnect = connect_ssh_tunnel;
    if (!freerdp_set_io_callbacks(&c->context, &io)) goto fail;
    NUM(ProxyType, PROXY_TYPE_IGNORE);
  }
#if defined(__ANDROID__) || defined(__APPLE__)
  // Connect straight to the Host through OS routing/VPN. FreeRDP would
  // otherwise adopt http(s)_proxy from the process environment.
  NUM(ProxyType, PROXY_TYPE_IGNORE);
#endif
  const char* separator = strchr(user, '\\');
  if (separator) {
    size_t domain_size = (size_t)(separator - user);
    char* domain = (char*)calloc(1, domain_size + 1);
    if (!domain) goto fail;
    memcpy(domain, user, domain_size);
    BOOL domain_ok = freerdp_settings_set_string(s, FreeRDP_Domain, domain);
    free(domain);
    if (!domain_ok) goto fail;
    STR(Username, separator + 1);
  } else { STR(Username, user); }
  STR(Password, password);
  NUM(DesktopWidth, cfg.width & ~1u); NUM(DesktopHeight, cfg.height);
  NUM(ColorDepth, 32); NUM(KeyboardLayout, 0x0409);
  NUM(DesktopScaleFactor, cfg.scale);
  NUM(DeviceScaleFactor, cfg.scale >= 180 ? 180 : cfg.scale >= 140 ? 140 : 100);
  NUM(TcpConnectTimeout, 10000); NUM(TcpAckTimeout, 10000);
  BOOLVAL(ExternalCertificateManagement, c->pin_set);
  BOOLVAL(CertificateCallbackPreferPEM, TRUE); BOOLVAL(IgnoreCertificate, FALSE);
  BOOLVAL(AutoAcceptCertificate, FALSE); BOOLVAL(AutoDenyCertificate, FALSE);
  BOOLVAL(RdpSecurity, FALSE); // TLS/NLA only; no unencrypted legacy RDP
  BOOLVAL(TlsSecurity, TRUE); BOOLVAL(NlaSecurity, TRUE);
  BOOLVAL(NSCodec, TRUE); BOOLVAL(SurfaceCommandsEnabled, TRUE);
  BOOLVAL(SupportGraphicsPipeline, FALSE); BOOLVAL(SoftwareGdi, TRUE);
  BOOLVAL(NetworkAutoDetect, FALSE);
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
  c->graphics_requested = cfg.graphics;
  if (cfg.graphics != ATERM_GRAPHICS_LEGACY) {
    c->decoder.error = aterm_mf_probe();
    if (c->decoder.error == 0) {
      c->graphics_active = cfg.graphics;
      // FreeRDP sends AVC420 at 8.1 and enables AVC in its supported 10.x
      // capsets when AVC444 is also enabled.
      const BOOL avc444 = cfg.graphics != ATERM_GRAPHICS_AVC420;
      BOOLVAL(SupportGraphicsPipeline, TRUE);
      // MS-RDPBCGR 2.2.1.3.2 requires network characteristics detection
      // when advertising RDPGFX. Its message channel runs on the main TCP connection.
      BOOLVAL(NetworkAutoDetect, TRUE);
      BOOLVAL(GfxH264, TRUE);
      BOOLVAL(GfxAVC444, avc444);
      BOOLVAL(GfxAVC444v2, avc444);
      BOOLVAL(FastPathOutput, TRUE);
      BOOLVAL(FrameMarkerCommandEnabled, TRUE);
      // RDPGFX can resize and repaint the primary buffer. Keep those
      // callbacks in the worker that owns the buffer and exposes it to Dart.
      BOOLVAL(SynchronousDynamicChannels, TRUE);
    }
  }
#endif
  // Enables server Position Updates in FreeRDP's pointer cache. No OS grab:
  // our SetPosition callback only updates this session's client-side cursor.
  BOOLVAL(GrabMouse, TRUE);
  // Display control stays negotiated for single-monitor sessions even with a
  // fixed size, so an explicit in-session resolution change can be applied
  // live. Automatic window-following resizes are a Dart-side policy
  // (dynamic_resolution=1). Multi-monitor geometry is fixed at connect time.
  BOOLVAL(SupportDisplayControl, cfg.monitor_count == 0);
  BOOLVAL(DynamicResolutionUpdate, cfg.monitor_count == 0);
  BOOLVAL(SupportHeartbeatPdu, FALSE); BOOLVAL(SupportMultitransport, FALSE);
  // Keep graphics and input on the main TCP connection.
  NUM(MultitransportFlags, 0);
  BOOLVAL(RedirectClipboard, cfg.clipboard);
  BOOLVAL(AutoReconnectionEnabled, FALSE);
  // Redirection: each resource is explicit. No "all drives" and no hotplug of
  // arbitrary drives; only the drive= lines Dart sent (the local volumes it
  // found at connect time and folders listed for this Host).
  BOOLVAL(RedirectDrives, FALSE); BOOLVAL(RedirectHomeDrive, FALSE);
  BOOLVAL(RedirectPrinters, FALSE); BOOLVAL(RedirectSmartCards, FALSE);
  BOOLVAL(RedirectSerialPorts, FALSE); BOOLVAL(RedirectParallelPorts, FALSE);
  BOOL devices = FALSE;
  for (UINT32 i = 0; i < cfg.drive_count; i++) {
    const char* args[] = { cfg.drives[i].name, cfg.drives[i].path };
    if (!add_redirection(s, RDPDR_DTYP_FILESYSTEM, 2, args)) goto fail;
    devices = TRUE;
  }
  if (cfg.printers == 1) {
    const char* args[] = { cfg.printer_name, "", "default" };
    if (!add_redirection(s, RDPDR_DTYP_PRINT, 3, args)) goto fail;
    devices = TRUE;
  } else if (cfg.printers == 2) {
    const char* args[] = { "" };  // empty name: enumerate every local printer
    if (!add_redirection(s, RDPDR_DTYP_PRINT, 1, args)) goto fail;
    devices = TRUE;
  }
  if (cfg.smartcards) {
    const char* args[] = { "" };
    if (!add_redirection(s, RDPDR_DTYP_SMARTCARD, 1, args)) goto fail;
    devices = TRUE;
  }
#if defined(ATERMIUS_RDP_NATIVE_TOUCH)
  { const char* params[] = { "rdpei" };
    if (!freerdp_client_add_dynamic_channel(s, 1, params)) goto fail;
  }
#endif
  BOOLVAL(DeviceRedirection, devices || cfg.drive_hotplug);
  BOOL play_local = cfg.audio == 0;
  BOOL capture = cfg.microphone ? TRUE : FALSE;
#if defined(_WIN32) && defined(ATERMIUS_RDP_AUDIO)
  if (capture && !win_audio_in_available()) capture = FALSE;
#endif
  c->audio_local = play_local;
  refresh_audio_devices(c);
  BOOLVAL(AudioPlayback, play_local);
  BOOLVAL(RemoteConsoleAudio, cfg.audio == 1);
  BOOLVAL(AudioCapture, capture);
#if defined(ATERMIUS_RDP_AUDIO)
  // The OS devices open only when the server first plays or records. On
  // Android a player or recorder that does not open (e.g. no microphone
  // permission) is logged and that direction stays silent; the session goes
  // on (freerdp_patches.cmake 6, 7).
  if (play_local) {
    const char* params[] = { "rdpsnd", AUDIO_SUBSYSTEM };
    if (!freerdp_client_add_static_channel(s, 2, params)) goto fail;
    if (!freerdp_client_add_dynamic_channel(s, 2, params)) goto fail;
  }
#if defined(ATERMIUS_RDP_AUDIO_IN)
  if (capture) {
    const char* params[] = { "audin", AUDIO_SUBSYSTEM };
    if (!freerdp_client_add_dynamic_channel(s, 2, params)) goto fail;
  }
#endif
#endif
#if defined(ATERMIUS_RDP_CAMERA)
  // A camera that does not open (e.g. no camera permission) fails only the
  // server's request to start that stream.
  if (cfg.cameras) {
    const char* params[] = { "rdpecam", CAMERA_SUBSYSTEM };
    if (!freerdp_client_add_dynamic_channel(s, 2, params)) goto fail;
  }
#endif
#if defined(ATERMIUS_RDP_USB)
  if (cfg.usb_count || cfg.usb_hotplug) {
    char list[MAX_USB * 10 + 8] = "dev:";
    for (UINT32 i = 0; i < cfg.usb_count; i++) {
      if (i) strcat(list, "#");
      strcat(list, cfg.usb[i]);
    }
    const char* params[] = { "urbdrc", "id", list };
    if (!freerdp_client_add_dynamic_channel(s, cfg.usb_count ? 3 : 2, params)) goto fail;
  }
#endif
  if (cfg.monitor_count && !apply_monitors(s, &cfg)) goto fail;
  #undef STR
  #undef NUM
  #undef BOOLVAL
  config_free(&cfg);
  return c;
fail:
  config_free(&cfg);
  DeleteCriticalSection(&c->lock);
  freerdp_context_free(instance); freerdp_free(instance); return NULL;
}
// Compatibility entry point for callers built against the first engine.
API void* aterm_rdp_create(const char* host, int port, const char* user,
                           const char* password, const char* pin) {
  return aterm_rdp_create_ex(host, port, user, password, pin,
                             "version=1\naudio=2\nclipboard=1\n");
}
// The system version a Windows server states in the NTLM challenge of NLA,
// noted on the connecting thread (the handshake runs inside freerdp_connect).
static WINPR_TLS UINT32 nla_server_os = 0;

// Called by FreeRDP with every NLA token from the server (patch 5 in
// freerdp_patches.cmake), raw or wrapped in SPNEGO. MS-NLMP 2.2.1.2
// CHALLENGE_MESSAGE: signature, type 2, NegotiateFlags at 20, Version at 48.
void atermius_note_nla_token(const BYTE* data, size_t length);
void atermius_note_nla_token(const BYTE* data, size_t length) {
  static const BYTE signature[12] = {'N', 'T', 'L', 'M', 'S', 'S', 'P', 0, 2, 0, 0, 0};
  if (!data) return;
  for (size_t i = 0; i + 56 <= length; i++) {
    const BYTE* m = data + i;
    if (memcmp(m, signature, sizeof(signature)) != 0) continue;
    const UINT32 flags = (UINT32)m[20] | ((UINT32)m[21] << 8) | ((UINT32)m[22] << 16) |
                         ((UINT32)m[23] << 24);
    // NEGOTIATE_VERSION and a target type (SERVER or DOMAIN), NTLM revision
    // 15, a real build. FreeRDP-based servers (GNOME Remote Desktop and
    // others) state a fixed Windows version but never set a target type.
    if ((flags & 0x02000000u) && (flags & 0x00030000u) && m[55] == 0x0F && m[48] >= 5 &&
        (m[50] | m[51]) != 0)
      nla_server_os = ((UINT32)m[48] << 24) | ((UINT32)m[49] << 16) | ((UINT32)m[51] << 8) | m[50];
    return;
  }
}
API int aterm_rdp_connect(void* handle) {
  AtermContext* c = (AtermContext*)handle;
  nla_server_os = 0;
  const BOOL connected = freerdp_connect(c->context.instance);
  c->server_os = nla_server_os;
  nla_server_os = 0;
  return connected ? 1 : 0;
}
// The Windows version the server stated during NLA, as major << 24 |
// minor << 16 | build; 0 when it stated none (no NLA, xrdp and other
// non-Windows servers). The server states it before the credentials are
// checked, so it is also set after a rejected sign-in. Informational: never
// used for trust decisions.
API UINT32 aterm_rdp_server_os(void* handle) {
  return ((AtermContext*)handle)->server_os;
}
API UINT32 aterm_rdp_error(void* handle) {
  return freerdp_get_last_error(&((AtermContext*)handle)->context);
}
API int aterm_rdp_rejected_certificate(void* handle, char* output, UINT32 capacity) {
  AtermContext* c = (AtermContext*)handle;
  if (!c->certificate_rejected || !output || capacity < 65) return 0;
  for (int i = 0; i < 32; i++) snprintf(output + i * 2, 3, "%02x", c->rejected_certificate[i]);
  output[64] = '\0';
  return 64;
}
API int aterm_rdp_poll(void* handle) {
  AtermContext* c = (AtermContext*)handle;
  if (!c->connected || freerdp_shall_disconnect_context(&c->context)) return 0;
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
  if (c->gfx_failure) return 0;
#endif
  HANDLE events[MAXIMUM_WAIT_OBJECTS];
  DWORD count = freerdp_get_event_handles(&c->context, events, MAXIMUM_WAIT_OBJECTS);
  if (!count) return 0;
  DWORD status = WaitForMultipleObjects(count, events, FALSE, 0);
  if (status == WAIT_FAILED) return 0;
  if (status == WAIT_TIMEOUT) return 1;
  return freerdp_check_event_handles(&c->context) ? 1 : 0;
}
// Optional export: 1 when a poll would find work right now, 0 otherwise. Each
// poll reads at most one PDU, so the worker can keep polling while this holds.
// Only looks: every FreeRDP event handle is manual-reset, and a zero wait
// consumes no signal.
API int aterm_rdp_pending(void* handle) {
  AtermContext* c = (AtermContext*)handle;
  if (!c || !c->connected || freerdp_shall_disconnect_context(&c->context)) return 0;
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
  if (c->gfx_failure) return 0;
#endif
  HANDLE events[MAXIMUM_WAIT_OBJECTS];
  DWORD count = freerdp_get_event_handles(&c->context, events, MAXIMUM_WAIT_OBJECTS);
  if (!count) return 0;
  DWORD status = WaitForMultipleObjects(count, events, FALSE, 0);
  return status != WAIT_TIMEOUT && status != WAIT_FAILED ? 1 : 0;
}
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
API void aterm_rdp_enable_texture(void* handle, UINT64 luid) {
  AtermContext* c = handle;
  if (c && !c->connected && !c->gpu_desktop &&
      (c->graphics_active == ATERM_GRAPHICS_AUTO || c->graphics_active == ATERM_GRAPHICS_AVC420))
    c->gpu_desktop = aterm_gpu_desktop_new(luid);
}

API void aterm_rdp_disable_texture(void* handle) {
  AtermContext* c = handle;
  if (!c) return;
  aterm_gpu_desktop_free(c->gpu_desktop);
  c->gpu_desktop = NULL;
}

// The pointer is borrowed by the caller until the next poll or free. The
// Windows runner retains its own COM reference before returning to Dart.
API void* aterm_rdp_gpu_frame(void* handle) {
  AtermContext* c = handle;
  if (!c || !c->connected || !c->gfx || c->gfx_failure ||
      c->context.gdi->inGfxFrame || c->context.gdi->suppressOutput) return NULL;
  return aterm_gpu_desktop_snapshot(c->gpu_desktop);
}

// requested mode, advertised mode, confirmed version and flags, last codec,
// last output backend, DXVA/CPU/other DXGI sample counts, output path, probe or
// decode HRESULT, D3D setup HRESULT, retry reason, primary buffer revision.
API int aterm_rdp_graphics(void* handle, UINT32* info, UINT32 capacity) {
  if (!handle || !info || capacity < 14) return 0;
  const AtermContext* c = (const AtermContext*)handle;
  info[0] = c->graphics_requested;
  info[1] = c->graphics_active;
  info[2] = c->gfx_caps;
  info[3] = c->gfx_flags;
  info[4] = c->gfx_codec;
  info[5] = c->decoder.backend;
  info[6] = c->decoder.hardware_frames;
  info[7] = c->decoder.software_frames;
  info[8] = c->decoder.other_gpu_frames;
  info[9] = 1; // GDI primary buffer -> Dart BGRA -> Flutter image
  info[10] = c->decoder.error;
  info[11] = c->decoder.hardware_init_error;
  info[12] = c->gfx_failure;
  info[13] = c->revision;
  return 14;
}
#endif
API const BYTE* aterm_rdp_frame(void* handle, UINT32* info) {
  AtermContext* c = (AtermContext*)handle; rdpGdi* g = c->context.gdi;
  if (!c->connected || !g) return NULL;
  info[0] = (UINT32)g->width; info[1] = (UINT32)g->height;
  info[2] = (UINT32)g->stride; info[3] = c->revision;
  return g->primary_buffer;
}
// info: width, height, stride, revision, dirty x, y, w, h (clipped). Reading
// consumes the accumulated dirty rectangle.
API const BYTE* aterm_rdp_frame_ex(void* handle, UINT32* info) {
  AtermContext* c = (AtermContext*)handle; rdpGdi* g = c->context.gdi;
  if (!c->connected || !g) return NULL;
  info[0] = (UINT32)g->width; info[1] = (UINT32)g->height;
  info[2] = (UINT32)g->stride; info[3] = c->revision;
  INT32 x0 = c->dirty_x0 < 0 ? 0 : c->dirty_x0, y0 = c->dirty_y0 < 0 ? 0 : c->dirty_y0;
  INT32 x1 = c->dirty_x1 > g->width ? g->width : c->dirty_x1;
  INT32 y1 = c->dirty_y1 > g->height ? g->height : c->dirty_y1;
  if (x1 <= x0 || y1 <= y0) { x0 = y0 = x1 = y1 = 0; }
  info[4] = (UINT32)x0; info[5] = (UINT32)y0; info[6] = (UINT32)(x1 - x0); info[7] = (UINT32)(y1 - y0);
  c->dirty_x0 = c->dirty_y0 = c->dirty_x1 = c->dirty_y1 = 0;
  return g->primary_buffer;
}
API int aterm_rdp_key(void* handle, UINT32 code, int down, int unicode) {
  rdpInput* input = ((AtermContext*)handle)->context.input;
  if (unicode) return freerdp_input_send_unicode_keyboard_event(input, down ? 0 : KBD_FLAGS_RELEASE, (UINT16)code);
  return freerdp_input_send_keyboard_event_ex(input, down, FALSE, code);
}
API int aterm_rdp_mouse(void* handle, int x, int y, UINT32 buttons) {
  AtermContext* c = (AtermContext*)handle; rdpInput* input = c->context.input;
  if (x < 0) x = 0;
  if (y < 0) y = 0;
  if (x > 0xffff) x = 0xffff;
  if (y > 0xffff) y = 0xffff;
  BOOL ok = freerdp_input_send_mouse_event(input, PTR_FLAGS_MOVE, (UINT16)x, (UINT16)y);
  const UINT16 flags[] = {PTR_FLAGS_BUTTON1, PTR_FLAGS_BUTTON3, PTR_FLAGS_BUTTON2};
  for (int i = 0; i < 3; i++) {
    UINT32 mask = 1u << i;
    if ((buttons ^ c->buttons) & mask)
      ok = freerdp_input_send_mouse_event(input, flags[i] | ((buttons & mask) ? PTR_FLAGS_DOWN : 0), (UINT16)x, (UINT16)y) && ok;
  }
  // Momentary wheel bits (lib/desktop/desktop_wheel.dart DesktopWheelUnits):
  // 8 up, 16 down, 32 left, 64 right; one 120-unit notch each. Horizontal
  // notches use FreeRDP's xfreerdp encoding (buttons 6/7); FreeRDP drops them
  // when the server does not announce a horizontal wheel.
  if (buttons & 8) ok = freerdp_input_send_mouse_event(input, PTR_FLAGS_WHEEL | 120, 0, 0) && ok;
  if (buttons & 16) ok = freerdp_input_send_mouse_event(input, PTR_FLAGS_WHEEL | PTR_FLAGS_WHEEL_NEGATIVE | 0x88, 0, 0) && ok;
  if (buttons & 32) ok = freerdp_input_send_mouse_event(input, PTR_FLAGS_HWHEEL | PTR_FLAGS_WHEEL_NEGATIVE | 0x88, 0, 0) && ok;
  if (buttons & 64) ok = freerdp_input_send_mouse_event(input, PTR_FLAGS_HWHEEL | 120, 0, 0) && ok;
  c->buttons = buttons & 7;
  return ok;
}
// Optional export: older installed DLLs keep the one-notch wheel bits of
// aterm_rdp_mouse. Turns the wheel at (x, y) by dx/dy signed wheel units, 120
// per notch, in the Windows convention: dy > 0 scrolls up, dx > 0 scrolls
// right (lib/desktop/desktop_wheel.dart). The rotation of one pointer event is
// a 9-bit two's complement number, so a larger amount goes out as several
// events. FreeRDP drops the horizontal ones when the server announced no
// horizontal wheel.
static BOOL wheel_rotate(rdpInput* input, UINT16 axis, int units) {
  BOOL ok = TRUE;
  while (units != 0) {
    int step = units > 255 ? 255 : (units < -255 ? -255 : units);
    UINT16 flags = (UINT16)(axis | ((unsigned int)step & WheelRotationMask));
    ok = freerdp_input_send_mouse_event(input, flags, 0, 0) && ok;
    units -= step;
  }
  return ok;
}
API int aterm_rdp_wheel(void* handle, int x, int y, int dx, int dy) {
  AtermContext* c = (AtermContext*)handle;
  if (!c) return 0;
  rdpInput* input = c->context.input;
  const int limit = 120 * 32;
  if (x < 0) x = 0;
  if (y < 0) y = 0;
  if (x > 0xffff) x = 0xffff;
  if (y > 0xffff) y = 0xffff;
  if (dx > limit) dx = limit;
  if (dx < -limit) dx = -limit;
  if (dy > limit) dy = limit;
  if (dy < -limit) dy = -limit;
  BOOL ok = freerdp_input_send_mouse_event(input, PTR_FLAGS_MOVE, (UINT16)x, (UINT16)y);
  ok = wheel_rotate(input, PTR_FLAGS_WHEEL, dy) && ok;
  ok = wheel_rotate(input, PTR_FLAGS_HWHEEL, dx) && ok;
  return ok;
}
// Optional exports: older installed DLLs continue to use mouse fallback.
API int aterm_rdp_can_touch(void* handle) {
#if defined(ATERMIUS_RDP_NATIVE_TOUCH)
  AtermContext* c = handle;
  if (!c) return 0;
  EnterCriticalSection(&c->lock);
  int ready = c->connected && c->touch && c->touch_ready;
  LeaveCriticalSection(&c->lock);
  return ready;
#else
  (void)handle; return 0;
#endif
}
// phase: 0 down, 1 move, 2 up, 3 cancel. IDs are bounded per-session slots.
API int aterm_rdp_touch(void* handle, int id, int phase, int x, int y) {
#if defined(ATERMIUS_RDP_NATIVE_TOUCH)
  AtermContext* c = handle;
  if (!c || id < 1 || id > 10 || phase < 0 || phase > 3) return 0;
  EnterCriticalSection(&c->lock);
  int ok = 0, i = id - 1; INT32 contact = -1;
  if (!c->connected || !c->touch || !c->touch_ready || !c->context.gdi) goto done;
  if (x < 0) x = 0;
  if (y < 0) y = 0;
  if (x >= c->context.gdi->width) x = c->context.gdi->width - 1;
  if (y >= c->context.gdi->height) y = c->context.gdi->height - 1;
  if (phase == 0) {
    if (c->contacts[i].active) goto done;
    ok = c->touch->TouchBegin(c->touch, id, x, y, &contact) == CHANNEL_RC_OK;
    if (ok) { c->contacts[i].active = TRUE; c->contacts[i].x = x; c->contacts[i].y = y; }
  } else if (c->contacts[i].active) {
    // MS-RDPEI UP retains the last engaged coordinates. A final move first
    // records any new pointer-up coordinate before ending that contact.
    if (phase == 1 || (phase == 2 && (x != c->contacts[i].x || y != c->contacts[i].y))) {
      if (c->touch->TouchUpdate(c->touch, id, x, y, &contact) != CHANNEL_RC_OK) goto done;
      c->contacts[i].x = x; c->contacts[i].y = y;
    }
    ok = 1;
    if (phase >= 2) {
      pcRdpeiTouchEvent finish = phase == 3 ? c->touch->TouchCancel : c->touch->TouchEnd;
      ok = finish(c->touch, id, c->contacts[i].x, c->contacts[i].y, &contact) == CHANNEL_RC_OK;
      if (ok) c->contacts[i].active = FALSE;
    }
  }
done:
  LeaveCriticalSection(&c->lock);
  return ok;
#else
  (void)handle; (void)id; (void)phase; (void)x; (void)y; return 0;
#endif
}
API int aterm_rdp_resize(void* handle, UINT32 width, UINT32 height) {
  AtermContext* c = (AtermContext*)handle;
  if (!c->disp || !c->disp_ready || width < 200 || height < 200 ||
      !desktop_size_valid(width, height)) return 0;
  DISPLAY_CONTROL_MONITOR_LAYOUT monitor = {0};
  monitor.Flags = DISPLAY_CONTROL_MONITOR_PRIMARY;
  monitor.Width = width & ~1u; monitor.Height = height;
  monitor.PhysicalWidth = 340; monitor.PhysicalHeight = 270;
  monitor.DesktopScaleFactor = c->scale ? c->scale : 100;
  monitor.DeviceScaleFactor = c->scale >= 180 ? 180 : c->scale >= 140 ? 140 : 100;
  return c->disp->SendMonitorLayout(c->disp, 1, &monitor) == CHANNEL_RC_OK;
}
// 1 when the server negotiated display control (live resolution changes).
API int aterm_rdp_can_resize(void* handle) {
  AtermContext* c = (AtermContext*)handle;
  return c->disp && c->disp_ready ? 1 : 0;
}
// All callers run on the owning poll thread; pointers remain valid until the
// next poll. info: shape revision/kind/size/hotspot, position revision/x/y.
API const BYTE* aterm_rdp_pointer(void* handle, UINT32* info) {
  if (!handle || !info) return NULL;
  AtermContext* c = (AtermContext*)handle;
  info[0] = c->cursor_revision; info[1] = c->cursor_kind;
  info[2] = c->cursor_width; info[3] = c->cursor_height;
  info[4] = c->cursor_hot_x; info[5] = c->cursor_hot_y;
  info[6] = c->pointer_revision; info[7] = c->pointer_x; info[8] = c->pointer_y;
  return c->cursor_pixels;
}
API int aterm_rdp_paste(void* handle, const BYTE* utf16, UINT32 length) {
  if (!handle || (length && !utf16)) return 0;
  AtermContext* c = (AtermContext*)handle;
  if (!c->clipboard_enabled || length > 131072 || (length & 1)) return 0;
  BYTE* copy = (BYTE*)calloc(1, length + 2);
  if (!copy) return 0;
  if (length) memcpy(copy, utf16, length);
  EnterCriticalSection(&c->lock);
  if (c->local_clipboard) { SecureZeroMemory(c->local_clipboard, c->local_clipboard_len); free(c->local_clipboard); }
  c->local_clipboard = copy; c->local_clipboard_len = length + 2;
  free(c->local_files); c->local_files = NULL; c->local_files_len = 0;
  // The first framebuffer can arrive before CLIPRDR MonitorReady. Keep the
  // latest local text until that callback announces it, instead of refusing
  // the initial offer and disabling automatic sync for this connection.
  UINT rc = c->clip && c->clipboard_ready ? send_local_format_list(c) : CHANNEL_RC_OK;
  LeaveCriticalSection(&c->lock);
  return rc == CHANNEL_RC_OK;
}
API UINT32 aterm_rdp_clipboard(void* handle, BYTE* out, UINT32 capacity, UINT32* revision) {
  AtermContext* c = (AtermContext*)handle;
  EnterCriticalSection(&c->lock);
  UINT32 length = c->remote_clipboard_len;
  *revision = c->clipboard_revision;
  if (out && capacity >= length && length) memcpy(out, c->remote_clipboard, length);
  LeaveCriticalSection(&c->lock);
  return length;
}
// Offer local files: a CLIPRDR_FILELIST (cItems + 592-byte FILEDESCRIPTORW).
// Dart builds the descriptors and serves contents on EVENT_FILE_REQUEST.
API int aterm_rdp_offer_files(void* handle, const BYTE* list, UINT32 length) {
  AtermContext* c = (AtermContext*)handle;
  if (!c->clip || !c->files_enabled || !list || length < 4) return 0;
  UINT32 items = 0; memcpy(&items, list, 4);
  if (!items || items > MAX_FILELIST_ITEMS || length != 4 + items * FILE_DESCRIPTOR_SIZE) return 0;
  BYTE* copy = (BYTE*)malloc(length);
  if (!copy) return 0;
  memcpy(copy, list, length);
  EnterCriticalSection(&c->lock);
  if (!c->server_files) { LeaveCriticalSection(&c->lock); free(copy); return 0; }
  free(c->local_files);
  c->local_files = copy; c->local_files_len = length;
  if (c->local_clipboard) { SecureZeroMemory(c->local_clipboard, c->local_clipboard_len); free(c->local_clipboard); }
  c->local_clipboard = NULL; c->local_clipboard_len = 0;
  UINT rc = send_local_format_list(c);
  LeaveCriticalSection(&c->lock);
  return rc == CHANNEL_RC_OK;
}
API int aterm_rdp_file_response(void* handle, UINT32 stream, int ok, const BYTE* data, UINT32 length) {
  AtermContext* c = (AtermContext*)handle;
  if (!c->clip || length > MAX_FILE_CHUNK || (length && !data)) return 0;
  CLIPRDR_FILE_CONTENTS_RESPONSE response = {0};
  response.common.msgFlags = ok ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
  response.streamId = stream;
  response.cbRequested = ok ? length : 0;
  response.requestedData = ok ? data : NULL;
  return c->clip->ClientFileContentsResponse(c->clip, &response) == CHANNEL_RC_OK;
}
API UINT32 aterm_rdp_remote_files(void* handle, BYTE* out, UINT32 capacity, UINT32* revision) {
  AtermContext* c = (AtermContext*)handle;
  EnterCriticalSection(&c->lock);
  UINT32 length = c->remote_files_len;
  *revision = c->files_revision;
  if (out && capacity >= length && length) memcpy(out, c->remote_files, length);
  LeaveCriticalSection(&c->lock);
  return length;
}
API int aterm_rdp_request_file(void* handle, UINT32 stream, UINT32 index, UINT32 flags,
                               UINT64 position, UINT32 size) {
  AtermContext* c = (AtermContext*)handle;
  if (!c->clip || (flags != FILECONTENTS_SIZE && flags != FILECONTENTS_RANGE) ||
      size > MAX_FILE_CHUNK || (flags == FILECONTENTS_SIZE && (size != 8 || position)))
    return 0;
  EnterCriticalSection(&c->lock);
  UINT32 items = 0;
  if (c->remote_files) memcpy(&items, c->remote_files, 4);
  LeaveCriticalSection(&c->lock);
  if (index >= items) return 0;
  CLIPRDR_FILE_CONTENTS_REQUEST request = {0};
  request.streamId = stream; request.listIndex = index; request.dwFlags = flags;
  request.nPositionLow = (UINT32)(position & 0xffffffffu);
  request.nPositionHigh = (UINT32)(position >> 32);
  request.cbRequested = size;
  return c->clip->ClientFileContentsRequest(c->clip, &request) == CHANNEL_RC_OK;
}
// Drives and USB devices while connected, on the thread that polls. 1 done,
// 0 the channel is not ready yet (try again), -1 it cannot be done.
#if defined(ATERMIUS_RDP_DEVICES)
API int aterm_rdp_drive_add(void* handle, const char* name, const char* path) {
  AtermContext* c = (AtermContext*)handle;
  if (!c || !name || !path || !drive_text_valid(name, path)) return -1;
  if (!c->connected) return 0;
  int result = 0;
  EnterCriticalSection(&c->lock);
  RdpdrClientContext* rdpdr = c->rdpdr;
  if (rdpdr && rdpdr->RdpdrRegisterDevice) {
    const char* args[] = { name, path };
    RDPDR_DEVICE* device = NULL;
    if (rdpdr->AtermiusFindDrive(rdpdr, name)) result = -1;
    else if ((device = freerdp_device_new(RDPDR_DTYP_FILESYSTEM, 2, args)) == NULL) result = -1;
    else {
      uint32_t id = 0;
      const UINT rc = rdpdr->RdpdrRegisterDevice(rdpdr, device, &id);
      result = rc == CHANNEL_RC_OK ? 1 : rc == ERROR_INVALID_STATE ? 0 : -1;
      freerdp_device_free(device);
    }
  }
  LeaveCriticalSection(&c->lock);
  return result;
}
API int aterm_rdp_drive_remove(void* handle, const char* name) {
  AtermContext* c = (AtermContext*)handle;
  if (!c || !name) return -1;
  if (!c->connected) return 0;
  int result = 0;
  EnterCriticalSection(&c->lock);
  RdpdrClientContext* rdpdr = c->rdpdr;
  if (rdpdr && rdpdr->RdpdrUnregisterDevice) {
    const uint32_t id = rdpdr->AtermiusFindDrive(rdpdr, name);
    result = id && rdpdr->RdpdrUnregisterDevice(rdpdr, 1, &id) == CHANNEL_RC_OK ? 1 : -1;
  }
  LeaveCriticalSection(&c->lock);
  return result;
}
#endif
#if defined(ATERMIUS_RDP_USB)
// Called by urbdrc (freerdp_patches.cmake 11) once it listens, and before it is freed.
void atermius_urbdrc_plugin(rdpContext* context, void* plugin, BOOL attached) {
  AtermContext* c = (AtermContext*)context;
  if (!c) return;
  EnterCriticalSection(&c->lock);
  if (attached) c->urbdrc = (URBDRC_PLUGIN*)plugin;
  else if (c->urbdrc == plugin) c->urbdrc = NULL;
  LeaveCriticalSection(&c->lock);
}
#if defined(__ANDROID__)
// The descriptor the app opened for the device being added: urbdrc asks for it
// on this thread (freerdp_patches.cmake 12).
static WINPR_TLS int usb_fd = -1;
static WINPR_TLS UINT16 usb_fd_vendor, usb_fd_product;
int atermius_usb_fd(UINT16 vendor, UINT16 product) {
  return usb_fd >= 0 && vendor == usb_fd_vendor && product == usb_fd_product ? dup(usb_fd) : -1;
}
#endif
static BOOL usb_redirected(IUDEVMAN* manager, UINT16 vendor, UINT16 product) {
  BOOL found = FALSE;
  manager->loading_lock(manager);
  manager->rewind(manager);
  while (!found && manager->has_next(manager)) {
    IUDEVICE* device = manager->get_next(manager);
    found = device->query_device_descriptor(device, ID_VENDOR) == vendor &&
            device->query_device_descriptor(device, ID_PRODUCT) == product;
  }
  manager->loading_unlock(manager);
  return found;
}
// [fd] is the open device on Android (the caller keeps and closes it), -1 elsewhere.
API int aterm_rdp_usb_add(void* handle, UINT32 vendor, UINT32 product, int fd) {
  AtermContext* c = (AtermContext*)handle;
  if (!c || vendor > 0xffff || product > 0xffff) return -1;
  if (!c->connected) return 0;
  int result = 0;
  EnterCriticalSection(&c->lock);
  IUDEVMAN* manager = c->urbdrc ? c->urbdrc->udevman : NULL;
  // The server opens the control channel first; before that nothing is announced.
  if (manager && manager->controlChannel) {
    result = 1;
    if (!usb_redirected(manager, (UINT16)vendor, (UINT16)product)) {
#if defined(__ANDROID__)
      usb_fd = fd;
      usb_fd_vendor = (UINT16)vendor;
      usb_fd_product = (UINT16)product;
#endif
      (void)add_device(manager,
                       DEVICE_ADD_FLAG_VENDOR | DEVICE_ADD_FLAG_PRODUCT | DEVICE_ADD_FLAG_REGISTER,
                       0, 0, (UINT16)vendor, (UINT16)product);
#if defined(__ANDROID__)
      usb_fd = -1;
#endif
      if (!usb_redirected(manager, (UINT16)vendor, (UINT16)product)) result = -1;
    }
  }
  LeaveCriticalSection(&c->lock);
  WINPR_UNUSED(fd);
  return result;
}
API int aterm_rdp_usb_remove(void* handle, UINT32 vendor, UINT32 product) {
  AtermContext* c = (AtermContext*)handle;
  if (!c || vendor > 0xffff || product > 0xffff) return -1;
  int result = 0;
  EnterCriticalSection(&c->lock);
  IUDEVMAN* manager = c->urbdrc ? c->urbdrc->udevman : NULL;
  if (manager) {
    result = 1;
    // One of them at a time: several devices can have the same ids.
    for (int i = 0; i < 16 && usb_redirected(manager, (UINT16)vendor, (UINT16)product); i++)
      (void)del_device(manager, DEVICE_ADD_FLAG_VENDOR | DEVICE_ADD_FLAG_PRODUCT, 0, 0,
                       (UINT16)vendor, (UINT16)product);
  }
  LeaveCriticalSection(&c->lock);
  return result;
}
#if defined(_WIN32)
API int aterm_rdp_usb_list(char* out, UINT32 capacity) {
  return out ? aterm_usb_list_windows(out, capacity) : -1;
}
#endif
#endif
// header: type, stream, a, b, c, length. Returns -1 when empty, else length.
// When capacity is too small, the event stays queued and the length returns.
API int aterm_rdp_next_event(void* handle, UINT32* header, BYTE* out, UINT32 capacity) {
  AtermContext* c = (AtermContext*)handle;
  EnterCriticalSection(&c->lock);
  AtermEvent* e = c->events_head;
  if (!e) { LeaveCriticalSection(&c->lock); return -1; }
  header[0] = e->type; header[1] = e->stream; header[2] = e->a; header[3] = e->b;
  header[4] = e->c; header[5] = e->length;
  if (e->length > capacity) { LeaveCriticalSection(&c->lock); return (int)e->length; }
  if (e->length) memcpy(out, e->data, e->length);
  c->events_head = e->next;
  if (!c->events_head) c->events_tail = NULL;
  c->event_bytes -= e->length; c->event_count--;
  LeaveCriticalSection(&c->lock);
  int length = (int)e->length;
  SecureZeroMemory(e->data, e->length);
  free(e);
  return length;
}
API void aterm_rdp_free(void* handle) {
  if (!handle) return;
  AtermContext* c = (AtermContext*)handle;
  freerdp* instance = c->context.instance;
  freerdp_disconnect(instance);
#if defined(ATERMIUS_IOS_AUDIO)
  if (c->audio_session) aterm_ios_audio_end();
#endif
#if defined(ATERMIUS_RDP_WINDOWS_AVC)
  aterm_gpu_desktop_free(c->gpu_desktop);
  c->gpu_desktop = NULL;
#endif
  if (c->local_clipboard) { SecureZeroMemory(c->local_clipboard, c->local_clipboard_len); free(c->local_clipboard); }
  if (c->remote_clipboard) { SecureZeroMemory(c->remote_clipboard, c->remote_clipboard_len); free(c->remote_clipboard); }
  free(c->local_files); free(c->remote_files);
  free(c->cursor_pixels);
  free_events(c);
  SecureZeroMemory(c->pin, sizeof(c->pin));
  DeleteCriticalSection(&c->lock);
  freerdp_context_free(instance); freerdp_free(instance);
}

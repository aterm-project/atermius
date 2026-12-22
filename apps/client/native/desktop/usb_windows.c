// The USB devices of this computer for the redirection list: names and the
// driver that has each one, read from Windows without opening anything.
#include <windows.h>
#include <setupapi.h>
#include <cfgmgr32.h>
#include <initguid.h>  // defines the DEVPKEY constants used below
#include <devpkey.h>
#include <libusb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <wctype.h>

// Values of DesktopUsbBlock in lib/desktop/desktop_devices.dart.
enum { USB_OK = 0, USB_SYSTEM_DRIVER = 1, USB_INPUT = 2, USB_HUB = 3, USB_STORAGE = 4 };

// UsbDk, when the user installed it, opens devices whatever driver has them.
static int usbdk_installed(void) {
  libusb_context* context = NULL;
  if (libusb_init(&context) != 0) return 0;
  const int found = libusb_set_option(context, LIBUSB_OPTION_USE_USBDK) == LIBUSB_SUCCESS;
  libusb_exit(context);
  return found;
}

// A REG_SZ or REG_MULTI_SZ device property; empty when it has none.
static void registry_text(HDEVINFO set, SP_DEVINFO_DATA* device, DWORD property, WCHAR* out,
                          DWORD count) {
  memset(out, 0, count * sizeof(WCHAR));
  if (!SetupDiGetDeviceRegistryPropertyW(set, device, property, NULL, (BYTE*)out,
                                         (count - 2) * sizeof(WCHAR), NULL))
    out[0] = 0;
}

static int multi_contains(const WCHAR* list, const WCHAR* prefix) {
  for (const WCHAR* p = list; *p; p += wcslen(p) + 1)
    if (_wcsnicmp(p, prefix, wcslen(prefix)) == 0) return 1;
  return 0;
}

// What the functions below a device are: a disk, a keyboard or a mouse.
static void descendants(DEVINST parent, int depth, int* storage, int* input) {
  DEVINST child = 0;
  if (depth > 4 || CM_Get_Child(&child, parent, 0) != CR_SUCCESS) return;
  do {
    WCHAR text[256] = {0};
    ULONG size = sizeof(text) - sizeof(WCHAR);
    if (CM_Get_DevNode_Registry_PropertyW(child, CM_DRP_CLASS, NULL, text, &size, 0) == CR_SUCCESS) {
      if (_wcsicmp(text, L"Keyboard") == 0 || _wcsicmp(text, L"Mouse") == 0) *input = 1;
      if (_wcsicmp(text, L"DiskDrive") == 0 || _wcsicmp(text, L"CDROM") == 0) *storage = 1;
    }
    memset(text, 0, sizeof(text));
    size = sizeof(text) - sizeof(WCHAR);
    if (CM_Get_DevNode_Registry_PropertyW(child, CM_DRP_SERVICE, NULL, text, &size, 0) == CR_SUCCESS &&
        (_wcsicmp(text, L"USBSTOR") == 0 || _wcsicmp(text, L"UASPStor") == 0))
      *storage = 1;
    descendants(child, depth + 1, storage, input);
  } while (CM_Get_Sibling(&child, child, 0) == CR_SUCCESS);
}

// UTF-8 without the two separators of the list.
static void utf8_field(const WCHAR* in, char* out, int capacity) {
  if (WideCharToMultiByte(CP_UTF8, 0, in, -1, out, capacity, NULL, NULL) <= 0) out[0] = 0;
  out[capacity - 1] = 0;
  for (char* p = out; *p; p++)
    if (*p == '\t' || *p == '\n' || *p == '\r') *p = ' ';
}

// "vvvv:pppp\tblock\tmanufacturer\tproduct\n" for every attached device.
// Returns the bytes written, or -1.
int aterm_usb_list_windows(char* out, unsigned capacity) {
  HDEVINFO set = SetupDiGetClassDevsW(NULL, L"USB", NULL, DIGCF_PRESENT | DIGCF_ALLCLASSES);
  if (set == INVALID_HANDLE_VALUE) return -1;
  const int usbdk = usbdk_installed();
  unsigned used = 0;
  unsigned seen[128];
  unsigned seen_count = 0;
  SP_DEVINFO_DATA device = {sizeof(device)};
  for (DWORD i = 0; SetupDiEnumDeviceInfo(set, i, &device); i++) {
    WCHAR id[256];
    unsigned vendor = 0, product = 0;
    if (!SetupDiGetDeviceInstanceIdW(set, &device, id, 256, NULL)) continue;
    // Interfaces of a composite device ("&MI_00") and root hubs are skipped.
    if (swscanf_s(id, L"USB\\VID_%4x&PID_%4x", &vendor, &product) != 2 || wcsstr(id, L"&MI_"))
      continue;
    const unsigned key = (vendor << 16) | product;
    unsigned n = 0;
    while (n < seen_count && seen[n] != key) n++;
    if (n < seen_count || seen_count >= 128) continue;
    seen[seen_count++] = key;

    WCHAR service[128], compatible[1024], maker[256], name[256];
    registry_text(set, &device, SPDRP_SERVICE, service, 128);
    registry_text(set, &device, SPDRP_COMPATIBLEIDS, compatible, 1024);
    registry_text(set, &device, SPDRP_MFG, maker, 256);
    // Windows names generic drivers "(Standard ...)": not the manufacturer.
    if (maker[0] == L'(') maker[0] = 0;
    memset(name, 0, sizeof(name));
    DEVPROPTYPE type = 0;
    if (!SetupDiGetDevicePropertyW(set, &device, &DEVPKEY_Device_BusReportedDeviceDesc, &type,
                                   (BYTE*)name, sizeof(name) - sizeof(WCHAR), NULL, 0) ||
        type != DEVPROP_TYPE_STRING || !name[0]) {
      registry_text(set, &device, SPDRP_FRIENDLYNAME, name, 256);
      if (!name[0]) registry_text(set, &device, SPDRP_DEVICEDESC, name, 256);
    }

    int storage = multi_contains(compatible, L"USB\\Class_08") || _wcsicmp(service, L"USBSTOR") == 0 ||
                  _wcsicmp(service, L"UASPStor") == 0;
    int input = 0;
    const int hub = multi_contains(compatible, L"USB\\Class_09") ||
                    multi_contains(compatible, L"USB\\DevClass_09") ||
                    _wcsnicmp(service, L"usbhub", 6) == 0;
    if (!hub) descendants(device.DevInst, 0, &storage, &input);
    const int block = hub       ? USB_HUB
                      : storage ? USB_STORAGE
                      : input   ? USB_INPUT
                      : (usbdk || _wcsicmp(service, L"WinUSB") == 0) ? USB_OK
                                                                     : USB_SYSTEM_DRIVER;
    char manufacturer[256], label[256], line[640];
    utf8_field(maker, manufacturer, sizeof(manufacturer));
    utf8_field(name, label, sizeof(label));
    const int length = snprintf(line, sizeof(line), "%04x:%04x\t%d\t%s\t%s\n", vendor, product,
                                block, manufacturer, label);
    if (length <= 0 || (unsigned)length >= sizeof(line) || used + (unsigned)length > capacity)
      continue;
    memcpy(out + used, line, (size_t)length);
    used += (unsigned)length;
  }
  SetupDiDestroyDeviceInfoList(set);
  return (int)used;
}

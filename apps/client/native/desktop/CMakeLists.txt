cmake_minimum_required(VERSION 3.28)
project(atermius_rdp LANGUAGES C CXX)
include(FetchContent)
# Build the protocol engine into the application. No local daemon or CLI viewer.
# Redirection channels use only capabilities already present in the OS:
# Windows (Win32 files, winmm, spooler, winscard, Media Foundation) and
# Android (POSIX files, OpenSL ES, NDK Camera2 + MediaCodec). No driver is
# installed or replaced. Generic USB (libusb) is opt-in and only reaches
# devices already bound to WinUSB.
if(ANDROID OR APPLE)
  # This engine uses no JSON files; avoid an accidental host JSON library.
  set(WITH_JSON_DISABLED ON CACHE BOOL "" FORCE)
endif()
if(APPLE)
  set(WITH_CAIRO OFF CACHE BOOL "" FORCE)
  set(WITH_APPLE_VIDEOTOOLBOX OFF CACHE BOOL "" FORCE)
  set(WITH_CLIENT_MAC OFF CACHE BOOL "" FORCE)
  set(WITH_GSSAPI_HEIMDAL OFF CACHE BOOL "" FORCE)
  set(WITH_INTERNAL_MD4 ON CACHE BOOL "" FORCE)
  set(WITH_INTERNAL_RC4 ON CACHE BOOL "" FORCE)
endif()
if(WIN32)
  set(_windows_default ON)
else()
  set(_windows_default OFF)
endif()
if(WIN32 OR ANDROID)
  set(_media_default ON)
else()
  set(_media_default OFF)
endif()
if(WIN32 OR ANDROID OR APPLE)
  set(_audio_default ON)
else()
  set(_audio_default OFF)
endif()
option(ATERMIUS_RDP_DEVICES "Folder (drive) redirection" ON)
option(ATERMIUS_RDP_PRINTER "Printer redirection (Windows spooler backend)" ${_windows_default})
option(ATERMIUS_RDP_SMARTCARD "Smart card redirection (system WinSCard)" ${_windows_default})
option(ATERMIUS_RDP_AUDIO "Audio playback (winmm, OpenSL ES, macOS/iOS); microphone on Windows and Android" ${_audio_default})
option(ATERMIUS_RDP_CAMERA "Camera redirection (Media Foundation HAL on Windows, NDK Camera2 + MediaCodec H.264 on Android)" ${_media_default})
option(ATERMIUS_RDP_USB "Generic USB redirection via libusb (Windows: WinUSB or an installed UsbDk; Android: UsbManager)" OFF)
option(ATERMIUS_RDP_WINDOWS_AVC "Build the opt-in Windows RDP graphics decoder" ${_windows_default})
if(ATERMIUS_RDP_WINDOWS_AVC AND NOT WIN32)
  message(FATAL_ERROR "The Windows RDP graphics decoder requires Media Foundation and D3D11")
endif()
set(WITH_MEDIA_FOUNDATION ${ATERMIUS_RDP_WINDOWS_AVC} CACHE BOOL "" FORCE)
# Each enabled redirection needs a system backend; there is none elsewhere, so
# refuse at configure time instead of building a switch that cannot work.
if(ATERMIUS_RDP_AUDIO AND NOT (WIN32 OR ANDROID OR APPLE))
  message(FATAL_ERROR "Atermius audio uses winmm (Windows), OpenSL ES (Android) or the Apple backends")
endif()
if(ATERMIUS_RDP_CAMERA AND NOT (WIN32 OR ANDROID))
  message(FATAL_ERROR "The Atermius camera HAL uses Media Foundation (Windows) or NDK Camera2 (Android)")
endif()
# libusb is LGPL-2.1: it is linked dynamically and shipped beside the engine.
# On Windows from a separate vcpkg x64-windows (DLL) prefix, on Android as
# libusb1.0.so built by android/build_engine.sh. No USB driver is installed;
# on Windows only WinUSB devices can be opened (any device with UsbDk).
set(ATERMIUS_LIBUSB_ROOT "" CACHE PATH "Dynamic libusb prefix, e.g. <vcpkg>/installed/x64-windows")
if(ATERMIUS_RDP_USB AND ANDROID)
  set(_libusb_include "${ATERMIUS_LIBUSB_ROOT}/include/libusb-1.0")
  set(_libusb_import "${ATERMIUS_LIBUSB_ROOT}/lib/libusb1.0.so")
  foreach(_required "${_libusb_include}/libusb.h" "${_libusb_import}")
    if(NOT EXISTS "${_required}")
      message(FATAL_ERROR "Android libusb file missing: ${_required} (ATERMIUS_LIBUSB_ROOT)")
    endif()
  endforeach()
  set(LIBUSB_1_INCLUDE_DIRS "${_libusb_include}" CACHE PATH "" FORCE)
  set(LIBUSB_1_LIBRARIES "${_libusb_import}" CACHE FILEPATH "" FORCE)
  set(LIBUSB_1_INCLUDE_DIR "${_libusb_include}" CACHE PATH "" FORCE)
  set(LIBUSB_1_LIBRARY "${_libusb_import}" CACHE FILEPATH "" FORCE)
endif()
if(ATERMIUS_RDP_USB AND WIN32)
  if(NOT ATERMIUS_LIBUSB_ROOT)
    message(FATAL_ERROR "ATERMIUS_RDP_USB=ON needs ATERMIUS_LIBUSB_ROOT (vcpkg install libusb:x64-windows)")
  endif()
  set(_libusb_include "${ATERMIUS_LIBUSB_ROOT}/include/libusb-1.0")
  set(_libusb_import "${ATERMIUS_LIBUSB_ROOT}/lib/libusb-1.0.lib")
  set(ATERMIUS_LIBUSB_DLL "${ATERMIUS_LIBUSB_ROOT}/bin/libusb-1.0.dll")
  foreach(_required "${_libusb_include}/libusb.h" "${_libusb_import}" "${ATERMIUS_LIBUSB_DLL}")
    if(NOT EXISTS "${_required}")
      message(FATAL_ERROR "Dynamic libusb file missing: ${_required}")
    endif()
  endforeach()
  # Pre-seed FreeRDP's Findlibusb-1.0 so it cannot pick a static copy.
  set(LIBUSB_1_INCLUDE_DIRS "${_libusb_include}" CACHE PATH "" FORCE)
  set(LIBUSB_1_LIBRARIES "${_libusb_import}" CACHE FILEPATH "" FORCE)
endif()

set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(WITH_SERVER OFF CACHE BOOL "" FORCE)
set(WITH_SHADOW OFF CACHE BOOL "" FORCE)
set(WITH_PROXY OFF CACHE BOOL "" FORCE)
set(WITH_CLIENT ON CACHE BOOL "" FORCE)
set(WITH_CLIENT_COMMON ON CACHE BOOL "" FORCE)
set(WITH_CLIENT_SDL OFF CACHE BOOL "" FORCE)
set(WITH_CLIENT_WINDOWS OFF CACHE BOOL "" FORCE)
set(WITH_CLIENT_SDL2 OFF CACHE BOOL "" FORCE)
set(WITH_CLIENT_SDL3 OFF CACHE BOOL "" FORCE)
set(WITH_X11 OFF CACHE BOOL "" FORCE)
set(WITH_WAYLAND OFF CACHE BOOL "" FORCE)
set(WITH_SAMPLE OFF CACHE BOOL "" FORCE)
set(WITH_PLATFORM_SERVER OFF CACHE BOOL "" FORCE)
set(WITH_WINPR_TOOLS OFF CACHE BOOL "" FORCE)
set(WITH_WINPR_JSON OFF CACHE BOOL "" FORCE)
set(WITH_AAD OFF CACHE BOOL "" FORCE)
set(WITH_SMARTCARD_EMULATE OFF CACHE BOOL "" FORCE)
set(WITH_SMARTCARD_PCSC OFF CACHE BOOL "" FORCE)
set(WITH_PCSC OFF CACHE BOOL "" FORCE)
set(WITH_PCSC_WINPR OFF CACHE BOOL "" FORCE)
set(WITH_PKCS11 OFF CACHE BOOL "" FORCE)
set(WITH_KRB5 OFF CACHE BOOL "" FORCE)
set(WITH_GSSAPI OFF CACHE BOOL "" FORCE)
set(WITH_MANPAGES OFF CACHE BOOL "" FORCE)
set(WITH_FFMPEG OFF CACHE BOOL "" FORCE)
set(WITH_SWSCALE OFF CACHE BOOL "" FORCE)
set(WITH_JPEG OFF CACHE BOOL "" FORCE)
set(WITH_OPENH264 OFF CACHE BOOL "" FORCE)
set(WITH_OPENH264_LOADING OFF CACHE BOOL "" FORCE)
set(WITH_OPUS OFF CACHE BOOL "" FORCE)
set(WITH_DSP_FFMPEG OFF CACHE BOOL "" FORCE)
set(WITH_ALSA OFF CACHE BOOL "" FORCE)
set(WITH_PULSE OFF CACHE BOOL "" FORCE)
set(WITH_CUPS OFF CACHE BOOL "" FORCE)
set(WITH_FUSE OFF CACHE BOOL "" FORCE)
set(WITH_URIPARSER OFF CACHE BOOL "" FORCE)
set(WITH_WEBVIEW OFF CACHE BOOL "" FORCE)
set(WITH_OSS OFF CACHE BOOL "" FORCE)
set(WITH_RDPECAM_MOVIE OFF CACHE BOOL "" FORCE)
set(WITH_RDPECAM_GSTREAMER OFF CACHE BOOL "" FORCE)
if(WIN32)
  set(WITH_WINMM ${ATERMIUS_RDP_AUDIO} CACHE BOOL "" FORCE)
else()
  set(WITH_WINMM OFF CACHE BOOL "" FORCE)
endif()
if(APPLE)
  # rdpsnd "mac" (AVAudioEngine) and "ios" (RemoteIO). The microphone stays
  # off on Apple: it would need the permission, its Info.plist text and an
  # entitlement, and nothing here has ever captured with these backends.
  if(IOS)
    set(WITH_MACAUDIO OFF CACHE BOOL "" FORCE)
    set(WITH_IOSAUDIO ${ATERMIUS_RDP_AUDIO} CACHE BOOL "" FORCE)
  else()
    set(WITH_MACAUDIO ${ATERMIUS_RDP_AUDIO} CACHE BOOL "" FORCE)
    set(WITH_IOSAUDIO OFF CACHE BOOL "" FORCE)
  endif()
endif()
if(ANDROID)
  # Audio: OpenSL ES (libOpenSLES, API 9+) for rdpsnd "opensles" and audin
  # "opensles". Never AAudio: libaaudio exists only from API 26 and a NEEDED
  # entry the device lacks makes the whole engine fail to load (minSdk 24).
  # freerdp_patches.cmake (6, 7) keeps a device that does not open (no
  # microphone permission) from aborting the app or ending the session.
  set(WITH_OPENSLES ${ATERMIUS_RDP_AUDIO} CACHE BOOL "" FORCE)
  set(WITH_AAUDIO OFF CACHE BOOL "" FORCE)
  # Camera: rdpecam "android" (NDK Camera2 + AImageReader, API 24) delivers
  # NV12 that the device's MediaCodec encoder turns into H.264
  # (libfreerdp/codec/video.c and h264_mediacodec.c; FFmpeg/swscale stay off).
  # freerdp_patches.cmake (8, 9) limits WITH_MEDIACODEC to that encoder: no
  # H.264 decoder is created on connect (WITH_GFX_H264 turns on, but the
  # graphics pipeline is never negotiated) and audio stays PCM instead of
  # moving to MediaCodec AAC.
  set(WITH_MEDIACODEC ${ATERMIUS_RDP_CAMERA} CACHE BOOL "" FORCE)
  # h264_mediacodec.c builds with __ANDROID_UNAVAILABLE_SYMBOLS_ARE_WEAK__: its
  # MediaCodec calls newer than API 24 become weak imports, which only a
  # __builtin_available check may reach. Make a missing check a compile error
  # (every other file keeps the NDK's strict mode, where any use is an error),
  # so the engine still loads and runs on API 24.
  add_compile_options(-Werror=unguarded-availability)
endif()
foreach(channel RDPDR RDPSND AUDIN AINPUT RAIL RDPGFX RDPEI GEOMETRY VIDEO ENCOMSP REMDESK ECHO URBDRC TSMF SMARTCARD PRINTER DRIVE SERIAL PARALLEL LOCATION RDP2TCP RDPECAM)
  set(CHANNEL_${channel} OFF CACHE BOOL "" FORCE)
endforeach()
if(ATERMIUS_RDP_WINDOWS_AVC)
  set(CHANNEL_RDPGFX ON CACHE BOOL "" FORCE)
  set(ATERMIUS_RDP_MF_DECODER "${CMAKE_CURRENT_SOURCE_DIR}/rdp_decoder_mf.cpp")
endif()
if(ATERMIUS_RDP_DEVICES OR ATERMIUS_RDP_PRINTER OR ATERMIUS_RDP_SMARTCARD)
  set(CHANNEL_RDPDR ON CACHE BOOL "" FORCE)
endif()
set(CHANNEL_RDPEI ON CACHE BOOL "" FORCE)
set(CHANNEL_DRIVE ${ATERMIUS_RDP_DEVICES} CACHE BOOL "" FORCE)
set(CHANNEL_PRINTER ${ATERMIUS_RDP_PRINTER} CACHE BOOL "" FORCE)
set(CHANNEL_SMARTCARD ${ATERMIUS_RDP_SMARTCARD} CACHE BOOL "" FORCE)
# FreeRDP always pairs rdpdr with an rdpsnd channel (sys:fake when audio is
# off) because Windows servers expect it; the channel must therefore be built
# whenever device redirection is. Playback still requires ATERMIUS_RDP_AUDIO.
if(ATERMIUS_RDP_AUDIO OR CHANNEL_RDPDR)
  set(CHANNEL_RDPSND ON CACHE BOOL "" FORCE)
else()
  set(CHANNEL_RDPSND OFF CACHE BOOL "" FORCE)
endif()
if(APPLE)
  set(CHANNEL_AUDIN OFF CACHE BOOL "" FORCE)
else()
  set(CHANNEL_AUDIN ${ATERMIUS_RDP_AUDIO} CACHE BOOL "" FORCE)
endif()
set(CHANNEL_RDPECAM ${ATERMIUS_RDP_CAMERA} CACHE BOOL "" FORCE)
if(ANDROID)
  # FreeRDP 3.33 builds only the server half of rdpecam unless the client is
  # asked for (channels/rdpecam/ChannelOptions.cmake), and without the client
  # drdynvc cannot load the requested rdpecam addin. Windows needs the same
  # switch; it is left unchanged here until a Windows build verifies it.
  set(CHANNEL_RDPECAM_CLIENT ${ATERMIUS_RDP_CAMERA} CACHE BOOL "" FORCE)
endif()
set(CHANNEL_URBDRC ${ATERMIUS_RDP_USB} CACHE BOOL "" FORCE)
# Android builds only the server half unless the client is asked for, as with rdpecam.
set(CHANNEL_URBDRC_CLIENT ${ATERMIUS_RDP_USB} CACHE BOOL "" FORCE)
set(WITH_CHANNELS ON CACHE BOOL "" FORCE)
set(BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
FetchContent_Declare(freerdp
  URL https://github.com/FreeRDP/FreeRDP/releases/download/3.33.0/freerdp-3.33.0.tar.gz
  URL_HASH SHA256=80cbcf17a7de00909f2be805c7d93764596cd712046addc18c30594137c0b879
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE
  # Applied once after extraction, before FreeRDP is configured.
  PATCH_COMMAND ${CMAKE_COMMAND} -DFREERDP_SOURCE=<SOURCE_DIR>
    -P ${CMAKE_CURRENT_SOURCE_DIR}/freerdp_patches.cmake)
if(FETCHCONTENT_SOURCE_DIR_FREERDP)
  # A pre-extracted source bypasses PATCH_COMMAND; patch it the same way.
  execute_process(COMMAND ${CMAKE_COMMAND} -DFREERDP_SOURCE=${FETCHCONTENT_SOURCE_DIR_FREERDP}
    -P ${CMAKE_CURRENT_SOURCE_DIR}/freerdp_patches.cmake RESULT_VARIABLE _patched)
  if(NOT _patched EQUAL 0)
    message(FATAL_ERROR "FreeRDP source patches failed")
  endif()
endif()
FetchContent_MakeAvailable(freerdp)
if(ATERMIUS_RDP_WINDOWS_AVC)
  target_include_directories(freerdp-codecs PRIVATE ${freerdp_SOURCE_DIR}/libfreerdp/codec)
  target_link_libraries(freerdp PRIVATE d3d11 dxgi dxguid mfplat mfuuid ole32)
  set(_mf_test "${CMAKE_CURRENT_SOURCE_DIR}/../../../../integration/native/rdp_mf_decoder_test.c")
  if(EXISTS "${_mf_test}")
    add_executable(atermius_rdp_mf_test EXCLUDE_FROM_ALL "${_mf_test}")
    target_include_directories(atermius_rdp_mf_test PRIVATE
      "${CMAKE_CURRENT_SOURCE_DIR}" ${freerdp_SOURCE_DIR}/include ${freerdp_BINARY_DIR}/include
      ${freerdp_SOURCE_DIR}/winpr/include ${freerdp_BINARY_DIR}/winpr/include)
    target_link_libraries(atermius_rdp_mf_test PRIVATE freerdp winpr)
  endif()
endif()
include(${CMAKE_CURRENT_SOURCE_DIR}/bitmap_padding.cmake)
find_package(OpenSSL REQUIRED)
set(_sources atermius_rdp.c)
if(ATERMIUS_RDP_CAMERA AND WIN32)
  list(APPEND _sources camera_mf.c)
endif()
if(ATERMIUS_RDP_USB AND WIN32)
  list(APPEND _sources usb_windows.c)
endif()
if(ATERMIUS_RDP_AUDIO AND IOS)
  # The app's audio session while remote desktop sound plays. Built by the C
  # compiler like FreeRDP's own .m files: with OBJC enabled only here, CMake
  # hands those files to a language their directories have no rules for.
  list(APPEND _sources audio_session_ios.m)
endif()
add_library(atermius_rdp SHARED ${_sources})
if(ATERMIUS_RDP_AUDIO AND IOS)
  target_link_libraries(atermius_rdp PRIVATE "-framework AVFoundation" "-framework AudioToolbox")
endif()
if(ATERMIUS_RDP_USB)
  target_include_directories(atermius_rdp PRIVATE "${_libusb_include}"
    ${freerdp_SOURCE_DIR}/channels/urbdrc/client ${freerdp_SOURCE_DIR}/channels/urbdrc/common)
  target_link_libraries(atermius_rdp PRIVATE "${_libusb_import}")
  if(WIN32)
    target_link_libraries(atermius_rdp PRIVATE setupapi cfgmgr32)
  endif()
endif()
if(WIN32)
  target_compile_definitions(atermius_rdp PRIVATE FREERDP_EXPORTS)
endif()
foreach(_feature DEVICES PRINTER SMARTCARD AUDIO CAMERA USB)
  if(ATERMIUS_RDP_${_feature})
    target_compile_definitions(atermius_rdp PRIVATE ATERMIUS_RDP_${_feature})
  endif()
endforeach()
target_compile_definitions(atermius_rdp PRIVATE ATERMIUS_RDP_NATIVE_TOUCH)
if(ATERMIUS_RDP_WINDOWS_AVC)
  target_compile_definitions(atermius_rdp PRIVATE ATERMIUS_RDP_WINDOWS_AVC)
endif()
target_link_libraries(atermius_rdp PRIVATE freerdp-client freerdp winpr OpenSSL::Crypto)
if(ATERMIUS_RDP_CAMERA AND WIN32)
  target_link_libraries(atermius_rdp PRIVATE mfplat mfreadwrite mf mfuuid ole32)
  target_include_directories(atermius_rdp PRIVATE ${freerdp_SOURCE_DIR}/channels/rdpecam/client)
endif()
target_include_directories(atermius_rdp PRIVATE
  ${freerdp_SOURCE_DIR}/include ${freerdp_BINARY_DIR}/include
  ${freerdp_SOURCE_DIR}/winpr/include ${freerdp_BINARY_DIR}/winpr/include)
set_target_properties(atermius_rdp PROPERTIES C_STANDARD 11)
if(ANDROID)
  # One self-contained engine per ABI (android/build_engine.sh): FreeRDP, WinPR
  # and OpenSSL are linked statically; android/exports.map exports only the
  # engine ABI plus WinPR's JNI_OnLoad. Only Android system libraries stay
  # dynamic. 16 KB page alignment for Android 15+.
  set(_exports "${CMAKE_CURRENT_SOURCE_DIR}/android/exports.map")
  target_link_libraries(atermius_rdp PRIVATE log)
  target_link_options(atermius_rdp PRIVATE "-Wl,--version-script=${_exports}"
    -Wl,-u,JNI_OnLoad -Wl,-z,max-page-size=16384 -Wl,--no-undefined
    -Wl,--thinlto-jobs=2 -Wl,--threads=2)
  set_target_properties(atermius_rdp PROPERTIES LINK_DEPENDS "${_exports}")
elseif(APPLE)
  # Self-contained Apple engine (apple/build_engine.sh): FreeRDP, WinPR and
  # OpenSSL are linked statically; apple/exports.txt hides all OpenSSL/FreeRDP
  # symbols so they never collide with Flutter/Firebase BoringSSL.
  set(_exports "${CMAKE_CURRENT_SOURCE_DIR}/apple/exports.txt")
  find_package(ZLIB REQUIRED)
  target_link_libraries(atermius_rdp PRIVATE ZLIB::ZLIB "-framework CoreFoundation" "-framework Foundation")
  target_link_options(atermius_rdp PRIVATE "-Wl,-exported_symbols_list,${_exports}" -Wl,-dead_strip)
  set_target_properties(atermius_rdp PROPERTIES
    MACOSX_RPATH ON
    INSTALL_NAME_DIR "@rpath"
    LINK_DEPENDS "${_exports}")
endif()
if(ATERMIUS_RDP_USB AND WIN32)
  add_custom_command(TARGET atermius_rdp POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "${ATERMIUS_LIBUSB_DLL}" "$<TARGET_FILE_DIR:atermius_rdp>")
  install(FILES "${ATERMIUS_LIBUSB_DLL}" DESTINATION .)
endif()
install(TARGETS atermius_rdp RUNTIME DESTINATION . LIBRARY DESTINATION .)

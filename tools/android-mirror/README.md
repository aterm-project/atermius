# Atermius Android mirror

The Flutter client and Linux account MCP use an Android 8+ helper in one authorized ADB stream. It uses [scrcpy 5.2](https://github.com/Genymobile/scrcpy/tree/v5.2) for the display surface, coordinate mapping and event injection. Atermius supplies the frame encoder, input adapter and UI Automation reader. The two copies of `mirror.jar` must match. Both contain the Apache 2.0 license. The [notice](../../apps/client/assets/adb/NOTICE) is also included separately in both distributions.

## Build

Use OpenJDK 21, Android SDK platform 36, build-tools 36.0.0, Python 3 and a POSIX shell with Bash. Set `ANDROID_HOME` to the SDK, then run `tools/android-mirror/build.sh`. The build checks a pinned SHA-256 digest of the official source archive before extraction. Set `SCRCPY_ARCHIVE` to an existing tarball for offline builds. The only change to upstream Java is the compile-time substitution of API level 37 for its Android 17 constant. R8 removes unused code. The client builds use the resulting assets directly and do not fetch anything at runtime.

## Session

The client uses the [ADB transport](https://android.googlesource.com/platform/packages/modules/adb/+/HEAD/docs/dev/protocol.md) to open one fixed `exec:` service. Android receives the bundled JAR in a private temporary directory under the shell account. The bootstrap verifies its digest before starting `app_process`. The helper removes its own file after loading, then ends when its stream closes. No APK, TCP listener, recording, clipboard synchronization, audio capture or permission changes are needed. The legacy TCP transport itself is unencrypted. Keep the Android segment on a trusted network.

All mirror fields use big-endian byte order inside the ADB stream. The helper sends one frame on startup, before the first request, so the uploader cannot consume the first command. A reply contains a one-byte type, a 32-bit display generation, two 16-bit dimensions and a 32-bit payload length. Each request gets one reply. The client allows one outstanding request at a time.

| Request | Reply |
| --- | --- |
| `F` | `F` with one JPEG up to 6 MiB, or `N` with no payload when unchanged |
| `C` | `C` with up to 120 visible controls in 48 KiB of JSON, `U` for unavailable, or `P` for protected |
| `M` | Pointer event with x, y and button mask. Reply `A` on success or `E` on rejection |
| `K` | X11 keysym, down flag and zero. Reply `A` or `E` |
| `Q` | Stop and close the stream |

`C`, `M` and `K` carry a 32-bit generation and three 32-bit arguments, unused arguments zero. `S` rejects a request when the display has changed. The next frame has the new geometry. Input text is never part of the shell command. Android’s virtual keyboard decides which characters it can inject.

The display adapter encodes changed frames on demand, with a long edge up to 2160 pixels. It uses Motion JPEG so the same stream can be decoded in a browser, Flutter and the standalone Go binary. It does not require an H.264 decoder. An active window tree read uses [UiAutomation](https://developer.android.com/reference/android/app/UiAutomation) with existing accessibility services left active. Device-specific restrictions can make this tree unavailable. Edit values are excluded. Protected fields cause handoff.

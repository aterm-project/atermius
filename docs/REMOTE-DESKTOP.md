# RDP、VNC、ADB 与本机 Console

[文档导航](README.md) · [平台矩阵](FEATURES.md) · [安装构建](INSTALLATION.md)

## 选择连接路径

| 路径 | 前提与范围 |
| --- | --- |
| Windows 原生 RDP | 与应用匹配的 `atermius_rdp.dll` bundle，直接连接目标，不依赖 guacd |
| Android 原生 RDP | APK 内的 `libatermius_rdp.so`（arm64-v8a、x86_64），直接连接目标，不依赖 guacd 或外部查看器 |
| [Android ADB](ADB.md) | 原生直连、账户中继或远程设备转发。默认端口 5555，设备授权，无需 guacd |
| 原生 VNC | 使用应用中的直接 RFB 实现，具体平台取决于构建和运行能力 |
| 账户模式浏览器 RDP/VNC | 服务端配置 guacd 和来源，并启用 Relay |
| RDP/VNC 连接来源选「服务器」 | 原生客户端也改用服务端 guacd 桌面网关（需 Relay 与 guacd）；服务器能看到画面、输入和登录凭据，本机第一次这样连接前会确认一次 |
| 原生客户端经另一台设备（连接来源选该设备） | 本机回环地址上的临时隧道经目标设备拨出，与跳板机隧道相同；端到端加密，RDP 证书仍按真实主机校验；没有内置引擎的 Linux 经同一隧道使用本机 guacd。见[设备间远程访问](REMOTE-ACCESS.zh-CN.md) |
| 浏览器 RDP/VNC 经另一台设备 | 服务端需开启 `ATERMIUS_REMOTE_ACCESS_SERVER_DESKTOP` 并配置 guacd；目标设备建立 TCP 连接，桌面由服务器的 guacd 运行，服务器能看到画面和登录凭据，目标设备上标为「经由服务器」 |
| 临时访客 SSH/RDP | 单独的可信分享网关，要求 SQLite、HTTPS、胶囊与链接策略 |
| 本机 Shell / 串口 Console | 本机 Shell 需桌面操作系统和已安装的 Shell；串口 Console 支持 Windows COM、macOS `/dev/cu.*`、Linux `/dev/tty{S,USB,ACM,AMA}*` 与 `/dev/serial/by-id/*`，以及 Android 经 OTG 连接的 USB 转串口适配器（见[快捷连接](QUICK-CONNECT.md)）；浏览器不能创建系统进程或串口。也可以在另一台设备上打开 Console 或串口，见[本机 Shell](LOCAL-SHELL.md#console-on-another-device) |

添加主机时选择协议并检查端口，默认 SSH/RDP/VNC 分别为 22/3389/5900；保留自定义端口。密码、证书指纹及协议设置随主机加密保存。

在原生客户端，新建或编辑 RDP/VNC 主机时填写远程桌面的实际地址、端口和登录凭据，然后在「跳板主机」（iOS 位于「高级选项」）选择一台已保存的 SSH 主机。点击连接后，客户端使用跳板机自己的 SSH 凭据验证每一跳，在本机 `127.0.0.1` 自动分配临时 TCP 端口并打开远程桌面。最后一跳需要允许 TCP 转发，并能访问目标地址。原生 RDP 需要随本版本构建的引擎，证书仍按远程桌面的实际主机校验。关闭会话会释放监听端口，重新连接会自动建立新隧道。网页版可保存此设置，使用跳板连接时需打开原生客户端。

主机编辑器里的「连接来源」决定 RDP/VNC 主机走上表哪条路径；未设置时等同「本机」。选中的设备不可用时直接报错，不会改走本机或服务器。

### 在其他设备上查看远程桌面

开启[设备间远程访问](REMOTE-ACCESS.zh-CN.md)和远程会话同步后，其他设备可以在「远程设备」页面「查看」或「控制」这台设备上正在运行的 RDP/VNC 会话。画面是镜像：先发送一张完整画面，之后只发变化区域并压缩，默认每秒 8 帧（最多 15 帧），不支持远端调整分辨率，尺寸以这台设备的视图为准。输入只来自持有控制权的那一台设备，本机始终可以操作；接入方可以在标签菜单里「获取控制权」或「释放控制权」。只有内置引擎直接驱动的会话可以接入，经 guacd 运行的会话显示为「无法从其他设备打开」。「分离」不会结束这里的会话。

## 证书与登录

Windows 在取得被拒证书时显示目标和证书 DER 的 SHA-256。先与可信渠道核对，再选择信任保存；指纹变化需要再次确认。取消、保存失败或工作区切换不会放行，不使用忽略证书验证来绕过问题。`20008` 是通用 TLS 握手错误，没有取得证书时也可能是端口或 TLS 配置错误。

可在主机编辑器录入管理员提供的证书 SHA-256。Windows 引擎严格匹配；网关要求支持 `cert-fingerprints`，不会自动接受首次证书。目标使用 NLA 时需提前保存用户名、密码和必要域信息；当前没有登录过程中补填 NLA 凭据的完整对话框。

## 显示、窗口与资源

主机编辑器提供 RDP/VNC 显示选项，包括自动、预设或自定义尺寸。RDP 实时调整依赖目标的显示控制能力；VNC 仅在协商 ExtendedDesktopSize 后尝试改变远端尺寸，否则提供本地适应/实际大小缩放。多显示器、独立窗口和分屏依赖当前平台与引擎能力，不等于每台设备都具备这些能力。

Windows 原生引擎提供文本/文件剪贴板与可用资源重定向的设置，能力不可用时应保持禁用或显示原因。摄像头、麦克风、智能卡、打印机、USB 和物理多显示器仍需要真实硬件验收。应用不安装或替换 USB 驱动，可转交的设备见[本地 USB 与存储热插拔](#usb-devices)。临时访客网关不开放文件、驱动器、打印或录制通道。

远程桌面获得焦点后，按键发往远端；Windows 的 **Ctrl+Alt+Home** 打开本机会话菜单，其他绑定按应用设置处理。

直接连接的 RDP/VNC 会话在主机“剪贴板文本”开启（默认开启）时自动双向同步文本剪贴板；iOS、macOS 与浏览器只自动同步远端到本机。规则与 Android 的限制见 [Text clipboard sharing](#text-clipboard-sharing)。

## Android 直接连接

Android 上 RDP/VNC 使用应用内引擎，可直连或通过所选 SSH 跳板连接，在会话标签和分屏内显示：VNC 由应用内 RFB 实现连接目标地址；RDP 由 APK 内引擎连接。连接使用系统路由和当前 VPN，不绑定特定网络，也不读取进程环境中的 HTTP(S) 代理；VPN 阻断目标时连接照常失败。任何模式（含已登录账户）都不会回退到本机 `127.0.0.1:4822` 或服务端桌面网关。未打包引擎的 APK 中，RDP 明确报告“无法启动 RDP 引擎”。

证书流程与 Windows 相同：首次或变化的证书显示 SHA-256，用户确认保存后按该指纹重连。Android 引擎不读取系统 CA 库，CA 签发证书同样需要确认指纹。引擎包含 RDPDR 磁盘重定向：默认映射本机已挂载的内部存储和 SD 卡/USB 存储卷，可按主机关闭，也可另加文件夹；需要“所有文件访问权限”，未授权时跳过这些存储卷并提示，连接照常进行，详见[存储映射](#storage-mappings-and-direct-touch)。引擎还提供远程音频本机播放、麦克风重定向（OpenSL ES）和摄像头重定向（NDK Camera2 采集，由设备自带的 MediaCodec H.264 编码器编码；无该编码器的设备摄像头不出画面）；音频以 PCM 传输，不启用实验性的 MediaCodec AAC。麦克风需要系统录音权限，摄像头需要相机权限；设备打不开（例如未授权）时引擎记录错误，该方向无声或无画面，会话照常继续。不提供打印机、智能卡重定向，相关选项按引擎能力禁用；USB 设备见[本地 USB 与存储热插拔](#usb-devices)；文本剪贴板与显示调整保留。引擎的 FreeRDP 配置目录位于应用私有目录。WinPR 需要 JavaVM，`MainActivity` 启动时以 `System.loadLibrary` 加载引擎以运行其 `JNI_OnLoad`；未注册 JavaVM 时引擎拒绝创建连接，RDP 报告不可用而不会使应用退出。

Android 运行时权限只在用户发起 RDP 连接（打开连接、重试或“恢复连接”）时、握手之前询问；外部 AI（MCP）发起的连接不会弹出任何权限请求，缺少的权限只会让该次连接跳过相应重定向。映射本机磁盘（或主机含本机文件夹）而尚未授予“所有文件访问权限”时，先在会话标签内显示说明：“允许访问”随后打开系统的所有文件访问设置页（Android 10 及以下为系统权限对话框），“暂不”本次不映射，“此主机不映射磁盘”只关闭本设备上的开关。主机开启麦克风或摄像头且引擎支持该重定向时，以系统对话框请求麦克风（RECORD_AUDIO）或摄像头（CAMERA）权限。同一主机的每项权限在应用进程内只询问一次，重连不会反复打扰；标签不可见时不询问。被拒绝时本次连接去掉该重定向，同步的主机设置保持不变，会话内提示跳过了什么以及在哪里开启。在主机 RDP 选项中打开麦克风或摄像头开关会立即请求对应权限，并在开关下显示“已在本设备上允许”，或提供“允许”/“打开应用设置”（系统不再弹出对话框时）。

引擎构建：`apps/client/native/desktop/android/build_engine.sh` 用 NDK r28+ 及 `deps.lock` 中固定摘要的官方 OpenSSL 3.5.9 与 FreeRDP 3.33.0 源码包，生成每个 ABI 一个自包含 `.so`（依赖静态链接，16 KB 页对齐），并由 `verify_engine.py` 检查导出、依赖（系统库及其每个导入符号在 API 24 即存在，更新版 API 只能经运行时检查的弱引用使用）和对齐。脚本不联网，源码包需预先放入 `--deps` 目录。随后以 `-Patermius.rdpEngineDir=<输出目录>`（可加 `-Patermius.requireRdpEngine=true`）构建 APK，许可证随包放在 `assets/licenses/atermius_rdp/`；用 `integration/native/android_apk_abi_check.py --require-lib libatermius_rdp.so` 核对 APK。

## 会话里的静音与设备

RDP 会话有声音控制时，窗格顶部白色手柄的操作行、移动端的边缘停靠条、独立窗口的标题栏里都有同一个静音按钮：单击静音或恢复，长按或右键调音量；会话菜单（Ctrl+Alt+Home）里也有，静音的标签页带划掉的扬声器标记。菜单里的「设备」列出本次会话共享的磁盘、USB、麦克风、摄像头、智能卡和打印机：运行中能改的立即生效，其余保存到主机，重新连接后生效。

While an RDP session has sound controls, the same mute button is in the pane's handle row, in the edge dock on phones and tablets and in the caption of a detached window: a click mutes, a long press or right click sets the volume; the session menu (Ctrl+Alt+Home) has both, and the tab of a muted session shows a crossed speaker. "Devices" in that menu lists what the session shares: what can change while connected changes at once, the rest is saved to the Host and applies after a reconnect.

## 内置引擎的声音

Windows、Android、macOS、iOS 上直接连接的 RDP 会话由内置引擎播放声音（PCM；Windows 用 waveOut，Android 用 OpenSL ES，macOS 用 AVAudioEngine，iOS 用 RemoteIO）。主机音频设置为「本机播放」时生效。静音和音量是引擎对样本的软件增益，再乘以远程电脑下发的音量，立即生效（已排队的少量声音会先播完），重连后保留，不改动系统音量和音量合成器。音量为 0 时完全无声，声音通道不关闭。

没有声音时界面能区分原因：主机设为远端播放或关闭、这台设备没有输出设备（Windows；插入设备后无需重连即开始播放），或引擎不支持（VNC 直连、旧引擎）。服务器没有打开声音通道（远程电脑的音频服务未启动或组策略禁止音频重定向，Windows Server 默认不启动该服务）时，客户端无法区分，也无法代为开启。

iOS 使用播放类别并允许与其他应用混音：静音开关打开时仍有声音，最后一个会话结束后释放音频会话。macOS/iOS 引擎不提供麦克风重定向。

Direct RDP sessions on Windows, Android, macOS and iOS play sound in the built-in engine (PCM through waveOut, OpenSL ES, AVAudioEngine or RemoteIO) when the Host's audio setting is "play on this device". Mute and volume are a software gain in the engine, multiplied by the volume the remote computer asks for; they act at once (the little already queued still plays), survive a reconnect and leave the system mixer alone. Volume 0 is silent without closing the sound channel. The app can tell that the Host keeps sound remote or off, that a Windows client has no output device (sound starts when one appears, without a reconnect) and that the engine cannot play (direct VNC, an older engine). It cannot tell, or fix, a remote computer that never opens the sound channel: its audio service is not running (the default on Windows Server) or policy forbids audio redirection. iOS uses the playback category and mixes with other apps, so it plays with the silent switch on and releases the audio session when the last session ends. The Apple engines have no microphone redirection.

## 经网关的声音

经 guacd 的 RDP 会话（浏览器、连接来源「服务器」、浏览器经另一台设备、没有内置引擎的 Linux 使用本机 guacd）也有声音。按主机的音频设置：「本机播放」在打开会话的这台设备上出声；「远端播放」让声音留在远程电脑上（guacd `console-audio`）；「关闭」不传。静音和音量只作用于本机播放，立即生效。VNC 会话、临时访客链接和在其他设备上查看的会话没有声音。

guacd 发送 16 位 PCM（通常 44.1 kHz 立体声，经协议编码后约 1.9 Mbit/s），不压缩。经服务器的会话中，服务器用 WebSocket ping 测量排队时间，线路跟不上时只丢弃声音数据，画面和输入优先，之后自动恢复；本机 guacd 走回环，不需要丢弃。客户端最多缓冲约 0.35 秒，落后时丢掉旧声音。浏览器要在页面上点击或按键之后才允许出声，之前的声音直接丢弃。需要服务端公布 `desktop_audio_v1` 能力；旧服务端下没有声音，其他功能不变。

本机输出：浏览器用 Web Audio，Windows 用 waveOut，Android 用 AudioTrack，macOS/iOS 用 AVAudioEngine，Linux 用 `libpulse-simple.so.0`（PulseAudio 或 PipeWire；没有该库时提示无输出设备）。

Sound of RDP sessions that run through guacd (the browser app, the "Server" connection source, a browser through another device, Linux with a local guacd) follows the Host's audio setting: play on this device, leave on the remote computer, or off. VNC sessions, temporary guest links and sessions viewed from another device are silent. It is uncompressed 16-bit PCM, about 1.9 Mbit/s on the wire; on a line that cannot keep up the server drops sound only, so picture and input are not held back. A browser plays nothing until the page has been clicked or a key pressed. It needs a server that advertises `desktop_audio_v1`.

## 网关部署

网关可访问目标登录信息、画面和输入，是受信组件。仅将 guacd 放在受控私有网络，限制目标范围，不向外发布 4822。普通 SSH 字节 Relay 不需要 guacd。

使用[服务端部署指南](install/server.md)组装独立 API/Web；常规远程桌面添加 `compose.desktop.yaml` 并启用 Relay。浏览器经设备连接的桌面桥接另需 `ATERMIUS_REMOTE_ACCESS_SERVER_DESKTOP=true`；开启期间，服务器面向 guacd 的地址加入 Relay 固定的目标地址底线，Relay 和桌面网关都不能连到它（见[服务端部署指南](install/server.md#设备间远程访问)）。临时分享另加 `compose.share.yaml`，参考[分享配置](CLOUD-SHARING.md)。操作时保留原来的 TLS/Web/其他覆盖文件，并在仓库根目录执行 Compose 命令。

Windows 直接 RDP 构建步骤见[桌面版构建指南](install/desktop.md)。使用配套 FreeRDP 源码摘要与许可证，不引用历史测试机器的构建目录，也不单独替换 Dart 程序或 DLL。

### Windows RDP 硬件加速

在「设置 → 工作区」中切换「RDP 硬件加速」。此选项默认开启，仅保存在本机。更改后请完全退出应用（包括托盘）并重新启动。关闭时使用传统图形和 BGRA 图像，忽略下列环境变量。

开启时，Windows 默认使用 `auto`。客户端公告可用的 RDPGFX 10.x 能力（AVC444 和 AVC444v2）和 8.1 AVC420 能力，并通过主 TCP 连接测量网络特征。Media Foundation 优先尝试 D3D11 视频解码。可在启动前用环境变量 `ATERMIUS_RDP_GRAPHICS` 指定 `avc420`、`avc444`、仅 CPU 解码的 `software` 或传统图形模式 `legacy`。

日志 `atermius.rdp.graphics` 记录实际编码、样本计数、D3D11 适配器和初始化失败的调用。只有来自 D3D11 解码目标的样本计入 `hardwareSamples`。D3D11 初始化失败时使用 Media Foundation 软件解码。解码器运行失败时，客户端使用原连接参数尝试一次传统图形重连。

`ATERMIUS_RDP_TEXTURE` 是单独的 Windows 进程选项。`auto` 和 `avc420` 默认使用 `dxva`，其他模式默认关闭。设置为 `off` 可关闭外部纹理。要完全恢复旧路径，请同时设置 `ATERMIUS_RDP_GRAPHICS=legacy` 和 `ATERMIUS_RDP_TEXTURE=off`。

- `upload` 将 FreeRDP 合成后的 BGRA 更新上传至 D3D11，并通过 DXGI 共享纹理交给 Flutter。日志中的 `Texture path=1` 表示 CPU 像素上传，解码路径由样本计数标明。
- `dxva` 按收到的编码选择合成路径。同一适配器上的单个全桌面 AVC420 表面收到完整更新后，可由 D3D11 视频处理器转换 NV12。后续只合成更新矩形，再生成供 Flutter 读取的共享快照，对应 `Texture path=2`。AVC444、AVC444v2、软件解码、混合图形命令、重新映射和尺寸变化走 BGRA 上传，直到重新收到符合条件的 AVC420 完整更新。
- Flutter 同时保留 BGRA 图像供桌面预览、跨窗口和远程镜像使用。DXVA 显示链路使用 GPU 颜色转换和 GPU 快照拷贝，现有 BGRA 镜像仍涉及解码表面读回。读回只覆盖本次命令更新矩形所在的部分，AVC444 和 AVC444v2 读回这些矩形所在的整行。两种纹理选项均未实现整条链路零拷贝。
- 无法创建或发布纹理时，本次连接改用 Flutter 图像，对应 `Texture path=0`。纹理显示沿用桌面视口的等比缩放、实际尺寸和裁剪。

`integration/native/prepare_rdp_benchmark.py` 将 FreeRDP 3.33.0 Sample Server 配成 1920×1080 测试端，构建依赖 libx264 开发包和 `WITH_SERVER=ON`、`WITH_SAMPLE=ON`、`WITH_SERVER_CHANNELS=ON`。在隔离网络中用 `ATERMIUS_RDP_BENCH=1` 启动 Sample Server，并指定测试证书。用 `ATERMIUS_RDP_BENCH=avc420` 可让服务端选择 8.1 AVC420 能力。在 Windows 上运行 `python integration/native/rdp_benchmark.py <engine.dll> <fixture-host> <port> <certificate-sha256>`。它交替执行大窗口移动和全屏刷新，输出协商版本、实际编码、解码样本计数、引擎观测帧率、进程 CPU 占用和从输入到相应帧可读的延迟。延迟的采样终点是原生引擎输出。

在 Windows 构建目录中构建 `atermius_rdp_mf_test` 可验证样本解码、局部更新，以及只读回更新矩形时输出像素与整帧读回一致。在具备 H.264 视频解码能力的机器上，加 `--require-dxva` 运行同一程序可要求测试确实收到硬件解码样本。`integration/native/rdp_shared_texture_test.cpp` 使用 WARP 检查局部更新、跨设备共享、尺寸变化、旧帧寿命和模拟设备丢失，D3D11 fence 等待和事件查询等待各运行一遍。

## 已知边界与验证

RDP 目标的 NLA、域策略、所有键盘布局、资源/剪贴板组合仍需相应环境验证。VNC 支持的传统 RFB 传输不提供端到端加密，未实现所有专有/VeNCrypt 认证；传统剪贴板按 Latin-1 处理，不承诺完整 Unicode 剪贴板，含其他字符的文本不会发送并给出提示。当前源码 CI 的组件/协议检查不等于新的 Windows/macOS/Android/iOS 可视 GUI 验收。

针对性测试入口为 `apps/client/test/desktop_protocol_test.dart`、`desktop_host_editor_test.dart`、剪贴板的 `desktop_clipboard_sync_test.dart`/`desktop_clipboard_session_test.dart`/`desktop_clipboard_view_test.dart`/`local_clipboard_test.dart`、Android 路由的 `android_direct_desktop_test.dart`/`android_desktop_route_test.dart` 及显式启用的网关/Console 验收文件。前后端链路参考[集成说明](INTEGRATION.md)。环境条件不足的跳过不算真实目标通过；物理硬件和当前安装包验收单独记录。

参考：[Guacamole 协议](https://guacamole.apache.org/doc/gug/guacamole-protocol.html)、[RDP 配置](https://guacamole.apache.org/doc/gug/configuring-guacamole.html)、[Flutter Windows 分发](https://docs.flutter.dev/platform-integration/windows/building)。


## Text clipboard sharing

Direct RDP and VNC sessions share text automatically when the Host's **Clipboard text** setting is enabled. Windows uses clipboard change notifications while the desktop has focus; returning to a session also offers the latest local text. Remote text is copied to this device's clipboard, including in detached and monitor windows. Repeated text is not echoed back. RDP supports Unicode; the standard VNC clipboard supports Latin-1 only. Text is limited to 64 KiB in UTF-8. Files remain explicit actions in the session menu; image clipboard formats are not synchronized.

Atermius-copied credentials, recovery codes and tokens are skipped by automatic sharing. The session menu's explicit Paste remains available. Connections opened through MCP do not offer the local clipboard at startup. Gateway sessions keep the manual clipboard actions. On platforms which prompt for unattended clipboard reads, only incoming text is automatic.

直连 RDP/VNC 在主机“剪贴板文字”开启时自动同步文字。Windows 在远程桌面获得焦点时监听剪贴板变更，切回会话时也会同步最新文字；远端复制的文字自动写入本机，独立窗口和多显示器窗口同样适用。RDP 支持中文和 Emoji；标准 VNC 仅支持 Latin-1。文字上限为 UTF-8 64 KiB；文件仍由会话菜单主动发送或保存，图片不自动同步。应用复制的凭据、令牌及恢复码不会自动发送，仍可通过菜单主动粘贴。

## Keyboard, pointer and fullscreen controls

Android 首页及设置页进入全屏后保留导航和 Tools 菜单，始终可以选择退出全屏；选中会话时仍隐藏导航，仅放大当前面板。

Android 设置 → 远程桌面提供两种键盘模式，默认“悬浮叠加（保持分辨率）”：软键盘及特殊键栏覆盖画面，保持原有远端尺寸及本地缩放。选择“跟随键盘调整”则缩小可见区域，并让跟随窗口的会话调整远端分辨率；固定分辨率或服务器决定尺寸的会话仍保留其分辨率。选择仅保存在当前设备，不进入云端 Vault。打开悬浮叠加键盘后，特殊键栏上方会出现四向箭头。横屏空间不足时，箭头显示在特殊键栏右端。按住箭头可上下左右拖动画面，查看键盘遮住的区域，拖动时可以继续输入。收起键盘后画面回到原位。直接触控和鼠标模式都支持此操作。

面板顶部白色小横条可展开全屏/退出全屏、复制、取消分屏和关闭操作。复制只把副本加到标签栏，当前标签（或 Home）保持在前；标签右键菜单（Android 长按标签）会先选中该标签，所以从后台标签的菜单复制时切到前面的是原标签，不是副本。要改为切换到副本，打开 设置 → 工作区 → 标签页 →「复制标签后切换到副本」。在 Windows、macOS、Linux 上，RDP/VNC 的会话菜单（显示器图标）也在这一行里，不再浮在远程画面右上角遮挡内容；Ctrl+Alt+Home 仍可直接打开它。三个远程桌面悬浮按钮作为一个整体拖动：贴左/右边缘时纵向排列，贴上/下边缘时横向排列，键盘弹出后仍位于其上方。鼠标/触控板模式由客户端绘制光标；直连 RDP 接收 FreeRDP 解码及缓存的形状、热点、默认/隐藏状态与位置更新，VNC 使用 RichCursor/PointerPos，光标不烘焙进远端帧缓冲。

SSH/Telnet 的终端菜单和标签右键菜单（Android 长按标签）提供 Disconnect／断开连接。主动断开保留原标签、分屏及终端记录，并暂停自动重连；点击“恢复连接”后重新建立连接并恢复后续自动重连。组合标签只断开当前选中的面板。关闭标签仍通过原关闭入口执行。断开时也会取消尚未完成的连接，延迟返回的旧连接不能重新接管面板。

Android 的键盘、触摸/鼠标切换和三点参数菜单位于同一个贴边悬浮按钮组，可共同拖动。常规手机及左右分屏内横向并排，极窄面板改为纵向排列。Android 全屏会隐藏应用标签栏和状态栏，将当前面板铺满内容区；退出按钮或系统返回恢复原有分屏和会话。组合标签也可以拖动其中当前选中的会话，以重新排列分屏；连接与终端记录不会复制或重建。

账户与本地配置下的 SSH、Telnet、RDP、VNC 会话断开后可点击“恢复连接”。SSH/Telnet 已建立的会话中断后自动重连：默认每 5 秒尝试一次，最多持续 1 分钟，“连接已中断”卡片上显示距离放弃重连的倒计时和下一次尝试的时间；到达时限后停止自动重连并提示未能自动恢复连接，仍可点击“恢复连接”手动重连（若再次失败，重新开始一轮自动重连）或直接关闭标签。是否自动重连、重连间隔（2–60 秒）和重连时限（30 秒至 10 分钟，或不限时）在设置 → 连接 的“自动重连”中调整，仅保存在当前设备，修改对正在重连的会话同样生效。RDP/VNC 不自动重连，只能手动恢复。Android 上为自动重连保留的后台保活不会超过重连时限。首次连接失败由用户手动重试，主机密钥拒绝停止自动弹窗重试。恢复连接使用最新保存的主机设置（例如 RDP 磁盘映射），保留原标签、分屏位置及终端记录，不重放先前输入。关闭标签、锁定配置、切换账户或 Vault 后，旧作用域不能继续重连；主机密钥和 RDP 证书仍执行原有验证流程。

On Android, RDP and VNC show a dock on the edge of each pane. The keyboard button opens the system keyboard together with a special-key bar. Ctrl/Alt/Shift/Win apply to the next key after a single tap; double-tap to lock, then tap again to release. The first button of the special-key bar switches how the system keyboard types. Input method mode (the default) lets the keyboard compose any language, including Chinese, Japanese and Korean: the text being composed is shown in a small bubble above the key bar and is sent when the keyboard commits it, so with word suggestions a Latin word is sent once it is finished. Direct key mode sends every key at once and offers only the Latin keyboard; use it for passwords, commands and games. The choice applies immediately, also while the keyboard is open, and is kept until the app is closed. With Ctrl/Alt/Shift/Win active, a typed key is sent at once in either mode so shortcuts work. The button next to the keyboard button switches between direct touch and a relative mouse touchpad. In touchpad mode, tap clicks at the cursor, slide moves it, two fingers scroll or right-click, and a second tap held down drags. The dock can move vertically or to the opposite edge and stays inside the resized pane above the keyboard.

Android 上，特殊键栏的第一个按钮用于切换系统键盘的输入方式。输入法模式（默认）支持中文、日文、韩文等各种语言：正在组字的内容显示在特殊键栏上方的小气泡里，输入法上屏后才发送到远程电脑，因此开启联想时英文单词要在完成后才发送。直接按键模式下每个按键立即发送，键盘只提供英文布局，适合输入密码、命令和玩游戏。切换立即生效（键盘打开时也可切换），并保持到应用关闭。Ctrl/Alt/Shift/Win 生效时，两种模式下按下的键都会立即发送，以便使用快捷键。

The navigation bar's Tools menu and the remote desktop session menu provide Enter fullscreen / Exit fullscreen. On Windows, macOS and Linux a pane shows that session menu (monitor icon) among the actions of its white top handle, so nothing floats over the remote screen; Ctrl+Alt+Home still opens it from the keyboard. Windows covers the current monitor and restores its saved placement; macOS uses native fullscreen Spaces; Android hides system bars through its own-window insets controller; iOS uses supported manual overlays. Web uses the browser fullscreen API and follows browser exit events. An unavailable platform operation keeps the normal window and reports the failure. System-owned window captions may remain visible in Android desktop windowing mode.

On Android/iOS, pull a tab down to lift it from a scrolling strip, then drag to a highlighted pane edge. A diagonal pull is accepted while a horizontal swipe still scrolls tabs. A drop in the centre leaves the layout intact; a small amount of corner jitter keeps the highlighted direction. Stationary long-press still opens the tab/group context menu.

VNC IME text retains legacy Latin-1 keysyms where available, and uses Unicode keysyms for additional characters, as required for maximum compatibility by [RFC 6143 §7.5.4](https://www.rfc-editor.org/rfc/rfc6143.html#section-7.5.4). RDP uses Unicode text events when no soft modifier is active.

On Windows, the local input method is switched off while an RDP or VNC desktop has the keyboard focus, so every key reaches the remote computer and its own input method composes the text (as in the Windows Remote Desktop client). SSH and Telnet terminals, and every text field, keep the local input method; it is back as soon as one of them takes the focus.

Windows 上，RDP 或 VNC 桌面获得键盘焦点时会关闭本机输入法，按键原样送到远程电脑，由远程电脑自己的输入法组字（与 Windows 自带的远程桌面一致）。SSH、Telnet 终端和所有文本框仍使用本机输入法，焦点回到它们时立即恢复。

Minimizing the window never changes the remote resolution: a session that follows the window size keeps the size it had, and asks for a new one only when the restored window really has a different size.

最小化窗口不会改变远程分辨率：跟随窗口大小的会话保持原有尺寸，只有窗口恢复后大小确实变了才会重新调整。

On Windows, macOS, Linux, iPadOS and the web, touchpad gestures over an RDP or VNC desktop are sent to the remote computer, in tabs, split panes, detached windows and monitor windows alike. Sliding two fingers scrolls vertically and horizontally by as much as the fingers moved, in the direction set on this computer, and a pinch zooms the way Windows reports a touchpad pinch to applications: Ctrl held with the wheel, so browsers and Office zoom. A gesture is either a scroll or a pinch for its whole length, and the Ctrl of a pinch is released when the gesture ends or the desktop loses the focus. Mouse wheels turn by the amount the device reports instead of one notch per event, and tilt or horizontal wheels scroll sideways. Direct RDP forwards fractions of a notch; VNC, gateway sessions and an RDP engine from an older installation scroll once per full notch, and gateway sessions and such an older engine have no horizontal scrolling. Moving the pointer, tapping and the two-finger tap arrive as mouse input as before. On Android and iOS, scrolling with fingers on the screen still uses the touch controls.

Three- and four-finger gestures normally stay with this computer: Windows performs them itself and an application cannot take them away. On Windows with a precision touchpad, Atermius sends a gesture to the remote computer instead when this computer is set to do nothing with it: in Windows Settings > Bluetooth & devices > Touchpad, set "Three-finger gestures" and "Four-finger gestures" (swipes) and their taps to "Nothing". While an RDP or VNC desktop has the keyboard focus and the pointer is over it, the gestures then become the shortcuts they stand for on Windows: three or four fingers up open Task view (Win+Tab) and down show the desktop (Win+D); three fingers left or right switch apps (Alt stays held while the fingers are down, and moving further steps through the switcher with Tab or Shift+Tab); four fingers left or right switch virtual desktops (Ctrl+Win+Right or Left, the desktops follow the fingers); a three-finger tap opens search (Win+S) and a four-finger tap the notification or quick settings panel (Win+A). A gesture whose local setting is anything else is left to this computer, so nothing happens twice. This does not depend on the "Full keyboard mapping" setting. macOS and Linux keep these gestures to themselves.

在 Windows、macOS、Linux、iPadOS 和网页版上，触控板手势会发送到 RDP 或 VNC 远程电脑，标签、分屏、独立窗口和按显示器拆分的窗口都一样。双指滑动可上下、左右滚动，滚动量跟随手指移动的距离，方向沿用本机的设置；双指捏合按 Windows 向应用程序报告触控板捏合的方式缩放：按住 Ctrl 加滚轮，因此浏览器和 Office 都能缩放。一次手势从头到尾要么是滚动、要么是捏合；捏合时按下的 Ctrl 在手势结束或桌面失去焦点时松开。鼠标滚轮按设备报告的幅度滚动，不再每次固定一格，倾斜滚轮或横向滚轮可左右滚动。直连 RDP 能发送不足一格的滚动量；VNC、网关会话以及旧安装留下的 RDP 引擎每满一格滚动一次，其中网关会话和旧引擎不支持横向滚动。移动指针、轻点和双指轻点仍按鼠标输入处理。在 Android 和 iOS 上，直接用手指触屏时仍使用触控滚动。

三指、四指手势默认由本机系统处理：Windows 自己执行这些手势，应用程序无法把它们拿走。在带精确式触控板的 Windows 上，只要本机被设置成不处理某个手势，Atermius 就把它发给远程电脑：在 Windows 设置 > 蓝牙和其他设备 > 触摸板里，把「三指手势」「四指手势」的轻扫和点击都设为「无」。之后当 RDP 或 VNC 桌面拥有键盘焦点且指针在其上方时，这些手势会变成它们在 Windows 上对应的快捷键：三指或四指上滑打开任务视图（Win+Tab），下滑显示桌面（Win+D）；三指左右滑动切换应用（手指按住期间保持 Alt，继续滑动用 Tab 或 Shift+Tab 在切换器里前进后退）；四指左右滑动切换虚拟桌面（Ctrl+Win+右/左，桌面跟随手指方向）；三指点击打开搜索（Win+S），四指点击打开通知或快速设置面板（Win+A）。本机设置为其他动作的手势仍留给本机，不会两边同时触发。这与「键盘全面映射」设置无关。macOS 和 Linux 上这些手势仍由系统处理。

## Storage mappings and direct touch

On Windows and Android, RDP maps this device's local disks by default. Each Host has a switch to turn this off. The switch is stored only on this device and is not synchronized with the Host, so a choice made on one device never exposes another device's disks. The file is kept out of Android Auto Backup and device transfer, and on Windows it lives under Local AppData rather than the roaming profile. The switch fails closed: a choice that could not be saved stays in force in that window and is written again later, and the editor says so. If the stored choices exist but cannot be read, no local disks are mapped until they can be, with a notice. At connect time the app lists the volumes present at that moment and sends each one as an explicit mapping. The engine never enables FreeRDP's all-drives or home-drive redirection. A disk inserted while connected is added to the running session, and removed again when it is pulled.

- Windows: fixed, removable, optical and RAM disks that are ready. Network drives are excluded. Each drive is named by its letter and appears on the server as `\\tsclient\C`.
- Android: mounted internal storage and SD card/USB volumes. They require the system All files access permission. When the user starts a connection (open, Retry or Restore connection) without it, the session tab first explains why: Allow access then opens the system All files access page (the runtime permission dialog on Android 10 and earlier), Not now connects without local storage, and Don't map disks for this host turns this device's switch off. This is asked at most once per Host while the app runs, never for a hidden tab and never for a connection an external AI (MCP) starts, also when you trust its certificate. Without access the volumes are skipped with a notice and the connection proceeds.

A volume that is missing at connect time, such as a removed USB drive or a card reader without media, is skipped with a notice and does not stop the connection. Add disk and Add folder in RDP options still add explicit mappings to a Host. On Android, adding one first opens the system All files access setting, because the native RDP drive channel needs live filesystem access rather than a copied document URI. Explicitly added folders that are missing or synchronized from another operating system are reported before connecting. On Android, a Host folder is skipped with a notice while All files access is off, and the connection proceeds without it. A Host stores at most 8 folders, which keeps it readable by earlier versions that share the synchronized settings; a connection carries at most 32 mappings, Host folders and local disks together. A new mapping's path is limited to 259 UTF-8 bytes because FreeRDP's drive channel truncates longer paths; a longer path saved by an earlier version keeps the Host's settings readable and is skipped with a notice when connecting. On Windows the app turns off the system "There is no disk in the drive" dialog for its process, so a card reader or optical drive whose media is removed during a session only fails the remote file operation. Restore connection reconnects with the latest saved Host settings. With the built-in engine on Windows and Android, the local-disk switch and single disks or folders can also be changed from **Devices** in the running session; changes to the folders saved on the Host apply on the next reconnect. A disk with open files that is pulled only makes the remote file operation fail; the session continues. Windows compares the drive list every few seconds while disks are mapped, Android follows the system's mount and unmount broadcasts.

On iPhone and iPad, use **Add disk** to map the Atermius folder or **Add folder** to select a subfolder in **Files → On My iPhone/iPad → Atermius**. Remote clipboard files can be saved in the same location. iCloud Drive and third-party Files locations require coordinated access through iOS APIs. [Apple directory access](https://developer.apple.com/documentation/uikit/providing-access-to-directories)

在 iPhone 和 iPad 上，可用「添加磁盘」映射 Atermius 文件夹，或用「添加文件夹」在「文件 → 我的 iPhone/iPad → Atermius」中选择子文件夹。远程剪贴板文件也可保存到这里。iCloud Drive 和第三方 Files 位置需要通过 iOS API 协调访问。[Apple 目录访问说明](https://developer.apple.com/documentation/uikit/providing-access-to-directories)

On Android the microphone and camera need the RECORD_AUDIO and CAMERA runtime permissions, and they are requested only where the RDP engine can redirect that device. Turning a Host's Microphone or Cameras switch on in RDP options asks right away; the switch then shows "Allowed on this device", or Allow or Open app settings when Android no longer shows its dialog. When the user starts a connection whose Host has either switch on and the permission is missing, Android's dialog appears before the handshake, with the same once-per-Host, visible-tab and no-MCP rules as storage. A refused device is left out of that connection only: the synchronized Host setting stays on, because another device may allow it, and the session names what was skipped and where to allow it. The manifest declares the microphone and camera as optional hardware, so devices without them can still install the app.

The Android native engine includes RDPDR drive redirection, RDPEI native touch, audio playback and microphone redirection (OpenSL ES) and camera redirection (NDK Camera2, encoded to H.264 by the device's MediaCodec encoder). The microphone and camera need the system microphone and camera permissions; a device that cannot be opened is logged and the session continues without it. When the server negotiates RDPEI, direct touch forwards separate contact IDs, movement, release and cancellation; changing panes, input modes or app focus releases the contacts. Servers without RDPEI use pointer fallback. Standard VNC has no native Windows touch channel: direct mode provides tap, drag, long-press right-click and two-finger natural scrolling; relative touchpad mode remains available.

Android file lists open a regular file with one tap through the system Open with chooser. The selected application receives a private, writable content URI for that file only. Local changes remain pending in the file manager footer until Upload is selected; remote conflicts still require confirmation. Long-press retains the file operations menu.

SSH/Telnet's Android keybar includes Shift alongside Ctrl and Alt: tap for the next key, double-tap to lock, tap again or Reset to release. The default terminal palette uses brighter, more saturated text; saved custom palettes and presets keep their colors.

Connection attempts open their tab before asynchronous credential lookup and network setup. The tab reports actual stages and provides Stop loading, Retry and Close. Retry uses the current saved settings in the same tab; late results from cancelled attempts cannot take over. An established session that later drops continues to use the existing reconnect controls.

Windows precision-touchpad reports are assembled by scan time, including one- and two-contact hybrid reports. Report IDs, physical axis dimensions and contact confidence are checked; palm input, unplugging a device, changing panes and losing focus cancel the gesture and release its remote modifiers. Missing final reports have a timeout. Unsupported touchpads retain their ordinary mouse, wheel and pinch behavior. Three- and four-finger forwarding still requires the corresponding Windows setting to be **Nothing**.

SSH connections resend the terminal's measured columns and rows whenever a new SSH transport attaches, in both local and account workspaces. This includes manual restore and automatic reconnect when the window did not resize; the remote PTY follows the same grid as a fresh connection.

## <a id="usb-devices"></a>Local USB devices and storage hot-plug

USB sticks and SD cards are shared as disks (above): they appear under `\\tsclient` shortly after being plugged in and disappear after being pulled, without reconnecting. They are not offered as USB devices.

Other USB devices are redirected by the built-in engine on Windows and Android (MS-RDPEUSB, libusb). Choose them in the Host's RDP options or under **Devices** in the running session; a chosen device is handed over after connecting and whenever it is plugged in again. The server must allow RemoteFX USB / Plug and Play device redirection by policy.

- Windows: devices already bound to the WinUSB driver, or any device when the UsbDk driver has been installed by the user. Atermius installs and replaces no driver, so a device that uses a system driver (most printers, webcams, sound cards, dongles) is listed with that reason.
- Android: any device Android lets the app open; Android asks for permission for each one.
- Not redirected on either: hubs, and keyboards or mice (they stay with this computer). Devices with isochronous transfers (webcams, sound cards) are unreliable over USB redirection; use the camera and audio switches instead.
- macOS, Linux, iOS, browser and gateway sessions have no USB redirection.

Real devices have not been accepted yet: treat each kind of device as unverified until tried with your server.

## 本地 USB 与存储热插拔

U 盘和 SD 卡按磁盘共享（见上文）：插入后很快出现在 `\\tsclient` 下，拔出后消失，无需重新连接；它们不作为 USB 设备提供。

其他 USB 设备由 Windows 和 Android 上的内置引擎重定向（MS-RDPEUSB、libusb）。在主机的 RDP 选项里，或在运行中会话的「设备」里选择；选中的设备在连接后交给远程电脑，以后每次插上都会自动交过去。服务端策略需允许 RemoteFX USB／即插即用设备重定向。

- Windows：已绑定 WinUSB 驱动的设备；用户自行装过 UsbDk 驱动时为任意设备。应用不安装、不替换驱动，因此正被系统驱动使用的设备（多数打印机、摄像头、声卡、加密狗）会列出并注明原因。
- Android：系统允许应用打开的设备；每个设备由 Android 询问权限。
- 两端都不重定向集线器，以及键盘、鼠标（留给本机）。摄像头、声卡这类等时传输设备经 USB 重定向不稳定，请改用摄像头和音频开关。
- macOS、Linux、iOS、浏览器和网关会话没有 USB 重定向。

尚未用实体设备验收：每类设备在你的服务器上实际试过之前都应视为未验证。

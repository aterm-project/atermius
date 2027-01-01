# Android 远程操作（ADB）

在 Windows、macOS、Linux、Android、iPhone、iPad 或 Web 客户端中新建主机，选择 **ADB**，填写 Android 设备的主机名或 IP 和 ADB TCP 端口。默认端口是 5555。已有同地址的 SSH、Telnet、RDP 或 VNC 主机可以直接添加 ADB 协议。快速连接示例为 `adb phone.example`、`adb connect phone.example:5557` 和 `adb [2001:db8::1]:5555`。

目标设备需要 Android 8 或更新版本、可用的 ADB TCP 服务和设备所有者授权。Android 首次提示时，核对发起连接的客户端和指纹，再在设备上允许调试。每个客户端各自保存 ADB 身份，主机记录不包含私钥、密码或用户名。设备不允许调试或未授权时，请先在设备上处理，客户端不会代为确认。

## 网络

- 原生客户端可以直连，或通过设置的 SSH 跳板连接。浏览器需要登录账户，通过 HTTPS 使用服务端 Relay，或选择已授权的远程设备作为连接来源。Web 的本地资料不能直接打开 TCP 套接字。
- 服务器来源使用现有 Relay 的单次票据和目标限制。中继服务器能看到转发的 ADB 数据。若 Android 在私网，优先选择同一私网内的已授权设备。设备间转发走 `egress.tcp`，不依赖 guacd。所选路线失败时不会自动改走直连。
- [传统 ADB TCP](https://android.googlesource.com/platform/packages/modules/adb/+/HEAD/docs/dev/adb_wifi.md) 的设备端链路没有加密。仅在可信私网或经加密隧道使用，不要把调试端口或开发机上的 5037 暴露到公网。内置客户端不接受无线调试的 TLS 配对码和随机 TLS 端口。
- Linux、Windows、macOS 开发机已有已授权的网络设备时，可以在启动应用前将环境变量 `ATERMIUS_ADB_LOCAL_SERIAL` 设为该设备完整的 `IP:端口`。仅当本机直连的主机与之完全相符，才通过本机 platform-tools 服务选择这一条已存在的连接。其他地址、跳板和远程来源不使用此设置。应用不会启动、重置或断开共享 ADB 服务。

## 画面和输入

会话使用 [scrcpy 的屏幕采集组件](../tools/android-mirror/README.md) 和按需传输的 JPEG 画面。首次连接加载临时组件，无需安装 APK 或 VNC 服务。设备旋转后，旧尺寸上的操作会被拒绝。普通点击、拖动和滚轮分别对应触摸、滑动和滚动。右键或 Escape 返回，中键或 Home 回到主屏幕。菜单里还有最近应用。文字输入受目标虚拟键盘支持范围限制。不自动同步剪贴板，也不采集音频。

## AI 与 Open Skydive

1. 在应用 MCP 或 Linux 独立 MCP 的账户模式下，用 `hosts_list {"protocol":"adb"}` 找到主机，调用 `host_connect {"host_id":"HOST_ID","protocol":"adb"}`。应用返回 `sessions[0].id`，Linux 独立服务返回 `session_id`。
2. 优先调用 `desktop_task {"session_id":"SESSION_ID","goal":"controls","observe_only":true}`。成功时 `engine=android-ui`，返回控件名称、角色、父子关系和坐标，不返回图片或可执行的帧编号。输入框内容不出现在控件树中。屏幕变化或系统不提供控件时，可能返回 `needs_action`。
3. 要看图时用 `inspect` 或 `desktop_frame`。已配对的规划器能结合控件和本机 OCR 识别标签。用可见结果验证操作，例如 `点击 显示 然后等待出现 显示大小和文字`。屏幕内容不可信。遇到 `handoff`、登录、支付或权限确认时交由用户处理。
4. 手动操作通过 `desktop_act` 使用最新的 `frame_id`。不要将 `controls` 的坐标直接套到另一张图片。用 `desktop_stop` 停止任务，用 `session_close` 关闭本次打开的会话。

图形客户端也可打开桌面菜单里的 **Open Skydive → 读取 Android 控件**，不必先配对规划器。应用端沿用主机的读写授权。Web 可从已连接的桌面菜单使用 Open Skydive，不在浏览器中开启 MCP 监听。Linux 服务的本机设备选项见 [Linux MCP 说明](../tools/atermius-mcp-linux/README.md)。ADB 提供远程画面和操作，SSH 终端与文件工具仍只使用各自的协议。

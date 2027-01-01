# Features and platform boundaries / 功能与平台边界

[English first use](GETTING_STARTED.en.md) · [中文上手](GETTING_STARTED.md)

| Workflow / 功能 | Native clients / 原生客户端 | Browser / 浏览器 |
| --- | --- | --- |
| SSH + SFTP/SCP | Direct SSH; OS/network permissions apply / 直接连接 | Server Sync for supported SSH hosts when enabled, Relay for regular SSH/SFTP, or a selected device / 支持的 SSH 主机可用 Server Sync，常规 SSH/SFTP 走 Relay，也可指定设备 |
| Local encrypted profile / 加密本地资料 | Device-local persistence / 设备端保存 | Browser-origin storage; no direct OS TCP / 站点存储，无直接系统 TCP |
| Encrypted sync / 加密同步 | Optional self-hosted account / 可选自托管账户 | Same Vault/device protocol / 同一 Vault 与设备协议 |
| Local shell / 本机终端 | Windows, Linux and macOS; installed shell required / 桌面端，需已安装 Shell | Unavailable / 不支持 |
| Serial Console / 串口 Console | Windows COM ports, macOS `/dev/cu.*` and Linux `/dev/tty{S,USB,ACM,AMA}*` and `/dev/serial/by-id/*`; Android with a USB-to-serial adapter on USB OTG (CDC-ACM, FTDI, CP210x, CH34x, PL2303) / Windows COM、macOS `/dev/cu.*`、Linux `/dev/tty{S,USB,ACM,AMA}*` 与 `/dev/serial/by-id/*`；Android 经 OTG 连接 USB 转串口适配器 | Unavailable locally; on another device when allowed there / 本地不支持；经其他设备且已获允许时可用 |
| SSH forwarding / SSH 转发 | Native socket runtime; remote SSH policy also applies / 系统套接字与 SSH 服务端策略约束 | Rules can be represented; no OS TCP listener / 不创建系统 TCP 监听 |
| Native RDP / 原生 RDP | Windows with matching bundled FreeRDP engine; Android with the engine packaged in the APK (folders, audio, microphone, camera); macOS/iOS engine builds are in their [install guides](INSTALLATION.en.md); the engines play sound ([details](REMOTE-DESKTOP.md)) / Windows 需配套引擎，Android 使用 APK 内引擎（文件夹、音频、麦克风、摄像头），macOS/iOS 见[安装指南](INSTALLATION.md)；内置引擎带声音 | Uses the optional server gateway, with sound ([details](REMOTE-DESKTOP.md)) / 使用可选服务端网关，带声音 |
| [Android over ADB](ADB.md) / Android 投屏与操作 | Windows, Linux, macOS, iOS, Android and Linux account MCP / 原生客户端及无界面 Linux | Signed-in Relay or authorized remote device / 登录后经中继或远程设备 |
| RDP/VNC display / 远程桌面画面 | Available transport depends on platform/build / 依平台与构建能力 | guacd, target policy and account prerequisites apply / 需网关、目标策略与账户 |
| Split panes and saved sets / 分屏与窗口组合 | Workspace support; OS windows on desktop / 工作区支持，系统窗口限桌面 | Browser workspace panes / 浏览器工作区面板 |
| Organizations and member Host sharing / 组织与成员分享 | Requires server capabilities / 需服务端能力 | Requires server capabilities / 需服务端能力 |
| Temporary guest SSH/RDP / 临时访客访问 | Open its URL in a supported browser / 在支持的浏览器打开链接 | Separate account-free trusted-gateway flow / 独立免账户受信网关流程 |
| [Remote access between your devices](REMOTE-ACCESS.md) / [设备间远程访问](REMOTE-ACCESS.zh-CN.md) | Requester everywhere; target on Windows, Linux and macOS, on Android while running, on iOS only in the foreground; needs the server's `remote_access` / 处处可作请求方；Windows、Linux、macOS 可作目标设备，Android 需在运行，iOS 仅前台；需服务端 `remote_access` 能力 | Requester only, limited unless allowed on the target / 只能作请求方，未经目标设备允许时为受限权限 |
| Background and start at login / 后台运行与开机启动 | Windows, Linux, macOS and Android, in Settings › Remote access & security › Startup (Settings › Background & startup in a local-only profile) / Windows、Linux、macOS、Android，位于 设置 › 远程访问与安全 › 启动（仅本地配置为 设置 › 后台与启动） | Unavailable / 不支持 |
| External MCP / 外部 MCP | Opt-in listener on desktop, Android and iOS. iOS revokes the token on backgrounding. / 桌面、Android 和 iOS 可显式启用监听。iOS 进入后台时撤销令牌。 | No OS listener / 不监听系统端口 |
| Headless Linux MCP / 无界面 Linux MCP | `atermius-mcp-linux` (amd64, arm64): SSH and SFTP tools, and, signed in to an account, editing of saved hosts, groups, credentials, snippets and trusted host keys with a recycle bin. See [MCP](MCP.md). / `atermius-mcp-linux`（amd64、arm64）：SSH 和 SFTP 工具；登录账户后可增删改保存的主机、分组、凭据、脚本片段和受信任的主机公钥，删除进回收站。见 [MCP](MCP.md)。 | Not available / 不提供 |


## Working offline / 离线使用

After an online unlock, a device that remembers the unlock can reopen the **server workspace** from its encrypted cache when the server is unreachable. You can switch between cached Vaults, use saved hosts, groups, credentials and snippets, and queue edits in writable Vaults. Atermius retries in the background. After it verifies the account and device again, pending changes upload through automatic sync or **Sync now**. Server Relay, shared sessions and account management need a live server.

Locking the workspace or signing out disables cached access. If only an older host directory is available, you can still search it and copy addresses while reconnecting. A browser needs HTTPS and a previously downloaded, verified app bundle to start without a network. Local profiles remain separate and are opened only by an explicit workspace choice.

联网解锁一次后，保留自动解锁记录的设备在启动时连不上服务器，会从加密缓存打开原来的**在线工作区**。可以切换已缓存的保险库，使用主机、分组、凭据和片段。可写保险库的修改会保存在待同步队列中。客户端会在后台重连，重新验证账号和设备后，通过自动同步或“立即同步”上传修改。服务器中继、共享会话和账号管理仍需连接服务器。

锁定工作区或退出登录后，无法再从缓存打开工作区。若设备只有旧版主机目录，仍可在等待重连时搜索主机和复制地址。浏览器离线启动需要通过 HTTPS 访问过本站并已下载、校验完整的应用资源。本地工作区独立保存，断网不会触发切换。

## Offline SSH trust / 离线 SSH 信任

SSH host-key decisions use the unlocked device's authenticated local Vault. An unavailable or older sync server does not block an existing trusted key or a newly confirmed key: approvals are saved encrypted locally, take effect immediately, and synchronize when available. A key that differs from the trusted one is shown next to it with the question whether to trust the new fingerprint; it replaces the old one only when you agree, and declining ends the connection. An RSA key is the same key whichever signature algorithm (`ssh-rsa`, `rsa-sha2-256`, `rsa-sha2-512`) it was saved under. Local revocations, unreadable records and account/Vault boundaries are still checked. Offline devices learn other devices' trust changes on their next successful sync. Native direct connections can operate without the cloud; browser connections still need their server Relay for the SSH transport.

SSH 主机密钥使用当前设备已解锁、通过完整性验证的本地 Vault 判断信任。同步服务器不可用或版本较旧时，已信任的密钥和新确认的密钥都可立即用于连接；批准记录加密保存在本地，同步可用时再上传。密钥与已信任的不同时，会并排显示新旧指纹并询问是否信任新指纹：同意后才替换旧密钥，拒绝则结束连接。同一把 RSA 密钥无论以哪种签名算法名（`ssh-rsa`、`rsa-sha2-256`、`rsa-sha2-512`）保存，都视为同一把。本地撤销、无法验证的记录及账户/Vault 边界仍会检查；其他设备的信任变化在下一次成功同步后生效。原生客户端的直接连接不依赖云端，浏览器的 SSH 传输仍需要服务端 Relay。

## Files / 文件

The file context menu includes **File permissions**, with owner/group/other read, write and execute controls and an octal mode field. Copy, cut and dropped uploads offer **Replace**, **Keep both**, **Skip** or **Cancel** on a name collision. Replacement completes the new data before publishing it; replacing a folder replaces its whole contents. Transfers run in the file tab's activity bar so browsing, selection, tabs and other panes remain usable.

Cross-host copies let you choose this device as a relay or direct SSH from the source host. Direct mode requires the source to reach and authenticate to the destination, checks the destination's verified host key, and stops on failure instead of silently relaying file data locally. Same-host copies prefer a server-side copy. Local SFTP streaming pipelines up to 64 requests of 32 KiB per direction with backpressure.

文件右键菜单提供「**文件权限**」，可勾选所有者、用户组及其他用户的读写执行权限，也可输入八进制权限。复制、剪切和拖入上传遇到同名时，可选择「**覆盖**」「**保留两者**」「**跳过**」或取消；新数据完成后才替换目标，覆盖文件夹会替换其中全部内容。传输在标签底部显示进度和取消，浏览目录、选择文件、切换标签及操作其他窗格不再被传输锁住。

跨主机复制可选择本机中转或由源主机发起 SSH 直传。直传要求源主机能连接并通过目标主机认证，同时校验目标已验证的主机密钥；失败时停止，不再自动转为本机传输。同主机复制优先在远端执行。本机 SFTP 流式传输采用每方向最多 64 个、每个 32 KiB 的并发请求，并保留背压限制。

**Home → Files** lists the saved SSH hosts with the same search, sort and cards as Hosts. Click a host, then choose **SFTP** or **SCP**. Files reuses a connected session for that host or starts an SSH connection. Session and host menus open the same file tabs. SCP can transfer a file by path even when the host does not provide the SFTP directory listing.

In a file tab, a single click or tap selects an entry and a double click or double tap opens it, on every platform: a folder is entered, a file opens in its external app (in the browser, text files open in the editor and other files download). Enter opens the selection, Backspace or Alt+Up goes to the parent folder. The search button (Ctrl+F, ⌘F on macOS) filters the current folder by name; Esc closes it. On Windows, macOS, Linux and in the browser, files dropped from other applications upload into the folder row under the pointer, or into the folder shown anywhere else in the list; dropping on the Up button uploads into the parent. Holding a drag over a folder for a second opens it; what is then under the pointer in the opened folder is the target (hold over a subfolder to open that too). On Windows, macOS and Linux an entry dragged past the window edge becomes a file drag to other applications. On Android and iOS, touch and hold an entry, then move the finger to drag it into another app (releasing without moving opens the entry menu); a folder arrives as a zip on Android, and on iOS in apps that take no folders. The entry is downloaded through the tab's own SFTP or SCP connection only when the receiving app asks for it, with progress and Cancel in the tab's activity bar.

**首页 → 文件**列出已保存的 SSH 主机，搜索、排序和卡片与「主机」页相同。点选主机后选择 **SFTP** 或 **SCP**。已有连接时复用该主机的会话，首次连接会进行 SSH 认证。主机和会话菜单可直接打开同一个文件标签。主机未启用 SFTP 目录浏览时，仍可在 SCP 标签的文件操作菜单中按路径上传或下载。

文件标签里，各平台一律单击（轻点）选中、双击（双击轻点）打开：文件夹进入，文件用外部应用打开（浏览器中文本文件在编辑器打开，其他文件下载）。Enter 打开选中项，Backspace 或 Alt+↑ 返回上级。搜索按钮（Ctrl+F，macOS 为 ⌘F）按名称筛选当前文件夹，Esc 关闭。在 Windows、macOS、Linux 和浏览器中，从其他应用拖入的文件上传到鼠标所指的文件夹行，落在列表其他位置则上传到当前文件夹；落在「向上」按钮上传到上级目录。拖动时在文件夹上停留一秒会打开它，之后的目标是打开后鼠标所指的位置（停在子文件夹上会继续打开）。在 Windows、macOS 和 Linux 上，把条目拖出窗口边缘即成为拖给其他应用的文件。在 Android 和 iOS 上，按住条目后移动手指即可拖进其他应用（不移动就松手则打开条目菜单）；文件夹在 Android 上以 zip 交付，在 iOS 上对不接收文件夹的应用以 zip 交付。接收方需要时才通过该标签自己的 SFTP 或 SCP 连接下载，进度和取消在标签底部的活动栏。

## Server Sync SSH / 服务端同步 SSH

Enable `ATERMIUS_CLOUD_SSH_ENABLED=true` with `ATERMIUS_PUBLIC_ORIGIN` on a SQLite server. Web connections to supported SSH hosts use Server Sync. In the native clients each host's **Connection source** in **Edit** decides: **Server** uses Server Sync, **Local** connects from this device, and a host without a choice follows **Settings → Workspace → Use Server Sync by default** (shown as *Server (default)* or *Local (default)*). The source can also name another of your devices ([remote access](REMOTE-ACCESS.md)). The question asked at the first connection is gone. Before this device first sends a host's login to Server Sync it asks once to confirm (saving Server in this device's editor counts, and hosts already set to the cloud before the upgrade are confirmed), because a synced change from another device could have switched the host to Server; MCP-started connections to an unconfirmed host fail instead. **Connect via cloud** in the host menus stays as an explicit one-off. Windows and devices in the same account and Vault attach to one live SSH session. Browser reload restores the retained session ID and current screen. Cloud connections have a cloud badge at the bottom right of the host icon. Running cloud hosts appear first in the ordinary Home list with a tinted background; opening one rejoins its window or offers a chooser for multiple windows. Hosts with an open tab on another of your devices that has Remote session sync on are listed the same way; opening one attaches to that tab, and the chooser lists Server Sync windows and device tabs together, with **New connection** ([Remote access](REMOTE-ACCESS.md)). Devices signed into the same account and Vault can reopen the live terminal. Cloud SSH supports password and private-key login and uses the existing SSH host-key approval. Jump hosts, SSH certificates, interactive MFA, port forwarding and SFTP are outside the scope of cloud SSH windows.

SQLite 服务端配置 `ATERMIUS_CLOUD_SSH_ENABLED=true` 与 `ATERMIUS_PUBLIC_ORIGIN` 后，网页版连接受支持的 SSH 主机默认使用 Server Sync。原生客户端由编辑页面中每台主机的「连接来源」决定：「服务器」使用 Server Sync，「本机」从这台设备直接连接；没有设置的主机遵循「设置 → 工作区 → 默认使用 Server Sync」（显示为「服务器（默认）」或「本机（默认）」）。连接来源也可以选你的另一台设备（见[设备间远程访问](REMOTE-ACCESS.zh-CN.md)）。首次连接时不再询问。由于其他设备同步过来的修改也可能把主机改成「服务器」，本机第一次把某台主机的登录凭据交给 Server Sync 之前会确认一次（在本机编辑器里亲自保存为「服务器」也算确认，升级前已设为云端的主机视为已确认）；MCP 发起的连接遇到未确认的主机会直接失败。主机菜单中的「通过云端连接」仍作为单次的显式操作保留。同一账户和 Vault 的多个窗口接入同一个真实 SSH 会话，输入输出实时同步。浏览器刷新会按保存的会话 ID 重新接入并恢复当前画面。云端连接在主机图标右下角显示云标识；运行中的云端主机在原有主页列表中靠前显示并使用不同底色，点击后重新进入窗口，多个窗口时提供选择。在你另一台开着远程会话同步的设备上有打开标签的主机也同样靠前并着色，点击后接入那个标签；选择框把 Server Sync 窗口和各设备的标签一起列出，并提供「新建连接」（见[远程访问](REMOTE-ACCESS.zh-CN.md)）。同一账户在相同 Vault 中可从多个设备重新进入。云端 SSH 支持密码、私钥及现有主机指纹确认，暂不支持跳板机、SSH 证书、交互式 MFA、端口转发和 SFTP。

Closing a tab, exiting the app, losing connectivity, locking or signing out leaves the cloud session running. To end the session for all attached devices, expand the pane's white handle and confirm **End SSH** on its second row. The Server Sync status appears in that expanded row. The server uses credentials transiently over HTTPS and retains a bounded terminal screen in memory. A server process restart, remote SSH termination, or loss of the owning account's Vault access ends the session. Each account can open 32 windows, each instance can host 128, and a window can serve up to 8 simultaneous attachments. Rejoining restores the current screen. A window has one terminal size for every device: the device that opens it while no other device has it open decides the size, and the others keep that exact grid, scaled down to fit their own window, instead of reflowing it (full-screen programs such as Claude Code, vim or htop draw for one size). Typing in a window makes it decide the size for everyone (like tmux's `window-size latest`), and so do the size label at the bottom right and **Fit to this window** in the tab menu; a window back from a dropped link does not take the size back. A window that decides the size sends it once a resize settles, not on every step of a drag.

关闭本地标签页、退出应用、意外断网、锁定或退出登录后，云端会话继续运行。展开窗格顶部的小白条，在功能区第二行查看 Server Sync 状态或点击「结束 SSH」并确认，会结束各端共享的真实 SSH 会话。服务端通过 HTTPS 临时使用登录凭据，并在内存中保留有限的终端画面。服务端进程重启、远程 SSH 结束或账户失去 Vault 访问权限会结束会话。每账户最多 32 个窗口，每实例最多 128 个窗口，每窗口最多 8 个同时连接的客户端。重新进入窗口会恢复当前画面。一个窗口在所有设备上只有一个终端尺寸：在没有其他设备打开时打开它的设备决定尺寸，其他设备保持完全相同的行列，按比例缩小放进自己的窗口，不重新排版（Claude Code、vim、htop 这类全屏程序只按一个尺寸绘制）。在哪个窗口打字，就由哪个窗口为所有设备决定尺寸（同 tmux 的 `window-size latest`）；点右下角的尺寸标签或标签菜单里的「适配此窗口」也一样。断线重连的窗口不会把尺寸抢回去。决定尺寸的窗口在调整停下后才发送一次新尺寸，拖动过程中不连续发送。

## Joining a colleague’s terminal / 加入同事的终端

Members of a shared Vault can ask to join a Server Sync session or a terminal connected directly from a colleague’s device. The host approves observers and can grant one member with write access control at a time. In direct collaboration the connection stays on that device and the collaboration service relays encrypted frames. See [joining sessions](CLOUD-SHARING.md).

同一共享仓库的成员可申请加入 Server Sync 会话或同事设备直连的终端。发起人批准后默认只看，可将控制权交给一位有写权限的成员并随时收回。直连会话仍在发起设备上运行，协作服务转发加密数据。详见[协作条件](TEAM-ADMIN-DESIGN.zh-CN.md)。

## Remote access between your devices / 设备间远程访问

Devices signed in to the same account can use each other when the server offers `remote_access` and the target device turns on **Settings › Remote access & security › Remote access** (off by default). When **Connection source** names a device, native apps normally open a saved SSH or Telnet Host in a tab there, using that device’s Vault credentials. The requester attaches to it. Closing the attachment leaves the target tab running.

Browser SSH/Telnet, file transfers, port forwarding and MCP connections run on the requester through the selected device. The same path is used if the target lacks session support, cannot open the Host or reaches its session limit. Denial, a wrong PIN or an offline target fails the connection without silently dialing directly. Native RDP/VNC uses a tunnel through the device. Browser RDP/VNC also requires a trusted server desktop bridge that can see credentials and session contents.

**Remote devices** in the workspace menu opens consoles and serial ports on another device and attaches to its running terminal and desktop sessions (view, or control under a single-controller lease); detaching never ends them. The target decides: an optional PIN checked only on the target (with lockout), or an Allow/Deny prompt there for each new device when no PIN is set, plus a persisted deny list. Locking the target's workspace suspends remote access. A PIN typed into the browser, and anything a browser device is allowed to do, are only as trustworthy as the server; browsers get limited access unless allowed on the target. **Background service** and **Auto start** (formerly MCP options) are in the same settings section and never turn Remote access on. Details, trust model and limits: [REMOTE-ACCESS.md](REMOTE-ACCESS.md).

同一账户已登录的设备可以互相借用：服务端提供 `remote_access` 能力，并在目标设备上打开「设置 › 远程访问与安全 › 远程访问」（默认关闭）。当「连接来源」选了另一台设备，原生应用通常让目标设备用自己保险库里的凭据打开已保存的 SSH 或 Telnet 主机。请求方接入那个标签，离开后目标标签继续运行。

浏览器 SSH/Telnet、文件传输、端口转发和 MCP 连接在请求方运行，经指定设备转发。目标设备不支持开标签、无法打开该主机或会话已达上限时，也沿用这条路径。被拒绝、PIN 错误或设备离线时会报错，不会悄悄直连。原生 RDP/VNC 经设备隧道连接。浏览器 RDP/VNC 还需要受信任的服务端桌面桥接，服务器能看到凭据和会话内容。

工作区菜单里的「远程设备」可以在另一台设备上打开 Console 和串口，或接入它正在运行的终端和远程桌面会话（查看，或在同一时间只有一个控制者的前提下控制）；断开接入不会结束会话。由目标设备做主：可选的 PIN 只在目标设备上校验（带锁定），没有 PIN 时每台新设备都要在目标设备上允许，拒绝名单会持久保存。锁定目标设备的工作区会暂停远程访问。在浏览器里输入的 PIN 以及浏览器设备被允许做的事，其可信程度取决于服务器本身；浏览器未经目标设备允许时只有受限权限。「后台服务」和「自动启动」（原 MCP 选项）也在这一设置分区里，它们都不会打开远程访问。详情、信任模型与限制见 [REMOTE-ACCESS.zh-CN.md](REMOTE-ACCESS.zh-CN.md)。

## Dialogs stay in their pane / 弹窗只盖住所在窗格

Dialogs, side sheets (the Host editor, Host properties), confirmations and prompts open over the pane they belong to, not over the whole window. In a split, the Host editor of one pane fills only that pane, and the tab row and the other panes stay usable. On Home a dialog covers the Home area below the tab row. A dialog that belongs to a tab stays with it: selecting another tab hides it with everything typed so far, and it is back when the tab is selected again. Closing the tab cancels it. Dialogs opened from the tab row or the ☰ menu use the pane that is selected (or Home). Android Back closes the dialog on screen first. On iPhone, sheets and alerts keep the full-screen system style.

弹窗、侧边面板（主机编辑、主机属性）、确认框和提示都只盖住所属的窗格，不再覆盖整个窗口。分屏时，某个窗格的主机编辑器只占这个窗格，顶部标签栏和其他窗格照常可用；在 Home 上，弹窗只盖住标签栏下方的 Home 区域。属于某个标签的弹窗跟着这个标签：切到别的标签时它连同已输入的内容一起隐藏，切回来时还在；关闭标签则取消这个弹窗。从标签栏或 ☰ 菜单打开的弹窗出现在当前选中的窗格（或 Home）。Android 返回键先关闭屏幕上的弹窗。iPhone 上的表单和提示仍是系统的全屏样式。

## Notices / 通知

Short messages of the app ("SSH connected to …", "Copied", an error of an action) are small cards at the top right of the window, right below the tab bar; they used to be a bar across the foot of the window. A card leaves by itself after about four seconds (longer for warnings from an AI client), at once when clicked, and stays while the pointer rests on it. Up to three are shown, newer ones below; a message that is already up is not repeated. A card with a button (for example **Settings** when clipboard access was denied, **View** on a message from an AI client) runs it on click. Everything beside the cards stays clickable. iPhone keeps its own capsule at the top for the messages that already used it.

应用的简短提示（「SSH 已连接到…」「已复制」、某个操作的错误）现在是窗口右上角、标签栏正下方的小卡片，不再是横在窗口底部的一条。卡片约四秒后自己消失（AI 客户端发来的警告更久），点一下立即消失，鼠标停在上面时不消失。最多同时显示三条，新的排在下面；已经显示着的同一条消息不会重复出现。带按钮的卡片（例如剪贴板被拒绝时的「设置」、AI 消息上的「查看」）点按钮即执行。卡片以外的地方照常可以点击。iPhone 上原本使用顶部胶囊提示的消息保持不变。

## Preview and switch tabs / 预览与切换标签

Open the stacked-tabs menu and hover over a row to see that page in the main workspace. A split tab shows its panes together. Move the pointer off the list or press Esc to return to the original page. Click a row to keep that tab open in front. On a touchscreen, press and hold a row for a thumbnail and release to dismiss it.

打开标签栏的重叠窗口菜单，将鼠标停在某一行，主工作区就会以过渡动画显示对应页面。分屏标签会同时显示组内的窗格。移出列表或按 Esc 可回到原页，点击该行可选中标签。触屏上长按列表项可查看缩略预览，松手即收起。

While the pointer is in the tab bar, session tabs keep their width. Close a tab and the next tab’s close button moves into the same position. The tabs resize when the pointer leaves the bar.

鼠标在标签栏内时，会话标签保持原宽。关闭一个标签后，右侧标签的关闭按钮会补到原位，便于连续点击。鼠标移出标签栏后，剩余标签才会重新分配宽度。

## Return a pane to the tab bar / 把窗格拖回标签栏

Drag the white handle at the top of a split pane to the tab bar. Drop it on a tab to insert it just before that tab, or in the empty space to add it at the end. The remaining panes stay in view and the session keeps running. On a narrow screen, drop the handle on the tab switcher. In phone fullscreen, tap the handle first to show the switcher.

拖住分屏窗格顶部的小白条，移到标签栏松手，窗格就会恢复成独立标签。放在某个标签上会插到它前面，放在空白处会排到末尾。其余窗格继续显示，会话保持连接。窄屏上可以拖到标签切换器，手机全屏时先轻点小白条展开切换器。

On Windows and macOS, you can also drag a detached terminal or remote desktop back to the original window’s tab bar by its white handle.

在 Windows 和 macOS 上，已经移到独立窗口的终端或远程桌面，也可以拖住小白条放回原窗口的标签栏。

## Duplicate tab / 复制标签

Duplicate tab (in a tab's right-click or long-press menu, a pane's menu or duplicate button, and the compact tab switcher on narrow screens) only adds the copy to the tab bar: the tab or page you are on, Home included, stays in front. This applies to SSH, Telnet, RDP/VNC, Console (local shell and serial) and SFTP/SCP file tabs, in the account workspace and the local profile. Right-clicking a tab selects it before its menu opens, so duplicating a background tab from its own menu brings that tab to the front, not the copy. Turn on Settings → Workspace → Tabs → **Switch to a duplicated tab** (off by default) to select the copy instead. The choice is stored on this device only; it is not synced or exported.

复制标签（标签的右键或长按菜单、窗格菜单或复制按钮、窄屏上的紧凑标签切换器）只把副本加到标签栏，当前所在的标签或页面（包括 Home）保持在前。SSH、Telnet、RDP/VNC、Console（本机 Shell 和串口）以及 SFTP/SCP 文件标签都是如此，账户工作区和本地资料相同。右键标签会先选中它再打开菜单，因此从后台标签自己的菜单复制时，切到前面的是原标签，不是副本。打开 设置 → 工作区 → 标签页 →「**复制标签后切换到副本**」（默认关闭）则改为切换到副本。该选项只保存在本设备，不同步，也不导出。

## Moving a tab to its own window / 把标签移到独立窗口

On Windows and macOS, drag a terminal, remote desktop or SFTP/SCP tab onto an existing window's tab bar to merge it at the indicated position. Both windows must have the same unlocked local profile, or the same account and selected Vault. A moved terminal or desktop tab can continue to a third window. Terminal and desktop sessions and their history continue without reconnecting; file tabs reopen their protocol and path. The destination comes to the front, and an emptied source window closes or hides while its sessions continue elsewhere. **Merge tab back to original window** in a moved tab's right-click menu also brings back a hidden original window.

在 Windows 和 macOS 上，把终端、远程桌面或 SFTP/SCP 标签拖到另一个已有窗口的标签栏，即可按插入提示合并。两个窗口须打开同一个已解锁的本地资料，或同一账号的同一个保险库。移过来的终端或远程桌面标签可以继续移到第三个窗口；会话和终端历史持续保留，不重新连接。文件标签按原协议和路径打开。接收窗口会切到前台；移空的源窗口会关闭或收起，在其他窗口里的会话继续运行。移入标签的右键菜单「**合并回原窗口**」也可以恢复已隐藏的原窗口。

On Windows and macOS, dragging a tab out of the tab bar and dropping it outside the window (or **Move to new window…** in the tab's menu) opens another Atermius window, an ordinary one with its own Home, menu and tab bar, and puts the tab there. It works for SSH, Telnet, Console and RDP/VNC tabs; SFTP/SCP file tabs move the same way (on Linux too) and connect again in the new window. The new window opens where the tab was dropped. While it is starting, the original window shows the tab being thrown out: a copy of the tab leaves its place in the tab bar and flies over the edge of the window towards the drop point, repeatedly, with a ripple where it left; the tab itself stays in the bar, dimmed, until the new window shows it. If the new window does not open, the copy flies back and the tab stays where it was.

A terminal or desktop session is not reconnected by the move: it stays connected in the window it came from, which hides its tab, and the new window shows the session and passes on what you type. Closing the tab in the new window, or closing that window, ends the session, as closing the tab always does. Closing the original window while one of its tabs lives elsewhere only hides it until that tab is closed. If the original window ends the session itself, the tab disappears from the new window, which stays open. For a moved tab, **Duplicate tab** and a split into a new session on it open a new connection to the same Host from the new window, and **SFTP file manager** opens the files in the original window, which holds the connection.

在 Windows 和 macOS 上，把标签从标签栏拖出、在窗口外松手（或在标签菜单里选「**移到新窗口…**」），会再开一个 Atermius 窗口——和平常的窗口一样，有自己的 Home、菜单和标签栏——并把这个标签放过去。SSH、Telnet、Console 和 RDP/VNC 标签都可以；SFTP/SCP 文件标签也这样移动（Linux 上同样），并在新窗口里重新连接。新窗口出现在松手的位置。新窗口启动期间，原窗口显示标签被抛出去：标签的副本离开它在标签栏里的位置，朝松手的方向飞出窗口边缘，反复播放，离开的位置有一圈波纹；标签本身留在标签栏里变暗，直到新窗口显示出它。新窗口没能打开时，副本飞回原位，标签留在原处。

终端和远程桌面会话不会因为移动而重连：它仍连在原来的窗口里，原窗口隐藏这个标签，新窗口显示会话并把输入传过去。在新窗口里关闭这个标签，或关闭那个窗口，会话就结束，和平常关闭标签一样。原窗口还有标签在别的窗口时关闭它，只是先隐藏，等那个标签关闭后才退出。原窗口自己结束了会话，新窗口里的这个标签就消失，窗口保留。对移过来的标签「**复制标签**」或分屏到新会话，会从新窗口向同一台主机新建连接；「**SFTP 文件管理器**」在原窗口打开，因为连接在那里。

## Version history / 版本历史

Every synced record (Host, group, keychain item, snippet) keeps its recent versions on the server (20 by default; the instance administrator can change the limit). Open them from a Host's ⋯ or right-click menu → **Version history**, or from the **Version history** button (clock icon) at the top of the Host editor. Each version shows when and on which device it was made and which fields changed. **Restore this version** first opens a comparison: the fields that differ, the current value next to the selected version's value (unchanged fields can be shown too). Passwords, private keys and passphrases are never displayed; the row only says that they differ. Nothing is written until you confirm there. A restore is saved as a new version on top of the current one, so no version is removed and it can be undone the same way.

每条同步的记录（主机、分组、钥匙串条目、快捷指令）都在服务器上保留最近的版本（默认 20 个，实例管理员可调）。从主机的 ⋯ 或右键菜单 →「**版本历史**」打开，也可以在主机编辑器顶部点「**版本历史**」按钮（时钟图标）。每个版本显示时间、来自哪台设备以及改了哪些字段。点「**恢复到此版本**」会先打开比对页：列出不同的字段，当前值和所选版本的值并排显示（也可展开未改变的字段）。密码、私钥和私钥口令从不显示，只标出「不同」。在比对页确认之前不会写入任何内容。恢复会作为新版本保存在当前版本之上，历史里的版本都不会被删除，也可以用同样的方式再恢复回去。

## Terminal scrollback / 终端回滚缓冲

A terminal keeps up to **100,000 lines** of earlier output by default. Settings → Terminal → **Scrollback** (both the account workspace and the local profile) offers 10,000, 50,000, 100,000, 500,000, 1,000,000 and 5,000,000 lines. The choice is stored on this device only and applies to terminals opened afterwards; open terminals, detached terminal windows included, keep the limit they were created with.

The history is held in three tiers so that a long scrollback does not cost the memory of that many screen lines:

1. **Recent lines** (the screen plus the 2,048 lines above it) stay as they are, about 2.2 KB per 80-column line.
2. **Older lines** are packed in blocks of 256 lines and compressed **in memory**: roughly 26 bytes per line for ordinary log output, 55 for heavily colored output, 95 for wide CJK text and 60 to 150 for lines of random characters. 100,000 lines of log output take about 7 MiB including the recent lines (about 200 MiB uncompressed). The compressed part is capped at 16 MiB per terminal.
3. **Beyond that**, on Windows, macOS, Linux, Android and iOS, the oldest blocks move to an **encrypted temporary file** in the application cache directory, at most 512 MiB per terminal (about 26 bytes per line of log output: 1,000,000 lines leave about 9 MiB on disk, 5,000,000 about 107 MiB). Each block is sealed with XChaCha20-Poly1305 under a random key that exists only in the memory of the running terminal, so the file cannot be read by anything else or after the app exits. The file is deleted when the tab or window is closed and when the scrollback is cleared; leftovers of a crashed app are removed at the next start. Nothing is synced or uploaded. If the disk cannot be written, the terminal carries on with the in-memory part only.

The browser build has no file tier: it keeps up to 32 MiB of compressed history in memory (about 1,200,000 lines of log output).

Whichever limit is reached first — the line count, or the budget of the last tier — the oldest lines are dropped. Scrolling, selecting, copying, searching and MCP `terminal_read` read archived lines exactly as they were written, colors included.

Two things to know:

- **Resizing.** Only the recent lines are wrapped again when the window width changes. Older lines keep the wrapping they had: in a wider window they stay as narrow as they were, and in a narrower window the part beyond the right edge is hidden (also from copy and search) until the window is widened again.
- **Search** still covers the most recent 10,000 rows, as before, and says so when results are limited.

终端默认最多保留 **100,000 行**历史输出。在 设置 → 终端 → **回滚缓冲区**（账户工作区与本地资料两种模式都有）可选 10,000、50,000、100,000、500,000、1,000,000、5,000,000 行。该选项只保存在本设备，对之后打开的终端生效；已打开的终端（包括分离出去的终端窗口）沿用创建时的上限。

为了让很长的历史不占用同样多屏幕行的内存，历史分三层保存：

1. **最近的行**（当前屏幕加上方 2,048 行）保持原样，80 列时每行约 2.2 KB。
2. **更早的行**每 256 行打包并**在内存中压缩**：普通日志约 26 字节/行，大量着色输出约 55，中日韩宽字符约 95，随机字符整行约 60–150。10 万行日志连同最近的行共约 7 MiB（不压缩约 200 MiB）。每个终端的压缩部分上限为 16 MiB。
3. **再往前**，在 Windows、macOS、Linux、Android、iOS 上，最旧的块会移到应用缓存目录中的**加密临时文件**，每个终端最多 512 MiB（日志约 26 字节/行：100 万行约占 9 MiB 磁盘，500 万行约 107 MiB）。每个块用 XChaCha20-Poly1305 加密，密钥随机生成且只存在于运行中终端的内存里，因此其他程序或应用退出后都无法读取该文件。关闭标签页或窗口、清除回滚内容时文件即被删除；应用崩溃留下的文件在下次启动时清理。不会同步或上传任何内容。磁盘无法写入时，终端只用内存部分继续工作。

浏览器版本没有文件层：最多在内存中保留 32 MiB 压缩历史（日志约 120 万行）。

行数上限或最后一层的容量上限，先到者生效，此时丢弃最旧的行。滚动、选择、复制、搜索和 MCP `terminal_read` 读到的已归档行与写入时完全一致，包括颜色。

需要了解的两点：

- **调整窗口大小。** 窗口宽度变化时只有最近的行会重新折行。更早的行保持归档时的折行：窗口变宽时它们仍是原来的宽度；窗口变窄时超出右边缘的部分会被隐藏（复制和搜索也看不到），重新加宽窗口后恢复。
- **搜索**仍然只覆盖最近 10,000 行（与之前相同），结果受限时会有提示。

Chinese, Japanese, English and Russian UI catalogs are included. Application accents and terminal palettes are separate settings. / 界面包含中、日、英、俄四种语言；应用强调色与终端配色分开设置。

## Terminal keyword highlighting / 终端关键词高亮

Terminals (SSH, Telnet, local shell, serial Console, separate terminal windows and shared terminal views) color recognized words in plain output so they stand out in command output and logs, even when the remote program emits no color:

- **Errors** (red): `error`, `failed`, `fatal`, `denied`, `refused`, `not found`, `no such file`, `down` …
- **Warnings** (yellow): `warning`, `deprecated`, `timeout`, `timed out`, `retry`, `disabled` …
- **Success** (green): `ok`, `success`, `done`, `passed`, `completed`, `active (running)`, `connected`, `up` …
- **Information** (cyan): `info`, `notice`, `note`, `debug`, `trace`, `hint`
- **IP and MAC addresses** (magenta): IPv4, IPv6 and MAC addresses; **Links** (blue, underlined): `scheme://…`

Matching ignores case and respects word boundaries (`terror` and `book` do not match `error` and `ok`); phrases are supported. Colors are the terminal palette's own ANSI colors, so they follow the palette you chose. It is display only: copied text, search, session logs and what MCP `terminal_read` returns are unchanged, and nothing is sent to the remote. Text a program already colored keeps its colors, and full-screen programs (vim, htop, less, tmux …) are never recolored.

Settings → Terminal → **Keyword highlighting** (in both the account and the local-profile UI) has the master switch, a switch and a color per group, the editable word list of each group, custom groups and **Restore defaults**. Changes apply to open terminals at once. The setting is stored on this device only and is never synced; a separate terminal window that is already open picks it up the next time it is opened.

终端（SSH、Telnet、本机 Shell、串口 Console、独立终端窗口以及共享终端视图）会为普通输出中识别到的词语着色，即使远端程序本身不输出颜色，也能在命令输出和日志中一眼看到：

- **错误**（红色）：`error`、`failed`、`fatal`、`denied`、`refused`、`not found`、`no such file`、`down` 等
- **警告**（黄色）：`warning`、`deprecated`、`timeout`、`timed out`、`retry`、`disabled` 等
- **成功**（绿色）：`ok`、`success`、`done`、`passed`、`completed`、`active (running)`、`connected`、`up` 等
- **信息**（青色）：`info`、`notice`、`note`、`debug`、`trace`、`hint`
- **IP 和 MAC 地址**（品红）：IPv4、IPv6、MAC 地址；**链接**（蓝色带下划线）：`scheme://…`

匹配不区分大小写并遵守单词边界（`terror`、`book` 不会匹配 `error`、`ok`），支持多词短语。颜色取自终端配色自身的 ANSI 颜色，因此会跟随所选配色。该功能只影响显示：复制的文本、搜索、会话日志以及 MCP `terminal_read` 返回的内容都不变，也不会向远端发送任何内容。程序自己着色的文本保持原色，全屏程序（vim、htop、less、tmux 等）不会被着色。

在 设置 → 终端 → **关键词高亮**（账户界面和本地资料界面都有）中可以设置总开关、每个分组的开关和颜色、编辑每个分组的词语列表、添加自定义分组，以及**恢复默认设置**。更改会立即应用到已打开的终端。该设置仅保存在本设备，不会同步；已经打开的独立终端窗口会在下次打开时生效。

Source availability is not a native-device acceptance claim. macOS/iOS runners require their own build/signing/device validation; Android does not bundle the native Windows RDP engine. Physical USB, camera, microphone, smart-card, printer and multiple-monitor workflows need compatible systems/hardware and separate acceptance. Disks plugged in during a session appear on the remote computer without reconnecting, and other USB devices can be redirected by the built-in engine on Windows and Android ([details](REMOTE-DESKTOP.md#usb-devices)). Atermius installs no system USB driver; the Android serial Console drives USB-to-serial adapters inside the app through Android's USB host API, and its serial I/O has not yet been accepted with a physical adapter. / 源码存在不等于已完成设备验收；macOS/iOS 需要相应构建、签名与设备验证，Android 不含 Windows 原生 RDP 引擎。USB、摄像头、麦克风、智能卡、打印机及物理多显示器须另行验证。会话中插入的磁盘无需重连即出现在远程电脑上，其他 USB 设备可由 Windows 和 Android 的内置引擎重定向（[详情](REMOTE-DESKTOP.md)）。应用不安装系统 USB 驱动；Android 串口 Console 在应用内经 Android USB 主机 API 驱动 USB 转串口适配器，尚未用实体适配器完成收发验收。

Regular browser SSH is an encrypted byte Relay; a desktop/guest gateway can access the remote login/session. See [sharing](SHARING.en.md), [远程桌面](REMOTE-DESKTOP.md), [本机 Shell](LOCAL-SHELL.md), [Telnet](TELNET.md), [导入导出](IMPORT_EXPORT.md), [MCP](MCP.md) and [remote access / 远程访问](REMOTE-ACCESS.md).

## Wallpaper sync / 壁纸同步

In the account workspace, Settings → Appearance → **Wallpaper** has **Sync across my devices** (on by default). The same account then sees the same wallpaper image, layout, blur and overlay on every device, browser included. Local profiles keep their wallpaper on the device.

How it is stored:

- **Record.** One encrypted Vault record of its own type, `wallpaper`. It holds the layout values, the time of the change and the manifest of the image (with the image's random key). It is written only to a Vault whose sole member is this account (its Owner) and that belongs to no organization, normally the personal Vault; while the active Vault is shared or a team Vault, sync pauses and says so.
- **Image.** Encrypted on the device as an attachment (`atermius-host-attachment-v1`: random 256-bit key, 4 MiB AES-GCM chunks, at most 16 MiB) and uploaded to that Vault's object store. The record lists the objects in its signed `object_refs`, so the server keeps them while a revision of the record refers to them (earlier images stay with the record's history, like attachment history, until that history is purged) and collects them afterwards as usual. The server only ever has ciphertext; the original file name and path are never sent.
- **On each device.** A decrypted copy stays in the device-local wallpaper store as before, so startup, offline use and separate windows never wait for the account.
- **One account, one wallpaper.** Every account that signs in on a device has a compartment of its own there, and so do the local profiles. Signing out or changing accounts takes the wallpaper off the screen at once; another account neither sees it nor synchronizes it. A wallpaper from before 2026-12-25 goes to the account that last used the device.
- **Conflicts.** The newer change wins: each change carries its time, and a device applies the account value when it is newer than its own and publishes its own when that is newer. Choosing or removing an image, the layout, the blur and the overlay are changes; applying the account value is not. With sync off, the device neither applies nor publishes.
- **No server changes.** Records, objects, quotas and backups use the existing Vault protocol. It is a record type rather than a preference key because older clients keep unknown record types encrypted and count them as unreadable, while an unknown preference key would block their other synced preferences. Two devices editing the wallpaper offline at the same time end up with an ordinary sync conflict to resolve. If the account enabled administrator-visible credentials, administrators who can open the Vault can also open this image.

在账户工作区的 设置 → 外观 → **壁纸** 里有 **在我的设备间同步**（默认开启）。同一账户在每台设备（包括浏览器）上看到相同的壁纸图片、布局、模糊和遮罩。本地资料的壁纸仍只保存在本设备。

存储方式：

- **记录**：一条独立类型的加密 Vault 记录（类型 `wallpaper`），里面是布局参数、修改时间和图片清单（含该图片的随机密钥）。只写入「成员只有本账户（Owner）且不属于任何组织」的 Vault，通常就是个人 Vault；当前 Vault 是共享或团队 Vault 时同步暂停，并在设置里说明原因。
- **图片**：在本机按附件格式加密（`atermius-host-attachment-v1`：随机 256 位密钥、4 MiB 分块 AES-GCM，最大 16 MiB）后上传到该 Vault 的对象存储。记录在签名的 `object_refs` 里引用这些对象，只要记录的某个修订还引用它们服务端就保留（旧图片和附件历史一样随记录历史保留，直到历史被清除），之后按现有对象回收流程删除。服务端只有密文，原文件名和路径从不上传。
- **各设备本地**：解密后的副本仍放在设备本地壁纸存储里，启动、离线和独立窗口都不依赖账户。
- **一个账户一张壁纸**：在同一台设备上登录的每个账户、以及本地资料，各有自己的存放位置。退出登录或换账户时，壁纸立即撤下；别的账户看不到，也不会把它同步走。2026-12-25 之前存下的壁纸归最后用过本设备的账户。
- **冲突**：以较新的修改为准。每次修改带有时间；账户里的值比本机新就应用，本机的比账户新就上传。选图、移除图片、布局、模糊和遮罩都算修改，应用账户里的值不算。关闭同步后，本机既不应用也不上传。
- **服务端无改动**：记录、对象、配额和备份都沿用现有 Vault 协议。用独立记录类型而不是偏好键，是因为旧版客户端会把不认识的记录类型加密保留、只计入「无法读取的记录」，而不认识的偏好键会让它们无法修改其他同步偏好。两台设备同时离线修改壁纸时，会出现一个普通的同步冲突需要处理。如果账户开启了管理员可见凭据，能打开该 Vault 的管理员也能打开这张图片。

## Home host sorting / 主页主机排序

Every client (Windows, macOS, Linux, Android, iPhone/iPad and Web) offers Recently requested (the default), Name A–Z, Name Z–A, Address, Protocol and Favorites first. The sort control sits beside the home search; the iPhone native home uses its sort menu and applies the same choice inside folders. Address sorting compares numeric chunks so `192.0.2.3` comes before `192.0.2.20`.

A request is recorded as soon as the user starts connecting, even if credentials are missing or the connection fails. Manual Retry/Restore updates it; automatic retry, browser tab restoration and MCP-started connections do not. Never-requested hosts and tied requests use a stable name/ID order. Search filters continue to apply before sorting.

The choice persists on this device. Recent requests are isolated by local profile or server/account/Vault, kept outside synchronized Host records, and excluded from Android backup. The history is bounded to the latest 1,000 host entries.

所有客户端的主页均提供最近请求（默认）、名称升序、名称降序、地址、协议及收藏优先。发起连接时立即记录请求，不要求连接成功；手动重试或恢复会更新记录，自动重连、浏览器恢复标签及 MCP 自动连接不会更新。排序选择在本机重启后保留，最近请求记录按本地配置或服务器／账户／Vault 隔离，不写入云端主机记录。

# Atermius

有台服务器、NAS 或树莓派要管？用 Atermius 连过去敲命令、传文件，或者打开远程桌面。常用的机器保存一次，下次找到名字就能连。

**[下载安装](#下载安装)** · **[第一次连服务器](#第一次连服务器)** · [官网](https://aterm-project.github.io/atermius/zh/) · [English](README.md)

<p align="center">
  <img src="site/src/assets/shots/home.png" width="880" alt="Atermius 浏览器版主页，顶部是搜索框，下面是按组整理的主机卡片">
</p>

## 下载安装

打开 [GitHub Releases](https://github.com/aterm-project/atermius/releases)。点进要下载的版本，往下找到 **Assets**，再按手上的设备选文件。

| 你用什么设备？ | 下载哪个文件？ |
| --- | --- |
| **Android** | 下载 `.apk`，在手机上打开并按提示安装。[Android 指南](docs/install/android.md) |
| **Windows（x64）** | 运行 `-setup.exe` 安装，或解压便携版 `.zip` 后运行。两者均未做代码签名。[Windows 指南](docs/install/desktop.md#windows-x64) |
| **Linux（x64）** | 下载文件名含 `desktop-linux-x64` 的 `.tar.gz`，解压后运行。[Linux 指南](docs/install/desktop.md#linux) |
| **macOS（Apple 芯片）** | 在 `desktop-daily-` 开头的预发布里找 macOS ZIP。预发布包未公证。[macOS 指南](docs/install/desktop.md#macosapple-silicon-arm64) |
| **iPhone / iPad** | `ios-daily-` 预发布提供未签名的 `.ipa`，需要自行签名才能装。也可以用 Xcode 构建。[iOS 指南](docs/install/ios.md) |
| **浏览器** | 已有 Atermius 实例就打开它的网址。自己部署时用 Web 包或 Docker。[网页版部署指南](docs/install/web.md) |

Android、Windows 和 Linux 可以先看 [Latest 版本](https://github.com/aterm-project/atermius/releases/latest)的文件。带 `daily` 的版本是供测试用的预发布。

## 第一次连服务器

先准备服务器的 **地址、用户名**，以及登录用的 **密码或 SSH 私钥**。SSH 就是打开远程终端、在那台机器上敲命令的方式。如果对方没给端口，SSH 通常用 `22`。

```mermaid
flowchart TD
    accTitle: 第一次连接 SSH 主机
    accDescr: 在主页添加 SSH 主机，填写登录信息，保存后连接。
    A["主页 → 添加"] --> B["填写 SSH 登录信息"] --> C["保存并连接"]
```

1. 用电脑或手机 App 时，第一次打开可选 **仅本地配置 → 在本机打开**。这样就能开始，无需注册 Atermius 账号。
2. 在 **主页 → 添加** 里选 **新建 SSH 主机**。名字可以写「家里的树莓派」，地址和登录信息填你那台机器的。
3. 保存后点主机卡片上的 **连接**。第一次看到 SSH 指纹时，先和服务器提供方给你的指纹核对，确认连的是那台机器。

也可以在主页搜索框直接输入 `ssh alice@192.0.2.10` 再按回车。把示例里的用户名和地址换成自己的，应用会帮你填好这些字段。遇到登录问题可以看[首次连接指南](docs/GETTING_STARTED.md)或[常见问题](docs/TROUBLESHOOTING.md)。

![主页打开了搜索与快捷连接面板，正在筛选名称里含有 edge 的主机](site/src/assets/shots/quick-connect.png)

## 连上以后可以做什么？

| 打开终端 | 上传和下载文件 |
| --- | --- |
| ![SSH 终端里的日志，错误、警告和地址用不同颜色标出来](site/src/assets/shots/terminal.png) | ![SFTP 文件管理器里列出了服务器上的目录和文件](site/src/assets/shots/files.png) |
| 敲命令、搜输出。长日志里的错误、警告、地址和链接会用颜色标出。 | 在**首页 → 文件**点选要传文件的主机，再选择 **SFTP** 或 **SCP**。主机菜单也能打开同一个文件标签。标签里单击选中、双击打开。 |
| **把几个会话摆在一起** | **存下常用命令** |
| ![四个终端窗格在同一个窗口里同时显示](site/src/assets/shots/split.png) | ![快捷指令列表里保存了查磁盘空间、查看日志等命令](site/src/assets/shots/snippets.png) |
| 可以一边看日志，一边在另一个窗格敲命令。需要时把布局保存下来。 | 把常用的一行命令存成快捷指令，选中后填到终端里，确认再执行。 |

- **远程桌面**可以看到另一台机器的屏幕，也能用键盘和鼠标操作。用 RDP 或 VNC，具体连接方式取决于设备和服务端设置。[远程桌面指南](docs/REMOTE-DESKTOP.md)
- **已有主机列表**可以从 OpenSSH 或 Termius 导入。[导入和导出](docs/IMPORT_EXPORT.md)
- **本机终端和串口**也能从主页打开。桌面版支持本机终端，Windows、macOS、Linux 和带 USB 转串口适配器的 Android 支持串口。[本机终端](docs/LOCAL-SHELL.md) · [串口](docs/QUICK-CONNECT.md#android-usb-串口)
- **想接 AI 工具**时，可以在桌面和手机 App 里打开 MCP。它在终端里做的操作可以当场看到。没有桌面的 Linux 服务器可以用独立的 `atermius-mcp-linux`，AI 还能通过它增删改账户里保存的主机。[MCP 指南](docs/MCP.md)

## 什么时候需要 Atermius 服务端？

**用电脑或手机 App 直接连 SSH，只需要你要管理的那台机器。** 如果你用浏览器连 SSH，就需要一个开启了中继的 Atermius 服务端来转接。

```mermaid
flowchart TD
    accTitle: App 和浏览器怎样连到 SSH 主机
    accDescr: App 能直连目标主机。浏览器通过 Atermius 服务端的 SSH 中继连接同一个目标。
    A["电脑或手机 App"] -->|直连 SSH| C["你要管理的 SSH 主机"]
    B["浏览器"] --> R["Atermius 中继"] --> C
```

服务端还可以帮你在几台设备之间同步资料，或者把主机分享给同事。这里说的服务端，是你或团队部署的 Atermius 服务。

### 主机和登录资料存在哪里？

只用一台设备，选 **仅本地配置**就行。想在手机和电脑上都看到同一份主机列表，就登录你们的 **Atermius 服务端账号**，使用同步保险库。

```mermaid
flowchart TD
    accTitle: 本地保存和跨设备同步
    accDescr: 本地配置只在当前设备上加密保存。服务器账号可以把加密资料同步到其他获授权的设备。
    A["主机和登录资料"]
    A -->|本地| B["加密后留在<br/>当前设备"]
    A -->|同步| C["设备先加密<br/>再上传"]
    C --> D["其他获授权的设备<br/>同步并解密"]
```

以后再启用同步，也可以手动迁移原来的本地资料。团队部署时，可按账号设置管理员能否查看凭据。[迁移和备份](docs/DATA-AND-RECOVERY.md) · [凭据可见性](docs/CREDENTIAL-VISIBILITY.zh-CN.md)

### 能换台设备接着用同一个终端吗？

可以。先在服务端启用 **云端 SSH**，再把支持的主机的 **连接来源** 设为 **服务器**（也可以在主机菜单里选 **通过云端连接**）。会话在服务端运行，电脑上的标签关了，手机仍可以登录同一账号，接回正在运行的终端。做完后，展开窗格顶部的小白条，点 **结束 SSH** 结束会话。

```mermaid
flowchart TD
    accTitle: 在另一台设备接回云端终端
    accDescr: 电脑打开云端 SSH。关掉电脑标签后，服务端继续维持会话，手机可以接回。
    A["电脑打开云端 SSH"] --> B["服务端维持终端会话"]
    B --> C["电脑关闭本地标签"]
    C --> D["手机接回同一个终端"]
```

[云端 SSH 的开启方法和支持范围](docs/FEATURES.md#server-sync-ssh--服务端同步-ssh)

### 能用另一台自己的设备连吗？

可以，前提是服务端开启了远程访问。在你想借用的那台设备上打开 **远程访问**，比如能连到实验室网络的办公室电脑。然后在笔记本或手机上，把主机的 **连接来源** 选成这台电脑：连接从这台电脑发出，会话和登录资料仍留在你的笔记本上。在 **远程设备** 里，还可以在这台电脑上打开终端或串口，或者查看、接管它上面已经在运行的会话。

谁能连进来由被借用的设备决定：设一个 PIN，或者每台新设备第一次连接时都要在它的屏幕上允许。设备之间的流量端到端加密，服务端只负责转发。浏览器的可信程度只能和服务端相当，所以除非你额外允许，浏览器只有受限的权限。

```mermaid
flowchart TD
    accTitle: 经另一台自己的设备连接主机
    accDescr: 笔记本保留会话和登录资料。加密链路经 Atermius 服务端到达办公室电脑，再由它连接目标主机。
    A["笔记本（会话和登录资料）"] -->|加密链路| S["Atermius 服务端"]
    S --> P["办公室电脑"] --> H["实验室网络里的主机"]
```

[设备间远程访问指南](docs/REMOTE-ACCESS.zh-CN.md)

### 怎么让同事也能连？

长期一起用就分享给成员或团队。临时帮忙可以发一个会到期的链接，对方用浏览器打开即可。两种方式都需要服务端先启用对应功能，临时链接还需要配置访问网关。

```mermaid
flowchart TD
    accTitle: 选择分享方式
    accDescr: 从主机菜单发起分享。团队成员从账号内打开，临时访客从浏览器链接进入。
    A["主机菜单 → 分享"] -->|长期共用| B["分享给<br/>成员或团队"]
    A -->|临时帮忙| C["创建限时<br/>浏览器链接"]
```

[分享指南](docs/SHARING.md) · **[用 Docker 搭自己的服务端](docs/install/server.md)**

## 继续看

| 你想做什么？ | 去哪里看？ |
| --- | --- |
| 确认手上的设备支持哪些功能 | [各平台功能对照](docs/FEATURES.md) |
| 经另一台自己的设备连接主机、打开终端或串口 | [设备间远程访问](docs/REMOTE-ACCESS.zh-CN.md) |
| 看看项目的测试环境怎么用 | [在线测试环境说明](docs/ONLINE-TEST.md) |
| 自己编译、改代码或跑测试 | [源码构建](docs/INSTALLATION.md) · [开发与测试](docs/DEVELOPMENT.md) · [GitHub Actions](https://github.com/aterm-project/atermius/actions) |
| 让外部服务器主动连回，或开通独立的 Debian 工具环境 | [工作区 Agent](workspace-agent/README.md) |
| 查运维手册、旧仓库或其他资料 | [全部文档](docs/README.md) |

服务端和工作区 Agent 的 Cargo 配置声明 AGPL-3.0-or-later。第三方许可证随各依赖保留。

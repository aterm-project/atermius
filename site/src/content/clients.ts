import { entry, part } from './core';

export const clients = [
  entry(
    'download/windows',
    'split',
    ['Windows SSH client and native RDP', 'Windows SSH 客户端与原生 RDP'],
    [
      'Choose an x64 installer or a portable ZIP and check the entire desktop bundle before opening your first Windows session.',
      '选择 x64 安装包或便携 ZIP，检查桌面组件，完成第一次 SSH 与 Windows 远程桌面连接。',
    ],
    [
      part(
        'Pick the package',
        '选择发行包',
        'Use the installer on a regular workstation. To keep the app in a folder, extract the complete x64 ZIP before running aterm_client.exe.',
        '日常办公机可用安装包。用便携版时先解压整个 x64 ZIP，再启动目录中的 aterm_client.exe。',
      ),
      part(
        'Check the desktop engine',
        '确认桌面引擎',
        'Keep data, plugins and the matching atermius_rdp.dll alongside the executable. Windows can dial RDP directly with this bundle.',
        '保留 data 目录、插件和配套的 atermius_rdp.dll。完整的 Windows 发行包可以直连 RDP。',
      ),
      part(
        'Add a second protocol',
        '添加另一种协议',
        'Save an SSH host first. If the same address also runs Remote Desktop, add its RDP endpoint with its own Windows login and port.',
        '先保存 SSH 主机。如果同一地址也提供远程桌面，在主机下添加 RDP 端点，分别填写 Windows 账户和端口。',
      ),
    ],
    [
      'Missing DLL at launch? Check the x64 runtime and extraction directory before replacing any individual file.',
      '启动时提示缺少 DLL，先检查 x64 运行库与解压目录，避免单独替换文件。',
    ],
    ['guides/multi-protocol', 'guides/rdp', 'guides/serial'],
    { doc: 'docs/install/desktop.md' },
  ),
  entry(
    'download/macos',
    'home',
    ['SSH and SFTP for Apple silicon Macs', 'Apple 芯片 Mac 上的 SSH 与 SFTP'],
    [
      'Find the arm64 desktop build, start with a local workspace and move an existing host list into Atermius.',
      '获取 arm64 桌面版，从本机工作区开始，把已有主机清单迁入 Atermius。',
    ],
    [
      part(
        'Check your Mac',
        '确认芯片',
        'Check About This Mac for Apple silicon. Look for the macOS arm64 archive in daily releases. Build names vary by version.',
        '在“关于本机”查看芯片，在每日构建中寻找 macOS arm64 压缩包。文件名随版本变化。',
      ),
      part(
        'Keep the app together',
        '保留应用包',
        'Extract the ZIP and move the entire .app bundle to Applications. Follow the system trust prompts for the build you verified.',
        '解压 ZIP，将整个 .app 移入“应用程序”。核对发行来源后按系统信任提示操作。',
      ),
      part(
        'Choose a destination',
        '选择导入位置',
        'Open the local profile first. Preview the import, inspect a few groups, then try one host and its SFTP directory before syncing.',
        '先打开本机资料。预览导入，抽查分组，实际连接一台主机、打开 SFTP 目录，再决定是否开启同步。',
      ),
    ],
    [
      'Building from source? The macOS build script packages the native desktop engine alongside Flutter.',
      '自行构建时可用仓库的 macOS 打包脚本，一并打包原生桌面引擎和 Flutter 客户端。',
    ],
    ['guides/import', 'guides/sftp', 'guides/keys'],
    { doc: 'docs/install/desktop.md', command: './scripts/build_macos.sh --release' },
  ),
  entry(
    'download/linux',
    'terminal',
    ['Linux desktop or headless SSH tools', 'Linux 桌面终端与 Headless 工具'],
    [
      'Use a graphical terminal on a Linux desktop or a standalone SSH and MCP binary on a server without a display.',
      '有图形桌面时使用 Linux 客户端，无显示器的服务器可安装独立 SSH 和 MCP 命令行程序。',
    ],
    [
      part(
        'For a desktop',
        '图形桌面',
        'Extract the full x64 Linux desktop archive. Keep the library and data directories next to the launcher and run it in your desktop session.',
        '解压完整的 Linux x64 桌面包，保留启动器旁边的库与数据目录，在当前桌面会话中启动。',
      ),
      part(
        'For a server',
        '无桌面服务器',
        'Choose the standalone Linux MCP binary for a shell or an AI host using stdio. Inspect its help before choosing local or account mode.',
        '命令行环境或通过 stdio 使用 AI 时选择独立 Linux MCP 程序。先看帮助，按用途选择本地或账户模式。',
      ),
      part(
        'When to register',
        '何时注册云节点',
        'Local commands do not consume a Cloud node. Register a machine as a hosted remote access node only when you need other devices to reach through it.',
        '本地命令不消耗 Cloud 节点名额。其他设备需要借道这台机器访问远端网络时，再将它注册为托管互联节点。',
      ),
    ],
    [
      'If desktop credential storage fails, check that D-Bus and an unlocked Secret Service keyring are available in this session.',
      '桌面端凭据无法保存时，检查当前会话的 D-Bus 和 Secret Service 密钥环是否已解锁。',
    ],
    ['guides/linux-mcp', 'guides/mcp-access', 'guides/ssh'],
    { doc: 'docs/install/desktop.md' },
  ),
  entry(
    'download/android',
    'mobile-home',
    ['Android SSH, SFTP and remote desktop', 'Android SSH、SFTP 与远程桌面'],
    [
      'Set up an Android phone or tablet for quick host lookup, file checks and native RDP access.',
      '在 Android 手机或平板上快速查找主机、检查文件，并使用内置 RDP 连接远程桌面。',
    ],
    [
      part(
        'Install an APK',
        '安装 APK',
        'Open the release assets on your device. Select an APK for your device architecture or the universal build when available. Verify the source before installing.',
        '用设备打开发行附件，选择匹配架构的 APK，或使用发布的通用包。安装前核对来源。',
      ),
      part(
        'Find your first host',
        '找到第一台主机',
        'Open a local profile and enter an SSH destination in search. Save the tested host in a short group dedicated to mobile access.',
        '打开本机资料，在搜索栏填写 SSH 目标。测试通过后把常用主机存入单独的移动值班分组。',
      ),
      part(
        'Try direct RDP',
        '试用直连 RDP',
        'The Android RDP engine ships in supported arm64-v8a and x86_64 builds. Select the local device as the connection source when the phone can reach the target.',
        '支持的 arm64-v8a 和 x86_64 版本内置 RDP 引擎。手机可以访问目标时，选择本机作为连接来源。',
      ),
    ],
    [
      'A mobile data connection may have different routes from office Wi-Fi. Check reachability before changing a saved password.',
      '移动数据和办公室 Wi-Fi 的路由可能不同。先确认目标可达，再排查密码。',
    ],
    ['guides/quick-connect', 'guides/rdp', 'guides/sftp'],
    { doc: 'docs/install/android.md' },
  ),
  entry(
    'download/ios',
    'mobile-home',
    ['SSH on iPhone and iPad', 'iPhone 与 iPad SSH 客户端'],
    [
      'Understand the signing step for daily IPA builds, the Xcode path and the browser option for occasional access.',
      '了解每日 IPA 的签名要求、Xcode 安装路径，以及临时使用时的浏览器方案。',
    ],
    [
      part(
        'Read the artifact label',
        '确认构建类型',
        'Daily releases may include an unsigned IPA. It requires signing with an appropriate provisioning profile before installation on a device.',
        '每日构建可能包含未签名 IPA。安装到设备前，需要使用适用的描述文件完成签名。',
      ),
      part(
        'Use Xcode',
        '通过 Xcode 安装',
        'For a source build, follow the iOS guide, select your signing team in Xcode and run on the authorized iPhone or iPad.',
        '自行构建时按 iOS 指南准备依赖，在 Xcode 选择签名团队，再运行到已授权的 iPhone 或 iPad。',
      ),
      part(
        'Check the route',
        '选择访问方式',
        'For occasional access, open the web workspace in a browser. It uses the configured server connection path and may differ from a native SSH connection.',
        '临时使用可以在浏览器打开网页工作区。网页使用已配置的服务端连接路径，可达范围可能和原生直连不同。',
      ),
    ],
    [
      'If a long job must survive app suspension, run it in a remote session manager or use a hosted SSH session.',
      '长任务需要跨越应用挂起时，可在目标机使用会话管理器，或选择托管 SSH 会话。',
    ],
    ['download/web', 'guides/quick-connect', 'guides/sync'],
    { doc: 'docs/install/ios.md' },
  ),
  entry(
    'download/web',
    'signin',
    ['Web SSH with a hosted or self-hosted server', '网页版 SSH 与自托管部署'],
    [
      'Open a browser workspace, identify which machine reaches the target and check the gateway required for RDP and VNC.',
      '打开浏览器工作区，确认由哪台机器连接目标，并检查 RDP 和 VNC 所需的网关。',
    ],
    [
      part(
        'Choose an instance',
        '选择实例',
        'Use the HTTPS address from your administrator, or open Atermius Cloud. Your account and device approvals belong to that instance.',
        '使用管理员提供的 HTTPS 地址，或打开 Atermius Cloud。账户和设备授权都归属所选实例。',
      ),
      part(
        'Check the network path',
        '检查网络路径',
        'Browser SSH needs an available relay or supported device route. Check reachability from that source even when the target works from a desktop terminal.',
        '浏览器 SSH 需要可用的中继或受支持的设备路径。即使桌面能直连，也要确认所选来源能到达目标。',
      ),
      part(
        'Run your own instance',
        '自行部署',
        'Follow the Docker guide for persistent storage and the public origin. Browser remote desktops also require guacd and a configured relay.',
        '根据 Docker 指南配置持久化存储和公开来源。网页远程桌面还需配置 guacd 和中继。',
      ),
    ],
    [
      'Use a trusted browser profile and sign out after using a shared workstation.',
      '使用可信的浏览器资料，在共享工作站使用完毕后退出账户。',
    ],
    ['guides/self-host', 'guides/rdp', 'guides/sync'],
    { doc: 'docs/install/web.md' },
  ),
];

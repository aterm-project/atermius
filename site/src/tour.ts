export const primaryTourGroups = ['connect', 'work', 'cloud'] as const;
export const additionalTourGroups = ['files', 'desktop', 'mobile', 'mcp'] as const;
export const tourGroups = [...primaryTourGroups, ...additionalTourGroups] as const;
export type TourGroup = (typeof tourGroups)[number];

interface TourDetail {
  title: string;
  body: string;
}

export interface TourItem {
  id: string;
  title: string;
  summary: string;
  shot?: string;
  alt?: string;
  details: TourDetail[];
  doc?: string;
}

interface TourPage {
  label: string;
  title: string;
  intro: string;
  items: TourItem[];
}

type Language = 'en' | 'zh';
type Localized<T> = Record<Language, T>;
type ItemCopy = Pick<TourItem, 'title' | 'summary' | 'alt' | 'details'>;
type PageCopy = Omit<TourPage, 'items'>;
type ItemSource = Localized<ItemCopy> & Pick<TourItem, 'id' | 'shot'> & {
  doc?: string | Localized<string>;
};

function detail(title: string, body: string): TourDetail {
  return { title, body };
}

function group(icon: string, copy: Localized<PageCopy>, items: ItemSource[]): Localized<TourPage> & { icon: string } {
  const localize = (lang: Language): TourPage => ({
    ...copy[lang],
    items: items.map(({ id, shot, doc, ...item }) => ({
      id,
      shot,
      doc: typeof doc === 'string' ? doc : doc?.[lang],
      ...item[lang],
    })),
  });

  return { icon, en: localize('en'), zh: localize('zh') };
}

export const tour = {
  connect: group('server', {
    en: {
      label: 'Connections',
      title: 'Find a host. Open a session.',
      intro: 'Set up servers once, choose how to reach them and keep reusable login details close at hand.',
    },
    zh: {
      label: '连接',
      title: '找到主机，即可连接。',
      intro: '保存服务器、连接路径和常用凭据，下次从主页即可打开会话。',
    },
  }, [
    {
      id: 'home', shot: 'home',
      doc: { en: 'docs/GETTING_STARTED.en.md', zh: 'docs/GETTING_STARTED.md' },
      en: {
        title: 'Hosts and groups',
        summary: 'Home brings saved machines, groups and open tabs together. Connect from a card or open its menu to edit, share or browse files.',
        alt: 'Atermius Home with the search field, workspace sidebar and grouped host cards',
        details: [
          detail('Host cards', 'See the host name, address and protocol. Use favorites and the sort menu to keep frequently used machines easy to find.'),
          detail('Groups', 'Arrange hosts into nested groups and use tags to find the same machine by service, environment or location.'),
          detail('Host editor', 'Choose a protocol, address and port. Set the username and password or select a saved private key, then save the host or connect immediately.'),
        ],
      },
      zh: {
        title: '主机与分组',
        summary: '主页汇集已保存的主机、分组与打开的标签。点卡片即可连接，也可通过主机菜单编辑、分享或浏览文件。',
        alt: 'Atermius 主页显示搜索框、工作区侧栏和分组主机卡片',
        details: [
          detail('主机卡片', '直接查看主机名称、地址和协议。利用收藏与排序菜单，让常用设备更容易找到。'),
          detail('分组', '将主机放入多级分组，并通过标签按服务、环境或位置查找同一台机器。'),
          detail('主机编辑器', '选择协议，填写地址和端口，再填写用户名与密码或选用已保存的私钥。可只保存，也可保存后立即连接。'),
        ],
      },
    },
    {
      id: 'quick-connect', shot: 'quick-connect', doc: 'docs/QUICK-CONNECT.md',
      en: {
        title: 'Search and quick connect',
        summary: 'Use the same field to find an existing host or start a connection with an expression such as ssh dev@example.com.',
        alt: 'Search and quick connect palette filtering saved hosts by the word edge',
        details: [
          detail('Live search', 'Match names, addresses, usernames and tags as you type. Narrow the list by group or protocol.'),
          detail('Saved matches', 'When protocol, address, port and specified username match, the app can reuse the saved login. Choose the host if several match.'),
          detail('A new address', 'Press Enter to open a prefilled host editor. Review the address and enter a credential before you save and connect.'),
        ],
      },
      zh: {
        title: '搜索与快捷连接',
        summary: '在同一个搜索框查找已保存的主机，或输入 ssh dev@example.com 这类连接命令。',
        alt: '搜索与快捷连接面板正按 edge 筛选已保存的主机',
        details: [
          detail('实时搜索', '输入时按名称、地址、用户名和标签筛选，也可以进一步限定分组或协议。'),
          detail('匹配已有主机', '协议、地址、端口和明确指定的用户名一致时，可复用已保存的登录凭据。匹配多台主机时可选择其中一台。'),
          detail('连接新地址', '按回车打开已预填连接信息的主机编辑器，确认地址并填写凭据，再保存并连接。'),
        ],
      },
    },
    {
      id: 'jump-host', shot: 'jump-host',
      doc: { en: 'docs/GETTING_STARTED.en.md#2-save-a-host', zh: 'docs/GETTING_STARTED.md' },
      en: {
        title: 'Jump hosts',
        summary: 'Reach a machine behind an SSH bastion. Save a route in the host editor, or select a temporary jump host for one session.',
        alt: 'The temporary jump host picker open over the legacy-db tab',
        details: [
          detail('Saved route', 'Use the host editor’s Jump host field to choose a saved SSH host. Each SSH hop has its own login and trust decision.'),
          detail('Temporary route', 'Choose an SSH host in the terminal’s temporary jump picker when the current connection needs a different route.'),
          detail('Remote desktops', 'Supported native RDP and VNC clients can use a saved SSH jump host. The last hop must be able to reach the target and allow TCP forwarding.'),
        ],
      },
      zh: {
        title: 'SSH 跳板',
        summary: '通过 SSH 跳板访问后端主机。可以在主机编辑器保存连接路径，也可以为单次会话临时选择跳板。',
        alt: 'legacy-db 标签中打开了临时跳板主机选择器',
        details: [
          detail('保存路径', '在主机编辑器的「跳板主机」字段选择一台已保存的 SSH 主机。每一跳都分别验证凭据和主机指纹。'),
          detail('临时路径', '当前连接需要走其他路径时，可从终端的临时跳板选择器选用一台 SSH 主机。'),
          detail('远程桌面', '支持此功能的原生 RDP 和 VNC 客户端也可使用已保存的 SSH 跳板。最后一跳需能访问目标，并允许 TCP 转发。'),
        ],
      },
    },
    {
      id: 'keychain', shot: 'keychain',
      doc: { en: 'docs/GETTING_STARTED.en.md#2-save-a-host', zh: 'docs/GETTING_STARTED.md' },
      en: {
        title: 'Keychain',
        summary: 'Keep SSH keys and reusable passwords in one place, then select an entry when setting up a host.',
        alt: 'The Atermius Keychain with credential type filters and saved entries',
        details: [
          detail('Credential list', 'Search by label and filter by passwords, keys or certificates. Each entry shows its username and the hosts that use it.'),
          detail('Keys and certificates', 'Import a private key and optionally attach its OpenSSH user certificate. The editor shows certificate principals and validity when available.'),
          detail('Known hosts', 'Manage remembered SSH host keys and check the fingerprint shown when trusting a new target.'),
        ],
      },
      zh: {
        title: '钥匙串',
        summary: '集中保存 SSH 密钥与可复用的密码，在配置主机时直接选择对应条目。',
        alt: 'Atermius 钥匙串页面显示凭据类型筛选和已保存的条目',
        details: [
          detail('凭据列表', '按名称搜索，按密码、密钥或证书筛选。每个条目会显示用户名和使用该凭据的主机。'),
          detail('私钥与用户证书', '可导入私钥并关联 OpenSSH 用户证书。证书带有主体与有效期时，编辑器会显示这些信息。'),
          detail('已知主机', '管理记住的 SSH 主机密钥，并在首次信任目标时核对提示中的指纹。'),
        ],
      },
    },
    {
      id: 'remote-desktop', shot: 'rdp', doc: 'docs/REMOTE-DESKTOP.md',
      en: {
        title: 'Remote desktop',
        summary: 'Open RDP or VNC in a session tab and use the remote screen, keyboard and pointer from the workspace.',
        alt: 'A remote desktop session open in an Atermius workspace tab',
        details: [
          detail('Display and input', 'Choose a resolution, attach to a supported split pane or expand to fullscreen. Clipboard and redirection options depend on the client and session.'),
          detail('Connection paths', 'Supported native builds can connect directly. In a browser, remote desktop uses the self-hosted service with Relay and a configured guacd gateway.'),
        ],
      },
      zh: {
        title: '远程桌面',
        summary: '在会话标签中打开 RDP 或 VNC，直接通过工作区查看远程画面并使用键盘和指针。',
        alt: 'Atermius 工作区标签中打开了远程桌面会话',
        details: [
          detail('显示与输入', '选择分辨率，在支持的客户端上分屏或全屏。剪贴板与资源重定向功能取决于客户端和会话方式。'),
          detail('连接路径', '支持的原生构建可以直连。浏览器使用已启用 Relay 并配置 guacd 网关的自托管服务。'),
        ],
      },
    },
    {
      id: 'desktop-setup', shot: 'desktop-setup', doc: 'docs/REMOTE-DESKTOP.md',
      en: {
        title: 'Remote desktop setup',
        summary: 'Save the address, login and connection options for each RDP or VNC host.',
        alt: 'The RDP host editor showing a sample address, the certificate fingerprint field and a jump host',
        details: [
          detail('Protocol and login', 'Choose RDP or VNC in the host editor. Check the port and save the login details required by the target, including the domain where applicable.'),
          detail('Certificate trust', 'When the RDP connection requires a certificate fingerprint, enter the SHA-256 fingerprint supplied by the server operator.'),
          detail('Connection options', 'Use the display and clipboard options supported by your client. For a supported native connection, select a saved SSH jump host if the target needs one.'),
        ],
      },
      zh: {
        title: '远程桌面配置',
        summary: '为每台 RDP 或 VNC 主机保存地址、登录信息和连接选项。',
        alt: 'RDP 主机编辑器显示演示地址、证书指纹栏和跳板主机',
        details: [
          detail('协议与登录', '在主机编辑器选择 RDP 或 VNC，检查端口，并保存目标要求的登录信息。使用域账号时一并填写域。'),
          detail('证书校验', 'RDP 连接需要证书指纹时，填入由服务器运维方提供的 SHA-256 指纹。'),
          detail('连接选项', '使用当前客户端支持的显示与剪贴板选项。目标需要跳板时，可在支持的原生连接中选用已保存的 SSH 跳板。'),
        ],
      },
    },
    {
      id: 'forwarding', shot: 'forwarding', doc: 'docs/FEATURES.md',
      en: {
        title: 'SSH forwarding',
        summary: 'Create reusable forwarding rules for a saved SSH host and start a tunnel when you need it.',
        alt: 'The Atermius SSH forwarding page with saved rules and status controls',
        details: [
          detail('Rule types', 'Choose local, remote or dynamic forwarding. Review the binding address, port and destination fields shown for the selected type.'),
          detail('Session controls', 'Start or stop a saved rule and check its running state. The SSH server and the local OS determine which bindings the tunnel can use.'),
          detail('Platform support', 'Use a native client for local TCP listeners. A browser can store forwarding rules for use on a compatible client.'),
        ],
      },
      zh: {
        title: 'SSH 端口转发',
        summary: '为已保存的 SSH 主机创建可复用的转发规则，需要时再启动隧道。',
        alt: 'Atermius SSH 端口转发页面显示已保存的规则和状态操作',
        details: [
          detail('规则类型', '选择本地、远程或动态转发，查看所选类型对应的监听地址、端口和目标字段。'),
          detail('运行状态', '启动或停止已保存的规则，并查看运行状态。可用的绑定地址受 SSH 服务端策略与本机系统限制。'),
          detail('平台支持', '本地 TCP 监听需要原生客户端。浏览器里保存的规则可在兼容的客户端使用。'),
        ],
      },
    },
    {
      id: 'import', doc: 'docs/IMPORT_EXPORT.md',
      en: {
        title: 'Import and export',
        summary: 'Bring an existing host list into the active profile or Vault through Settings → Data and migration.',
        details: [
          detail('Choose a source', 'Import an OpenSSH config or bundle, compatible Termius CSV or unencrypted JSON, or an exported MobaXterm session list.'),
          detail('Review before saving', 'Check mapped hosts, groups, tags and credentials. The preview flags incomplete entries and fields the selected format cannot carry.'),
          detail('Desktop import', 'Windows and macOS can read an existing local Termius installation and add supported records to the current profile or Vault.'),
        ],
      },
      zh: {
        title: '导入与导出',
        summary: '通过「设置 → 数据与迁移」把已有主机列表导入当前本地配置或保险库。',
        details: [
          detail('选择来源', '支持 OpenSSH 配置或文件包、Termius 兼容 CSV 或未加密 JSON，以及导出的 MobaXterm 会话。'),
          detail('写入前预览', '核对主机、分组、标签与凭据的映射。预览会标出缺少信息的条目，以及所选格式无法承载的字段。'),
          detail('桌面端一键导入', 'Windows 和 macOS 可读取本机 Termius 安装中的可迁移条目，并导入当前配置或保险库。'),
        ],
      },
    },
  ]),

  work: group('terminal', {
    en: {
      label: 'Workspace',
      title: 'Keep the work in view.',
      intro: 'Run commands, move files and arrange the sessions you need for the task at hand.',
    },
    zh: {
      label: '工作区',
      title: '手头的工作，一处展开。',
      intro: '执行命令、传输文件，按任务把所需的会话并排摆好。',
    },
  }, [
    {
      id: 'terminal', shot: 'terminal', doc: 'docs/TERMINAL-SIDEBAR.md',
      en: {
        title: 'Terminal',
        summary: 'Open SSH and Telnet sessions in tabs. Highlights make errors, warnings, IP addresses and links easy to pick out of plain output.',
        alt: 'An SSH terminal showing color-coded service entries and network addresses',
        details: [
          detail('Output search', 'Use the SSH sidebar to search retained output, see the match count and jump between results.'),
          detail('Input history', 'After enabling Bash command capture for a host, use its sidebar to filter completed commands and insert a command at the cursor for review.'),
          detail('Scrollback', 'Native clients offer up to five million lines, subject to the storage limit. The browser keeps a smaller compressed history in memory.'),
          detail('Pane menu', 'Open host properties, file transfer or available forwarding actions. Disconnect and reconnect from the same tab.'),
        ],
      },
      zh: {
        title: '终端',
        summary: '用标签打开 SSH 和 Telnet 会话。终端会为普通输出中的错误、警告、IP 地址和链接着色，方便扫读日志。',
        alt: 'SSH 终端显示不同颜色的服务日志和网络地址',
        details: [
          detail('搜索输出', '在 SSH 侧栏中搜索保留的输出，查看匹配数量并跳到上一处或下一处。'),
          detail('输入历史', '为主机开启 Bash 命令记录后，可在侧栏筛选已完成的命令，将选中的命令填到光标处检查。'),
          detail('回滚缓冲', '原生客户端可选最多 500 万行，实际保留量受存储上限约束。浏览器把较少的压缩历史保存在内存中。'),
          detail('窗格菜单', '查看主机属性、打开文件传输或管理可用的转发操作。也可在同一标签内断开和恢复连接。'),
        ],
      },
    },
    {
      id: 'files', shot: 'files', doc: 'docs/FEATURES.md#files--文件',
      en: {
        title: 'File transfer',
        summary: 'Open Files from Home or a session menu, choose a host and switch into an SFTP or SCP tab.',
        alt: 'SFTP file browser with a remote directory listing, modification dates and file sizes',
        details: [
          detail('Browse and search', 'Click an item to select it and double-click to open it. The path bar tracks your location and search filters the current folder.'),
          detail('Transfer controls', 'Upload with the file picker or by dragging into a supported client. Watch progress in the activity bar and cancel a transfer if needed.'),
          detail('SCP by path', 'Use an explicit remote path to transfer a file when the host only supports SCP.'),
        ],
      },
      zh: {
        title: '文件传输',
        summary: '从主页或会话菜单打开「文件」，选择主机，再进入 SFTP 或 SCP 标签。',
        alt: 'SFTP 文件浏览器显示远程目录、修改时间和文件大小',
        details: [
          detail('浏览与搜索', '单击选中，双击打开。路径栏显示当前位置，搜索框按文件名筛选当前目录。'),
          detail('查看传输', '可通过文件选择器上传，也可拖入支持的客户端。活动栏显示传输进度，并提供取消操作。'),
          detail('按路径使用 SCP', '主机只提供 SCP 时，可填写明确的远程路径来上传或下载文件。'),
        ],
      },
    },
    {
      id: 'split', shot: 'split', doc: 'docs/FEATURES.md#preview-and-switch-tabs--预览与切换标签',
      en: {
        title: 'Split panes and window sets',
        summary: 'Keep a command prompt, logs and file views side by side. Save the arrangement as a window set to open it again from Home.',
        alt: 'An Atermius tab split into four terminal panes, two by two',
        details: [
          detail('Split and resize', 'Use the pane handle to split horizontally or vertically. Drag the divider to give the focused session more space.'),
          detail('Preview and switch', 'Hover a row in the stacked-tabs menu to preview it, or touch and hold to see a thumbnail on a touchscreen.'),
          detail('Saved sets', 'Choose Save window set to keep the arrangement. On supported desktop platforms, move a session into its own system window.'),
        ],
      },
      zh: {
        title: '分屏与窗口组合',
        summary: '将命令行、日志和文件视图并排放置。把布局保存为窗口组合，下次从主页重新打开。',
        alt: 'Atermius 标签中按两行两列打开四个终端窗格',
        details: [
          detail('拆分与缩放', '从窗格控制条选择左右或上下分屏。拖动分隔线，为正在操作的会话腾出更多空间。'),
          detail('预览与切换', '在重叠标签菜单中将鼠标停在某一行即可预览。触屏上长按列表项可查看缩略图。'),
          detail('恢复布局', '选择「保存窗口组合」即可保留布局。支持的桌面端还可把会话移到独立系统窗口。'),
        ],
      },
    },
    {
      id: 'snippets', shot: 'snippets', doc: 'docs/TERMINAL-SIDEBAR.md',
      en: {
        title: 'Command snippets',
        summary: 'Save recurring commands and scripts so the next routine check starts with a reviewed command.',
        alt: 'The command snippets page showing saved operational commands and their actions',
        details: [
          detail('Snippet library', 'Give commands a name and tag. Keep plain scripts and structured commands with parameters in the same library.'),
          detail('In a terminal', 'Choose a parameter-free single-line Bash snippet in the SSH sidebar to insert it at the cursor. Press Enter when you are ready to run it.'),
          detail('Run review', 'For supported structured commands, review the command, selected host and parameter values before running.'),
        ],
      },
      zh: {
        title: '命令片段',
        summary: '把重复使用的排查命令和脚本保存下来，下次检查时调出并核对即可使用。',
        alt: '命令片段页面显示已保存的运维命令及其操作',
        details: [
          detail('片段列表', '用名称和标签整理命令。同一列表可保存普通脚本和带参数的结构化命令。'),
          detail('在终端中使用', '在 SSH 侧栏选择不带参数的单行 Bash 片段，应用会将它填入光标处，检查后按回车执行。'),
          detail('运行前核对', '执行支持的结构化命令前，可以确认命令、选中的主机和参数值。'),
        ],
      },
    },
    {
      id: 'session-logs', shot: 'session-logs',
      doc: { en: 'docs/TROUBLESHOOTING.en.md', zh: 'docs/TROUBLESHOOTING.md' },
      en: {
        title: 'Connection logs',
        summary: 'Open Logs to see which sessions connected, how long they ran and where a connection failed.',
        alt: 'Atermius connection logs with session status filters and journal entries',
        details: [
          detail('Journal', 'Search by host or endpoint and filter by active, failed or closed sessions. Open a row for its protocol, timestamps and failure reason.'),
          detail('Optional transcripts', 'Turn on recording to keep terminal output from subsequently opened sessions. The transcript can include text echoed by the remote host.'),
          detail('Storage', 'The local profile keeps an encrypted connection journal on the device. The account workspace keeps the journal in memory until lock.'),
        ],
      },
      zh: {
        title: '连接日志',
        summary: '在「日志」里查看哪些会话已连接、持续了多久，以及连接失败的原因。',
        alt: 'Atermius 连接日志显示会话状态筛选与日志条目',
        details: [
          detail('连接记录', '按主机或端点搜索，筛选活动、失败或已关闭的会话。打开条目可查看协议、时间和失败原因。'),
          detail('可选终端记录', '启用记录后，新打开的会话可保留终端显示的输出，其中可能包含远程主机回显的文字。'),
          detail('保存位置', '本地配置在当前设备上加密保存连接日志。账户工作区的连接日志留在内存中，锁定后清除。'),
        ],
      },
    },
    {
      id: 'appearance', shot: 'settings-theme', doc: 'docs/FEATURES.md#terminal-keyword-highlighting--终端关键词高亮',
      en: {
        title: 'Appearance and settings',
        summary: 'Preview terminal color schemes and set the app’s appearance independently of your terminal palette.',
        alt: 'Settings showing a gallery of terminal palettes with color swatches and previews',
        details: [
          detail('Color schemes', 'Compare terminal palettes in the preview gallery. The interface accent has its own setting.'),
          detail('Terminal preferences', 'Adjust scrollback and keyword highlighting. Edit the word list or color for an existing category, or add your own group.'),
          detail('Workspace preferences', 'Find tab behavior, connection options and language in Settings. The interface has English, Chinese, Japanese and Russian catalogs.'),
        ],
      },
      zh: {
        title: '个性化与设置',
        summary: '在设置中预览终端配色。应用界面的强调色可以独立调整。',
        alt: '设置中的终端配色图库，显示色板和预览示例',
        details: [
          detail('配色方案', '在预览图库中对比终端配色，应用强调色另有单独的设置。'),
          detail('终端偏好', '调整回滚缓冲和关键词高亮。可编辑现有分类的词表和颜色，也可添加自己的分组。'),
          detail('工作区偏好', '在设置中查找标签行为、连接选项与语言。界面提供中文、英文、日文和俄文。'),
        ],
      },
    },
    {
      id: 'console', doc: 'docs/LOCAL-SHELL.md',
      en: {
        title: 'Local shell and serial console',
        summary: 'Open a local shell or connect to serial hardware from the workspace’s Add menu on a supported device.',
        details: [
          detail('Desktop shell', 'On Windows, macOS or Linux, choose an installed shell and its starting directory. It runs in its own terminal tab or pane.'),
          detail('Serial console', 'Select a COM port on Windows, a serial device on macOS or an approved USB-to-serial adapter on Android. Set the baud rate before opening.'),
          detail('Saved layouts', 'A window set can retain the shell choice and starting directory, or a saved serial port and baud rate.'),
        ],
      },
      zh: {
        title: '本机终端与串口',
        summary: '在支持的设备上，从工作区「添加」菜单打开本机 Shell 或连接串口设备。',
        details: [
          detail('桌面 Shell', 'Windows、macOS 或 Linux 上可选择已安装的 Shell 和起始目录，在独立终端标签或窗格中运行。'),
          detail('串口 Console', '选择 Windows 的 COM 端口、macOS 串口设备，或 Android 上已授权的 USB 转串口适配器，设置波特率后打开。'),
          detail('保存布局', '窗口组合可以保留 Shell 类型和起始目录，也可以保留串口设备与波特率。'),
        ],
      },
    },
    {
      id: 'mobile', shot: 'mobile-home', doc: 'docs/FEATURES.md',
      en: {
        title: 'Phones and tablets',
        summary: 'Use the workspace on a small screen with the native Android and iOS apps or the browser workspace on your server.',
        alt: 'The Atermius browser workspace displayed at a phone-sized viewport',
        details: [
          detail('Compact navigation', 'Search saved hosts, open a session, then switch between tabs using the compact tab selector when space is limited.'),
          detail('Touch controls', 'Touch and hold to preview a tab. On Android remote desktop, switch between touch and pointer modes and open the soft keyboard from the session controls.'),
          detail('Cross-device access', 'Sign in to the same service and unlock the same Vault to pick up synchronized hosts and credentials on another device.'),
        ],
      },
      zh: {
        title: '手机与平板',
        summary: '可通过 Android 或 iOS 原生应用管理主机，也可在小屏幕浏览器里访问自托管工作区。',
        alt: '以手机视口宽度显示的 Atermius 浏览器工作区',
        details: [
          detail('紧凑导航', '搜索已保存的主机并打开会话。空间不足时，通过紧凑标签选择器切换会话。'),
          detail('触控操作', '长按标签可预览。Android 远程桌面的会话控件提供触摸与指针模式切换，也可打开软键盘。'),
          detail('跨设备使用', '在另一台设备登录同一服务并解锁同一个保险库，即可使用已同步的主机与凭据。'),
        ],
      },
    },
  ]),

  cloud: group('cloud', {
    en: {
      label: 'Sync and sharing',
      title: 'Keep access under your control.',
      intro: 'Choose where your data lives, bring your workspace to another device and decide who can use each connection.',
    },
    zh: {
      label: '同步与协作',
      title: '数据与访问，由你掌控。',
      intro: '选择资料保存的位置，在不同设备上接续工作，并决定每条连接可以分享给谁。',
    },
  }, [
    {
      id: 'signin', shot: 'signin',
      doc: { en: 'docs/GETTING_STARTED.en.md#1-choose-where-your-data-lives', zh: 'docs/GETTING_STARTED.md' },
      en: {
        title: 'Local profile or server account',
        summary: 'Keep an encrypted profile on one native device, or sign in to a self-hosted account to use a synchronized Vault.',
        alt: 'The first-run browser page for creating an owner account and private Vault',
        details: [
          detail('On this device', 'Open a local profile in the native app to save host and credential data on that device and connect directly to your target.'),
          detail('On your server', 'The browser signs in to the instance that serves it. On a native client, connect to your instance’s HTTPS address.'),
          detail('First setup', 'Create the owner account with the operator’s one-time bootstrap token and keep the account recovery material somewhere accessible independently of the device.'),
        ],
      },
      zh: {
        title: '本地配置与服务端账号',
        summary: '在原生客户端将资料加密保留在一台设备上，或登录自托管账号使用同步保险库。',
        alt: '浏览器首次设置页面，用于创建所有者账号和私人保险库',
        details: [
          detail('仅在此设备使用', '在原生应用打开本地配置，把主机和凭据保存在当前设备，并直接连接目标主机。'),
          detail('使用自己的服务端', '浏览器登录提供此网页的实例。原生客户端可填写实例的 HTTPS 地址。'),
          detail('初始化', '使用运维方的一次性初始化令牌创建所有者账号，并将账号恢复材料保存在即使更换设备也能访问的位置。'),
        ],
      },
    },
    {
      id: 'sync', shot: 'sync',
      doc: { en: 'docs/CREDENTIAL-VISIBILITY.md', zh: 'docs/CREDENTIAL-VISIBILITY.zh-CN.md' },
      en: {
        title: 'Encrypted sync and devices',
        summary: 'Supported Vault records are encrypted on your device before upload, then unlocked on authorized devices.',
        alt: 'The Atermius Sync settings showing the sync status, the open Vault, the last successful sync and a Sync now button',
        details: [
          detail('Sync status', 'See whether records are waiting to upload and when the last sync succeeded. Choose Sync now when you need it.'),
          detail('Vaults and devices', 'Switch between available Vaults from the workspace menu. Account settings are where you review connected devices and revoke lost ones.'),
          detail('Credential visibility', 'Accounts are private by default. On supported deployments, an administrator can enable a visible, audited mode. Your account screen shows which policy applies.'),
        ],
      },
      zh: {
        title: '加密同步与设备',
        summary: '支持同步的保险库记录先在设备端加密，再上传并在获授权的设备上解锁。',
        alt: 'Atermius 同步设置显示同步状态、当前保险库、上次成功同步时间和立即同步按钮',
        details: [
          detail('同步状态', '查看待上传记录与最近成功同步的时间。需要时可点「立即同步」。'),
          detail('保险库与设备', '从工作区菜单切换可用的保险库。在账号设置查看已连接设备，并撤销丢失设备的访问。'),
          detail('凭据可见性', '账号默认设为私密模式。支持此功能的部署可由管理员启用可查看且有审计记录的模式。账号页面会显示当前采用的策略。'),
        ],
      },
    },
    {
      id: 'recovery', doc: 'docs/DATA-AND-RECOVERY.md',
      en: {
        title: 'Version history and recovery',
        summary: 'Review earlier edits to a synchronized record and recover from an accidental change or deletion.',
        details: [
          detail('Version history', 'Open the history from a host’s menu or editor to see which device made each change, when it happened and which fields differ.'),
          detail('Review a restore', 'Compare the previous and current values before confirming. For credential fields, the comparison shows whether the value changed and keeps the value masked.'),
          detail('Recycle bin and archives', 'Restore eligible deleted records before their displayed deadline. Use an encrypted portable archive for recovery to its original server space and Vault.'),
        ],
      },
      zh: {
        title: '版本历史与恢复',
        summary: '查看同步记录的早期版本，需要时可恢复误改或误删的数据。',
        details: [
          detail('版本历史', '从主机菜单或编辑器打开历史，查看修改时间、修改设备和变更字段。'),
          detail('恢复前比对', '确认前可对比旧值与当前值。凭据字段只提示是否发生变化，具体值会继续遮蔽。'),
          detail('回收站与归档', '在显示的恢复期限内恢复符合条件的记录。加密便携归档可用于恢复到原服务空间和保险库。'),
        ],
      },
    },
    {
      id: 'team-vaults',
      doc: { en: 'docs/SHARING.en.md#team-vaults', zh: 'docs/SHARING.md#团队仓库' },
      en: {
        title: 'Organizations and team Vaults',
        summary: 'Share a host with a registered teammate or put a collection of connections in a team Vault for ongoing use.',
        details: [
          detail('People and roles', 'Open Organizations in Account settings, add members or teams, and choose Viewer or Editor access.'),
          detail('Device approval', 'Verify each recipient’s device fingerprint and deliver the encrypted Vault key before they can open it.'),
          detail('Move or copy hosts', 'Choose Put in Vault from a host menu. Review the credentials, trusted host keys and jump hosts that the target Vault will need.'),
        ],
      },
      zh: {
        title: '组织与团队保险库',
        summary: '把单台主机分享给已注册的同事，或将一组连接放入团队保险库供长期协作。',
        details: [
          detail('成员与角色', '从账号设置打开组织，添加成员或团队，并分配查看者或编辑者权限。'),
          detail('设备确认', '核对接收方的设备指纹并交付加密保险库密钥后，对方即可打开保险库。'),
          detail('移动或复制主机', '从主机菜单选择放入保险库，检查目标保险库需要一并保存的凭据、已信任的主机密钥和跳板。'),
        ],
      },
    },
    {
      id: 'guest-links',
      doc: { en: 'docs/SHARING.en.md#temporary-browser-links', zh: 'docs/SHARING.md#临时浏览器链接' },
      en: {
        title: 'Temporary browser links',
        summary: 'Give a visitor time-limited SSH or RDP access to a single host through your configured sharing gateway.',
        details: [
          detail('Link policy', 'Set the start time, expiry and connection limits in the host’s Share dialog. Choose read-only and clipboard settings for the session.'),
          detail('Guest flow', 'The visitor opens the URL, chooses Continue and then Connect. They can join from a supported browser without an account.'),
          detail('Owner controls', 'Inspect activity, end a session or pause, revoke and rotate the link. The trusted gateway can read the session and briefly use the target login.'),
        ],
      },
      zh: {
        title: '临时浏览器链接',
        summary: '通过已配置的分享网关，为访客授予对单台主机的限时 SSH 或 RDP 访问。',
        details: [
          detail('链接策略', '在主机的分享对话框设置开始时间、到期时间和连接次数上限，并选择只读和剪贴板策略。'),
          detail('访客入口', '访客在支持的浏览器打开链接，依次选择「继续」与「连接」，无需注册账号。'),
          detail('所有者控制', '查看访问活动、结束会话、暂停或撤销链接，也可更换链接密钥。受信网关能读取会话并临时使用目标登录凭据。'),
        ],
      },
    },
    {
      id: 'cloud-ssh', doc: 'docs/FEATURES.md#server-sync-ssh--服务端同步-ssh',
      en: {
        title: 'Cloud SSH windows',
        summary: 'Run a supported SSH terminal on your server and rejoin the same live session from a second device.',
        details: [
          detail('Open from cloud', 'On a SQLite server with Cloud SSH enabled, set a host’s Connection source to Server, or choose Connect via cloud from its menu for one session.'),
          detail('Resume on another device', 'Home lists hosts with running cloud windows first. Open one from another device signed in to the same account and Vault to recover its current screen.'),
          detail('End the shared session', 'Closing a local tab leaves the session running on the server. To end it for all devices, expand the pane’s white handle and choose End SSH.'),
        ],
      },
      zh: {
        title: '云端 SSH 窗口',
        summary: '把受支持的 SSH 会话运行在自托管服务端，然后用第二台设备接回同一个运行中的终端。',
        details: [
          detail('从云端打开', '在启用了云端 SSH 的 SQLite 服务端上，把主机的「连接来源」设为「服务器」，或在主机菜单里选「通过云端连接」单次使用。'),
          detail('在另一台设备接续', '有云端窗口在运行的主机排在主页最前。在另一台已登录同一账号并解锁同一保险库的设备上打开窗口，即可恢复当前画面。'),
          detail('结束会话', '关闭本地标签后，服务端会话继续运行。展开窗格顶部的小白条，点「结束 SSH」可结束所有设备共享的会话。'),
        ],
      },
    },
    {
      id: 'admin', shot: 'admin',
      doc: { en: 'docs/install/server.en.md#7-update-back-up-and-diagnose', zh: 'docs/install/server.md' },
      en: {
        title: 'Administration',
        summary: 'Instance administrators can open a separate console from the workspace to manage the service and its accounts.',
        alt: 'Atermius admin console open to the Users table and invitation management',
        details: [
          detail('Users and invitations', 'Search account rows, review status, manage sessions and issue or revoke instance invitations.'),
          detail('Policies and operations', 'Use the console to review service health, Vault limits, backups and audit activity. Available settings depend on the server deployment.'),
          detail('Workspace agents', 'With the workspace hub configured, use the admin tools to register machines that connect outward to the hub and manage their workspaces.'),
        ],
      },
      zh: {
        title: '管理控制台',
        summary: '实例管理员可从工作区打开独立的管理控制台，管理服务运行和实例账号。',
        alt: 'Atermius 管理控制台的用户表格和账号邀请管理',
        details: [
          detail('用户与邀请', '搜索账号、查看状态、管理会话，并创建或撤销实例邀请。'),
          detail('策略与运维', '查看服务健康、保险库限额、备份与审计活动。可用设置取决于服务端部署方式。'),
          detail('工作区 Agent', '配置工作区 Hub 后，管理员可登记主动连入 Hub 的设备，并管理相应的工作区。'),
        ],
      },
    },
    {
      id: 'self-host',
      doc: { en: 'docs/install/server.en.md', zh: 'docs/install/server.md' },
      en: {
        title: 'Deploy your own server',
        summary: 'Set up Atermius Server with Docker Compose, then choose which clients and connection paths the instance should support.',
        details: [
          detail('API or browser access', 'Deploy the API for native clients. Add the Web overlay for a same-origin browser client, and add an HTTPS edge when other devices need to reach it.'),
          detail('Create the instance owner', 'Set the public origin and administrator email. Generate the database key for the default encrypted SQLite setup, then use the one-time bootstrap token to create the first account.'),
          detail('Enable connection services', 'Enable Relay for signed-in browser SSH and SFTP. Add guacd for browser remote desktops, and configure the sharing gateway to issue temporary guest links.'),
        ],
      },
      zh: {
        title: '部署自己的服务端',
        summary: '用 Docker Compose 搭建 Atermius Server，按需要启用浏览器访问和各类连接服务。',
        details: [
          detail('选择 API 或网页端', '为原生客户端部署 API。叠加 Web 配置可在同一来源提供网页端，供其他设备访问时再配置 HTTPS 入口。'),
          detail('创建实例管理员', '设置公开访问地址和管理员邮箱。为默认的 SQLite 加密配置生成数据库密钥，再用一次性初始化令牌创建首个账号。'),
          detail('启用连接服务', '开启 Relay 后，登录的网页用户可以连接 SSH 和 SFTP。按需添加 guacd 支持浏览器远程桌面，并配置分享网关来签发限时访客链接。'),
        ],
      },
    },
    {
      id: 'mcp', doc: 'docs/MCP.md',
      en: {
        title: 'AI and MCP',
        summary: 'Connect a trusted AI client to the workspace by enabling the optional MCP listener in a supported native app.',
        details: [
          detail('Enable and scope access', 'In Settings → AI / MCP, start the listener and review which hosts and capabilities the client can use.'),
          detail('Activity', 'The AI activity panel lists recent calls, their target and result. Select an entry to return to its session. On iPhone, recent calls appear in Settings.'),
          detail('Stop access', 'Stop the listener from Settings or the activity panel. Rotate the local token to revoke the old token.'),
        ],
      },
      zh: {
        title: 'AI 与 MCP',
        summary: '在支持的原生应用中按需开启 MCP 监听，让受信任的 AI 客户端接入工作区。',
        details: [
          detail('开启与授权', '在「设置 → AI / MCP」启动监听，检查该客户端可以操作的主机和功能范围。'),
          detail('查看活动', 'AI 活动面板展示最近调用的目标和结果，可从条目跳回对应会话。iPhone 可在设置中查看最近调用。'),
          detail('结束访问', '可在设置或活动面板停止监听。更新本机令牌后，原令牌即失效。'),
        ],
      },
    },
  ]),

  files: group('folder', {
    en: {
      label: 'Files',
      title: 'Find the log. Send the fix.',
      intro: 'Browse a remote project, deliver a local file to the right folder, and keep track of the transfer from the workspace.',
    },
    zh: {
      label: '文件传输',
      title: '找到日志，把修复文件送到位。',
      intro: '浏览远端项目目录，把本机文件传到指定位置，并在工作区查看进度。',
    },
  }, [
    {
      id: 'browse', shot: 'files', doc: 'docs/FEATURES.md#files--文件',
      en: {
        title: 'Find the right file on a remote host',
        summary: 'Open SFTP from a saved host or the session you are already working in. Search the current directory if you know part of the filename.',
        alt: 'Atermius SFTP file browser showing a directory listing with sizes and modification dates',
        details: [
          detail('Use the session in front of you', 'Open Files from the host or session menu. Atermius can reuse an existing connection for the same host.'),
          detail('Read the directory at a glance', 'Use the path bar to track your location and compare sizes and modification dates before downloading.'),
          detail('Open or go back', 'Press Enter to open the selected item. Backspace or Alt+↑ goes up one directory.'),
        ],
      },
      zh: {
        title: '从远程主机找出要用的文件',
        summary: '从已保存的主机或当前会话打开 SFTP。记得文件名的一部分时，可以直接搜索当前目录。',
        alt: 'Atermius SFTP 文件浏览器显示目录列表、文件大小和修改时间',
        details: [
          detail('从眼前的会话打开', '在主机或会话菜单中打开「文件」。同一台主机已有连接时，Atermius 可以复用该连接。'),
          detail('辨认文件版本', '通过路径栏确认当前位置，下载前比较文件大小与修改时间。'),
          detail('打开或返回', '按 Enter 打开选中项。按 Backspace 或 Alt+↑ 返回上一级。'),
        ],
      },
    },
    {
      id: 'upload-to-folder', doc: 'docs/FEATURES.md#files--文件',
      en: {
        title: 'Drop an upload into the right folder',
        summary: 'On desktop and web, drag a local file onto a remote folder row to upload it there. Drop on the file list to use the current directory.',
        details: [
          detail('Go one level deeper', 'Hold the item over a folder row for about a second to open that folder while you drag.'),
          detail('Choose a local file', 'Use the upload picker when a drag would hide the destination or is unavailable on your device.'),
          detail('Watch the queue', 'The activity bar shows progress and provides a cancel action for an active transfer.'),
        ],
      },
      zh: {
        title: '把上传文件拖进目标文件夹',
        summary: '在桌面端和网页端，把本机文件拖到远端文件夹行就会传到该处。放在列表空白处则会传到当前目录。',
        details: [
          detail('一路进入子目录', '拖着文件悬停在目录上约一秒即可打开该目录，再继续选择下一级。'),
          detail('也可以直接选文件', '拖动时看不清目标位置，或设备不支持拖入时，可以使用文件选择器上传。'),
          detail('看清传到哪里了', '活动栏显示进度，可取消正在进行的传输。'),
        ],
      },
    },
    {
      id: 'scp-path', doc: 'docs/FEATURES.md#files--文件',
      en: {
        title: 'Transfer by path when SFTP is unavailable',
        summary: 'If the server offers SCP without SFTP directory browsing, choose SCP for that host and supply the exact remote path.',
        details: [
          detail('Download a known file', 'Use the file tab’s operations menu, enter the remote filename with its path, then choose where to save it.'),
          detail('Upload to a specific destination', 'Choose the local file and enter its intended remote path in the upload dialog.'),
        ],
      },
      zh: {
        title: '服务器没有 SFTP 时，用路径传文件',
        summary: '如果服务器提供 SCP，但无法通过 SFTP 浏览目录，可以为这台主机选择 SCP，再填写确切的远端路径。',
        details: [
          detail('下载已知文件', '在文件标签的操作菜单选择下载，填写包含文件名的远端路径，再选择保存位置。'),
          detail('上传到指定位置', '选好本机文件后，在上传对话框填写目标远端路径。'),
        ],
      },
    },
    {
      id: 'open-elsewhere', doc: 'docs/FEATURES.md#files--文件',
      en: {
        title: 'Bring a remote file into another app',
        summary: 'Open a file from the listing, or drag it out of Atermius on supported platforms to hand it to another app.',
        details: [
          detail('Open from the list', 'Double-click to open. In the browser, text files open in the editor and other file types download.'),
          detail('Hand it off on desktop', 'On Windows, macOS and Linux, drag the item beyond the file workspace and drop it into a receiving app.'),
          detail('Share from a touch device', 'Press and hold an item, then move your finger to drag. Android hands folders off as ZIP files. The iOS format depends on whether the receiving app accepts folders.'),
        ],
      },
      zh: {
        title: '把远程文件交给手边的应用',
        summary: '在列表中打开文件，或在支持的平台把文件拖出 Atermius，定向交给另一个应用。',
        details: [
          detail('从列表打开', '双击即可打开文件。网页端的文本文件会在编辑器中打开，其他类型会下载。'),
          detail('桌面端拖出', '在 Windows、macOS 或 Linux 上，将条目拖出文件工作区，放到接收应用中。'),
          detail('触屏端拖出', '按住条目，再移动手指开始拖动。Android 以 ZIP 交付文件夹。iOS 的交付形式取决于接收应用是否支持文件夹。'),
        ],
      },
    },
  ]),

  desktop: group('monitor', {
    en: {
      label: 'Remote desktop',
      title: 'See the screen behind the server.',
      intro: 'Choose how to reach a Windows desktop or VNC display, set up its identity and size, then work in a tab suited to your device.',
    },
    zh: {
      label: '远程桌面',
      title: '直接看到服务器那头的屏幕。',
      intro: '为 Windows 桌面或 VNC 选择连接路径，确认目标身份和显示尺寸，再从当前设备打开会话。',
    },
  }, [
    {
      id: 'connection', shot: 'desktop-setup', doc: 'docs/REMOTE-DESKTOP.md#选择连接路径',
      en: {
        title: 'Choose a route to the remote screen',
        summary: 'Save an RDP or VNC host with its actual address and login. Atermius keeps the connection settings with that host.',
        alt: 'Atermius remote desktop host editor showing the server address, the certificate fingerprint field and an SSH jump host',
        details: [
          detail('Native connection', 'Use direct RDP on supported builds with the matching engine, or the native VNC implementation on a supported client.'),
          detail('Through an SSH jump host', 'Select a saved SSH jump host in the native host editor. The last hop needs to reach the desktop and allow TCP forwarding.'),
          detail('From the browser', 'A signed-in browser workspace uses a self-hosted service configured with Relay and a guacd gateway.'),
        ],
      },
      zh: {
        title: '为远端屏幕选一条连接路径',
        summary: '使用实际地址与登录信息保存 RDP 或 VNC 主机，连接设置会随这台主机保留。',
        alt: 'Atermius 远程桌面主机编辑器显示服务器地址、证书指纹栏和 SSH 跳板主机',
        details: [
          detail('原生直连', '在带有配套引擎的构建上直连 RDP，或在支持的原生客户端使用内置 VNC。'),
          detail('经过 SSH 跳板', '在原生主机编辑器中选择已经保存的 SSH 跳板。最后一跳需要能访问目标，并允许 TCP 转发。'),
          detail('从浏览器连接', '登录自托管网页工作区后，通过服务端配置的 Relay 和 guacd 网关连接。'),
        ],
      },
    },
    {
      id: 'identity', doc: 'docs/REMOTE-DESKTOP.md#证书与登录',
      en: {
        title: 'Confirm which desktop you reached',
        summary: 'Keep the RDP certificate fingerprint with the host. When a supported native engine asks for trust, compare the shown SHA‑256 fingerprint with a trusted source.',
        details: [
          detail('Save the expected fingerprint', 'Enter the fingerprint provided by the administrator in the host editor.'),
          detail('Review a changed certificate', 'The confirmation shows the new fingerprint. Check that the change matches the intended desktop before saving it.'),
          detail('Set credentials in advance', 'For an RDP target that requires NLA, fill in the username, password and any required domain before connecting.'),
        ],
      },
      zh: {
        title: '确认连到的是哪台远程桌面',
        summary: '把 RDP 证书指纹随主机保存。支持的原生引擎提出信任请求时，先把显示的 SHA‑256 指纹与可信来源核对。',
        details: [
          detail('预先填写指纹', '可以在主机编辑器中录入管理员提供的证书指纹。'),
          detail('遇到证书变化时核对', '确认消息会显示新的指纹。先核对变更对应的是目标桌面，再保存。'),
          detail('先准备 NLA 登录信息', '如果 RDP 目标要求 NLA，连接前填写用户名、密码和必要的域。'),
        ],
      },
    },
    {
      id: 'display', doc: 'docs/REMOTE-DESKTOP.md#显示窗口与资源',
      en: {
        title: 'Fit the desktop to how you work',
        summary: 'Choose an automatic, preset or custom display size in the host editor, then use the window options supported by the current platform and engine.',
        details: [
          detail('Choose scaling or a new size', 'RDP live resizing depends on the remote display controls. VNC can request a new size after negotiating ExtendedDesktopSize, and also offers local fit or actual size.'),
          detail('Go fullscreen from the session', 'Use the remote desktop session menu to enter or exit fullscreen. Supported desktop clients also offer split panes or detached windows.'),
        ],
      },
      zh: {
        title: '让显示尺寸适合当前的工作方式',
        summary: '在主机编辑器选择自动、预设或自定义尺寸，再使用当前平台和引擎支持的窗口选项。',
        details: [
          detail('更改尺寸或本地缩放', 'RDP 实时调整取决于目标的显示控制能力。VNC 协商 ExtendedDesktopSize 后可以请求新尺寸，也提供本地适应或实际大小。'),
          detail('从会话切到全屏', '远程桌面会话菜单提供进入或退出全屏。支持的桌面客户端还可使用分屏或独立窗口。'),
        ],
      },
    },
    {
      id: 'input', doc: 'docs/REMOTE-DESKTOP.md#keyboard-pointer-and-fullscreen-controls',
      en: {
        title: 'Work with the keyboard and pointer you have',
        summary: 'When the desktop has focus, type into the remote machine. Adjust the input mode from the session controls when using a touch device.',
        details: [
          detail('Get to the local session menu', 'On Windows, Ctrl+Alt+Home opens the local menu while the remote desktop has keyboard focus.'),
          detail('Scroll and zoom', 'On supported trackpads, two fingers scroll the remote view and a pinch sends the zoom gesture as Ctrl plus wheel.'),
          detail('Switch touch modes', 'On Android, use the edge dock to open the keyboard or switch between direct touch and a relative pointer.'),
        ],
      },
      zh: {
        title: '用手头的键盘和指针操作',
        summary: '远程桌面获得焦点时，按键会发给远端。使用触屏设备时，可在会话控件中切换操作方式。',
        details: [
          detail('打开本机会话菜单', 'Windows 上，远程桌面拥有键盘焦点时，按 Ctrl+Alt+Home 打开本机会话菜单。'),
          detail('在远端滚动和缩放', '支持的触控板可用双指滚动。双指捏合会以 Ctrl 加滚轮的方式向远端发送缩放操作。'),
          detail('在 Android 切换触控方式', '用贴边控件打开键盘，或切换直接触摸与相对指针。'),
        ],
      },
    },
    {
      id: 'clipboard', doc: 'docs/REMOTE-DESKTOP.md#text-clipboard-sharing',
      en: {
        title: 'Move a line of text between desktops',
        summary: 'Enable Clipboard text for the host to use the text sharing supported by the connection. Direct Windows sessions can sync text in both directions.',
        details: [
          detail('Use the session menu for a specific paste', 'When you need to send the current text explicitly, use Paste in the remote desktop session menu.'),
          detail('Check the type of content', 'Text sharing is separate from sending or saving files. Clipboard formats and redirection options depend on the active connection and client.'),
        ],
      },
      zh: {
        title: '把一行文字带到远程桌面',
        summary: '为主机开启「剪贴板文本」，即可使用当前连接支持的文字共享。Windows 直连会话可双向同步文本。',
        details: [
          detail('从会话菜单主动粘贴', '需要明确发送当前文本时，在远程桌面会话菜单选择「粘贴」。'),
          detail('按内容类型选择操作', '文字共享与文件发送或保存使用不同入口。剪贴板格式和资源重定向取决于当前连接与客户端。'),
        ],
      },
    },
  ]),

  mobile: group('phone', {
    en: {
      label: 'Mobile',
      title: 'Make the next move from your phone.',
      intro: 'Find a saved host, switch sessions with your thumb, or use a tablet to give a remote desktop more room.',
    },
    zh: {
      label: '移动端',
      title: '离开电脑，也能接着处理。',
      intro: '在手机上找到主机、切换会话，或用平板给远程桌面腾出更多空间。',
    },
  }, [
    {
      id: 'hosts-on-the-go', shot: 'mobile-home',
      doc: { en: 'docs/GETTING_STARTED.en.md', zh: 'docs/GETTING_STARTED.md' },
      en: {
        title: 'Find your machine on a small screen',
        summary: 'Open the native Android or iOS client, or sign in to your self-hosted browser workspace. Search saved hosts and open the one you need.',
        alt: 'Atermius browser workspace at a phone-sized viewport showing the host search and host cards',
        details: [
          detail('Take favorite hosts with you', 'Use favorites and groups to shorten the list you search before opening a session.'),
          detail('Choose where your setup lives', 'Keep a local profile in the native app, or unlock a synchronized Vault in an account workspace.'),
        ],
      },
      zh: {
        title: '在小屏上快速找到主机',
        summary: '打开 Android 或 iOS 原生客户端，或登录自托管网页工作区。搜索已保存的主机，再打开需要的会话。',
        alt: 'Atermius 网页工作区在手机宽度下显示主机搜索和主机卡片',
        details: [
          detail('把常用主机放在手边', '通过收藏与分组缩小查找范围，再打开所需会话。'),
          detail('决定资料存放位置', '可以在原生应用使用本地配置，也可以在账号工作区解锁同步的保险库。'),
        ],
      },
    },
    {
      id: 'touch-tabs', doc: 'docs/FEATURES.md#preview-and-switch-tabs--预览与切换标签',
      en: {
        title: 'Preview a tab before switching',
        summary: 'The compact tab selector keeps open sessions reachable on a narrow screen. Use touch gestures to look at a session or arrange it in a pane.',
        details: [
          detail('Take a quick look', 'Press and hold a row in the tab list to preview its thumbnail. Release to dismiss it and tap a row to switch.'),
          detail('Split on Android or iOS', 'Pull a tab down out of the scrolling strip, then drag to a highlighted pane edge to place it beside another session.'),
        ],
      },
      zh: {
        title: '先预览，再切换标签',
        summary: '紧凑标签选择器让窄屏上的会话触手可及。用触控手势快速查看会话，或把它放进分屏。',
        details: [
          detail('先看一眼', '长按标签列表中的一行可预览缩略图，松手收起。轻点对应行即可切换。'),
          detail('在 Android 或 iOS 上分屏', '向下拉起滚动栏中的标签，再拖向高亮的窗格边缘，使其与另一会话并排。'),
        ],
      },
    },
    {
      id: 'remote-input', doc: 'docs/REMOTE-DESKTOP.md#keyboard-pointer-and-fullscreen-controls',
      en: {
        title: 'Use a remote desktop with your thumbs',
        summary: 'Android remote desktop sessions keep keyboard and pointer options together in a movable dock at the edge of the pane.',
        details: [
          detail('Point or touch directly', 'Tap the mode button to switch between direct touch and a relative touchpad. Move the dock if it covers the part of the screen you need.'),
          detail('Open keys for shortcuts', 'The keyboard button shows the system keyboard and a special-key bar with Ctrl, Alt, Shift and Win.'),
          detail('Pick how to type', 'Use input method mode to compose text, or direct key mode to send Latin keys as you type.'),
        ],
      },
      zh: {
        title: '用手机也能操作远程桌面',
        summary: 'Android 远程桌面的窗格边缘有一组可移动的控件，集中管理键盘和指针。',
        details: [
          detail('选择指针或直接触摸', '点模式按钮切换直接触摸与相对触控板。控件遮住要操作的区域时，可以把它拖开。'),
          detail('调出组合键', '键盘按钮同时打开系统键盘和特殊键栏，可以使用 Ctrl、Alt、Shift 与 Win。'),
          detail('按任务选择输入模式', '输入法模式适合组词，直接按键模式会立即发送拉丁键盘按键。'),
        ],
      },
    },
    {
      id: 'keep-in-sync', shot: 'sync', doc: 'docs/MOBILE-PUSH.md',
      en: {
        title: 'Pick up your setup on another device',
        summary: 'Sign in to the same self-hosted instance and unlock the appropriate Vault to use synchronized hosts and settings.',
        alt: 'Atermius sync settings showing the current sync status and available controls',
        details: [
          detail('Check what reached the server', 'The sync screen shows pending changes and the most recent successful sync. Trigger a manual sync when you need it.'),
          detail('Enable an optional mobile hint', 'With a configured client and server, enable background sync hints in Settings. The push message carries a generic sync hint. Vault decryption takes place after unlock.'),
        ],
      },
      zh: {
        title: '换台设备，接着用原来的配置',
        summary: '登录同一个自托管实例并解锁对应保险库，即可使用已经同步的主机和设置。',
        alt: 'Atermius 同步设置页面显示当前同步状态和可用操作',
        details: [
          detail('确认哪些变更已同步', '同步页面会显示排队中的变更和最近一次成功同步。需要时可以手动发起同步。'),
          detail('按需开启移动端同步提示', '客户端和服务端都已配置时，可在设置中开启后台同步提示。推送只携带通用同步提示，保险库在解锁后解密。'),
        ],
      },
    },
  ]),

  mcp: group('terminal', {
    en: {
      label: 'AI and MCP',
      title: 'Let AI look at the right session.',
      intro: 'Connect a trusted MCP client for a specific job. Start with the hosts and tools it needs, then see what it did in the workspace.',
    },
    zh: {
      label: 'AI 与 MCP',
      title: '让 AI 看对会话，做对事情。',
      intro: '为具体任务接入受信任的 MCP 客户端，挑出需要开放的主机与能力，再回到工作区查看调用情况。',
    },
  }, [
    {
      id: 'connect-client', doc: 'docs/MCP.md#http-客户端配置',
      en: {
        title: 'Give an AI client a local connection',
        summary: 'In a supported native Atermius app, unlock the workspace and enable external AI access in Settings → AI / MCP.',
        details: [
          detail('Use the workspace’s settings', 'Copy the Streamable HTTP entry into the client’s private MCP configuration. The listener binds to loopback by default.'),
          detail('Start with the hosts you need', 'Pick a default permission and any per-host overrides. A new workspace starts with read-only access.'),
        ],
      },
      zh: {
        title: '给 AI 客户端一个本机连接',
        summary: '在支持的 Atermius 原生应用中解锁工作区，再从「设置 → AI / MCP」开启外部 AI 接入。',
        details: [
          detail('复制工作区的连接配置', '将 Streamable HTTP 配置复制到客户端的私有 MCP 配置中。监听地址默认是本机回环。'),
          detail('先开放任务需要的主机', '设置默认权限和逐台主机的覆盖项。新工作区的默认权限是只读。'),
        ],
      },
    },
    {
      id: 'inspect-host', shot: 'terminal', doc: 'docs/MCP.md',
      en: {
        title: 'Investigate a slow host from the session you have',
        summary: 'Ask the client to identify an open SSH session for your host, then gather enough system and terminal evidence to explain what it finds.',
        alt: 'An example Atermius SSH terminal with highlighted service output and network addresses',
        details: [
          detail('Identify the session', 'Use the saved host name and the currently open session. An existing eligible session lets read-only access inspect it.'),
          detail('Gather the right evidence', 'Compare load, memory and disk in the system overview, then check top processes and the relevant retained terminal output.'),
          detail('Ask for a conclusion', 'Have the client report which observations support its diagnosis and identify anything it could not verify.'),
        ],
      },
      zh: {
        title: '从现有会话查清主机为什么变慢',
        summary: '先让 AI 找到目标主机已经打开的 SSH 会话，再收集足以判断问题的系统指标和终端输出。',
        alt: 'Atermius SSH 终端示例，其中的服务输出和网络地址带有颜色高亮',
        details: [
          detail('定位正确的会话', '用已保存的主机名和当前打开的会话确认目标。只读权限可以检查符合条件的现有会话。'),
          detail('收集有用的证据', '先在系统概览中比较负载、内存和磁盘，再查看高占用进程与相关的终端输出。'),
          detail('请 AI 说清结论', '让 AI 指明哪些观察支撑它的判断，以及还有哪些现象未能核实。'),
        ],
      },
    },
    {
      id: 'permission-review', doc: 'docs/MCP.md#ai-的操作在界面上的显示',
      en: {
        title: 'See the work and adjust access',
        summary: 'The AI activity panel shows recent calls with their tool, target and result. Select an entry to return to its session.',
        details: [
          detail('Choose the level for each machine', 'Use deny, read-only or read-write according to the task. Connecting, typing commands or writing files requires read-write access.'),
          detail('Find activity on iPhone', 'Open recent calls from Settings → AI / MCP. In layouts with the activity button, open the panel from the top bar.'),
          detail('End access when the work is done', 'Stop the listener to close external access. Rotate the local token when you need to revoke the old one.'),
        ],
      },
      zh: {
        title: '看得到调用，也能调整权限',
        summary: 'AI 活动面板显示近期调用所用的工具、目标和结果。选择一条记录即可回到对应会话。',
        details: [
          detail('按任务决定逐机权限', '为每台机器选择禁止访问、只读或读写。建立连接、输入命令或写文件需要读写权限。'),
          detail('在 iPhone 上查看记录', '从「设置 → AI / MCP」查看最近调用。带有活动按钮的布局可直接从顶栏打开面板。'),
          detail('任务结束就收回访问', '停止监听即可关闭外部接入。需要撤销原令牌时，在本机重置令牌。'),
        ],
      },
    },
    {
      id: 'built-in-prompts', doc: 'docs/MCP.md#内置文档给-ai-读',
      en: {
        title: 'Begin with a built\u2011in task template',
        summary: 'The workspace MCP server publishes tool documentation and prompt templates. A compatible client can use them to give a task clearer boundaries.',
        details: [
          detail('Discover available tools', 'Read the built-in guide or tool reference to check inputs and permissions before making a call.'),
          detail('Use a fitting prompt', 'Choose a template for tasks such as diagnosing a host or investigating a service, then supply the host and symptom or service name.'),
        ],
      },
      zh: {
        title: '从一份内置任务模板开始',
        summary: '工作区 MCP 服务提供工具说明和提示词模板。支持这些能力的客户端，可以用它们把任务范围说得更清楚。',
        details: [
          detail('先查能用的工具', '调用前读取内置指南或工具参考，确认参数和所需权限。'),
          detail('用适合当前任务的提示词', '选择诊断主机或排查服务等模板，再填写主机名以及症状或服务名。'),
        ],
      },
    },
    {
      id: 'headless-ssh', doc: 'tools/atermius-mcp-linux/README.md',
      en: {
        title: 'Use the tools on a Linux machine without a GUI',
        summary: 'The standalone Linux toolkit uses local OpenSSH and exposes SSH session tools through authenticated HTTP or stdio.',
        details: [
          detail('Choose inventory or a single host', 'Run the HTTP service for selectable hosts, or generate a stdio configuration tied to one target.'),
          detail('Use the session you opened', 'Log in to a host trusted by OpenSSH, use the returned session ID for the checks, and close that connection when finished.'),
        ],
      },
      zh: {
        title: 'Linux 没有图形界面，也能用 SSH 工具',
        summary: 'Linux 独立工具包使用本机 OpenSSH，通过带认证的 HTTP 或 stdio 提供 SSH 会话工具。',
        details: [
          detail('按需要选择连接形式', '通过 HTTP 服务选择要访问的主机，或为一个固定目标生成 stdio 配置。'),
          detail('按会话完成检查', '登录 OpenSSH 已信任的主机，使用返回的会话 ID 做检查，完成后关闭该连接。'),
        ],
      },
    },
  ]),
} satisfies Record<TourGroup, Localized<TourPage> & { icon: string }>;

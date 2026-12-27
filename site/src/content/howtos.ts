import { entry, part } from './core';

export const howtos = [
  entry(
    'guides/ssh',
    'terminal',
    ['Your first SSH connection', '第一次用 SSH 连接服务器'],
    [
      'Start in a local profile with a host, username and port. Verify the server identity before saving a repeatable connection.',
      '用本机资料、目标地址、用户名和端口建立直连，确认服务器身份后保存连接。',
    ],
    [
      part(
        'Start in search',
        '从搜索框开始',
        'Open the local workspace in the native app. Replace ops and the example address below with the account and server supplied by the machine owner.',
        '在原生应用打开本机工作区。将示例里的 ops 和地址替换为服务器管理员提供的账户与主机。',
      ),
      part(
        'Identify the server',
        '核对目标身份',
        'Compare the host key fingerprint with a value obtained separately from your administrator. Stop on an unexpected change.',
        '通过管理员提供的独立渠道核对主机公钥指纹。如果已有指纹意外变化，先暂停连接并核实。',
      ),
      part(
        'Save a working route',
        '保存可用路径',
        'After signing in, run hostname and check the result. Save the tested address, SSH port and credential with a name that includes the environment.',
        '登录后执行 hostname 核对机器名。将验证过的地址、SSH 端口和凭据保存，用包含环境名称的标签区分。',
      ),
    ],
    [
      'A timeout points to the route or port. A permission error after the handshake calls for checking the username and key.',
      '超时先检查网络路径和端口，握手后权限不足再检查用户名和密钥。',
    ],
    ['guides/keys', 'guides/jump-host', 'guides/sftp'],
    { command: 'ssh ops@example.com -p 2222', doc: 'docs/GETTING_STARTED.md' },
  ),
  entry(
    'guides/quick-connect',
    'quick-connect',
    ['Quick connect with SSH, RDP, VNC and IPv6', '用快捷连接打开 SSH、RDP、VNC 和 IPv6 主机'],
    [
      'Use the home search field to filter saved hosts or connect to a one-off address without creating a new entry first.',
      '在首页搜索栏筛选保存的主机，或直接输入连接命令，临时访问尚未保存的地址。',
    ],
    [
      part(
        'Search by name',
        '按名称搜索',
        'Type part of a host label, then narrow by protocol or group. Choose the matching endpoint on a host with several services.',
        '输入部分标签，再按协议或分组缩小范围。同一主机存在多个服务时选择对应端点。',
      ),
      part(
        'Type a destination',
        '输入目标',
        'Enter one of the examples below, replacing the sample values. Press Enter or use the connection suggestion. Put IPv6 addresses in brackets.',
        '参考下方格式，每次输入一条，替换示例参数后按回车或点击连接提示。IPv6 地址放在方括号中。',
      ),
      part(
        'Confirm the port',
        '确认端口',
        'RDP defaults to 3389 and VNC to 5900. A VNC service on 5901 needs the explicit suffix. Use -p to override the SSH or RDP port.',
        'RDP 默认使用 3389，VNC 默认使用 5900。服务在 5901 时显式添加后缀，SSH 或 RDP 可以用 -p 指定端口。',
      ),
    ],
    [
      'Keep passwords out of the search field. Supply credentials in the connection prompt.',
      '密码请在登录提示里输入，避免写进搜索栏。',
    ],
    ['guides/serial', 'guides/rdp', 'guides/multi-protocol'],
    {
      command: 'ssh ops@[2001:db8::1] -p 22\nrdp admin@192.0.2.10 -p 3390\nvnc 192.0.2.10:5901',
      doc: 'docs/QUICK-CONNECT.md',
    },
  ),
  entry(
    'guides/keys',
    'keychain',
    ['Manage SSH keys across hosts', '为多台主机管理 SSH 密钥'],
    [
      'Give a key a clear identity, reference it from SSH endpoints and rotate the login with a working session still open.',
      '为密钥命名，让多个 SSH 端点引用同一凭据，轮换时保留一条已验证的连接。',
    ],
    [
      part(
        'Name by scope',
        '按使用范围命名',
        'In the keychain, create or import an SSH key. Use a label such as ops-readonly-2026 so the role and generation remain clear.',
        '在钥匙串创建或导入 SSH 密钥。使用 ops-readonly-2026 这样的标签注明角色和批次。',
      ),
      part(
        'Match the account',
        '对应远端账户',
        'Have the public key authorized for the intended remote user. Select the matching credential on the SSH endpoint and test one host.',
        '为目标用户配置对应公钥。在 SSH 端点选择匹配凭据，先用一台主机验证登录。',
      ),
      part(
        'Rotate in stages',
        '分批轮换',
        'Add the replacement credential alongside the old one. Open a second session with it and verify access before removing the old authorization.',
        '新增替换凭据，同时保留旧连接。用新凭据另开会话确认权限，再移除旧授权。',
      ),
    ],
    [
      'A server host key identifies the server. Your login key identifies your account. Updating one does not update the other.',
      '主机公钥用于识别服务器，登录密钥用于证明账户身份，两者分别维护。',
    ],
    ['guides/sync', 'guides/ssh', 'guides/import'],
    { doc: 'docs/CREDENTIAL-VISIBILITY.md' },
  ),
  entry(
    'guides/jump-host',
    'jump-host',
    ['Reach an internal server through an SSH bastion', '通过 SSH 跳板机访问内网服务器'],
    [
      'Check the two network hops separately, try a temporary route and keep a stable bastion on the destination host.',
      '分别验证两段网络，试用临时跳板，再为目标主机保存稳定的跳转路径。',
    ],
    [
      part(
        'Validate the first hop',
        '验证第一跳',
        'Save the bastion as an SSH host. Connect to it from the intended source and confirm the account and fingerprint.',
        '将堡垒机保存为 SSH 主机，从计划使用的连接来源登录，确认账户和指纹。',
      ),
      part(
        'Check the second hop',
        '检查第二跳',
        'The bastion must reach the internal address and permit TCP forwarding to the destination port. Use the target name as seen from that network.',
        '跳板机需要能访问内网地址，并允许到目标端口的 TCP 转发。使用在该网络中可以解析的目标名称。',
      ),
      part(
        'Save the route',
        '保存路径',
        'Use the temporary jump picker to test a route for one connection. For repeated access, choose the bastion in the destination host editor.',
        '用临时跳板选择器验证一次连接。需要重复使用时，在目标主机编辑器里选定这台跳板。',
      ),
    ],
    [
      'A successful bastion login tests only the first hop. Verify the destination key and user separately.',
      '登录跳板成功只说明第一段可用，目标机的指纹和用户仍需单独验证。',
    ],
    ['guides/forwarding', 'guides/rdp', 'guides/ssh'],
    { doc: 'docs/REMOTE-ACCESS.zh-CN.md' },
  ),
  entry(
    'guides/forwarding',
    'forwarding',
    ['Forward a local port over SSH', '通过 SSH 转发本地端口'],
    [
      'Use a saved tunnel to reach a private web interface on demand and release the local port when the task ends.',
      '为内网 Web 控制台保存一条按需使用的隧道，用完即可释放本地端口。',
    ],
    [
      part(
        'Choose a listening address',
        '选择监听地址',
        'Open forwarding for a saved SSH host. For a web console used on this computer, bind an unused port such as 18080 to 127.0.0.1.',
        '打开已保存主机的端口转发。如果只在本机查看面板，可监听 127.0.0.1 的空闲端口，例如 18080。',
      ),
      part(
        'Set the destination',
        '设置目标',
        'For a service listening on port 8080 on the SSH host itself, use 127.0.0.1 and 8080 as the remote destination. Save the rule.',
        '如果服务监听在 SSH 主机自身的 8080 端口，远端目标填写 127.0.0.1 和 8080，保存规则。',
      ),
      part(
        'Start and stop',
        '开启与停止',
        'Start the rule, inspect its status and open the local address using the protocol of the target service. Stop forwarding when done.',
        '启动规则并检查状态，按目标服务协议打开本地地址。使用结束后停止转发。',
      ),
    ],
    [
      'If the listener starts but the page fails, check that the service is listening from the SSH host’s point of view.',
      '能够监听却无法打开网页时，从 SSH 主机一侧检查目标服务是否正在监听。',
    ],
    ['guides/jump-host', 'guides/ssh'],
    { doc: 'docs/FEATURES.md' },
  ),
  entry(
    'guides/sftp',
    'files',
    ['Upload and verify files with SFTP', '通过 SFTP 上传并核对文件'],
    [
      'Check the destination before a transfer, review the queue and confirm a remote file before replacing the active version.',
      '在传输前核对远程目录，观察队列，并在替换线上版本前确认上传结果。',
    ],
    [
      part(
        'Confirm the location',
        '确认路径',
        'Open SFTP on the intended SSH host. Check the environment label, username and absolute remote path, especially if you have several tabs open.',
        '从目标 SSH 主机打开 SFTP。多个标签同时打开时尤其要核对环境名、用户和远程绝对路径。',
      ),
      part(
        'Transfer a sample',
        '先传一个样本',
        'Upload a small file with a distinct name to a writable directory. Check the transfer status before adding the rest of a batch.',
        '先将一个名称独特的小文件上传到可写目录。查看传输状态，再添加同批的其他文件。',
      ),
      part(
        'Verify before switching',
        '切换前验证',
        'Refresh the destination listing. Compare size and, for release artifacts, the published checksum. Keep the previous file until the new one is verified.',
        '刷新远端列表，核对大小，发布文件还应核验校验和。保留上一个版本直到新文件确认可用。',
      ),
    ],
    [
      'An interactive SSH shell can work while SFTP is disabled. Check the subsystem and directory permissions with the administrator.',
      'SSH 终端可用时，SFTP 仍可能被单独关闭。可请管理员确认子系统和目录权限。',
    ],
    ['guides/ssh', 'guides/split', 'guides/keys'],
    { doc: 'docs/FEATURES.md' },
  ),
  entry(
    'guides/multi-protocol',
    'home',
    ['Group SSH, RDP and VNC on one host', '在同一主机管理 SSH、RDP 与 VNC'],
    [
      'Keep one name and group for a machine while giving each protocol a separate port, login and credential.',
      '保留统一的主机名和分组，分别配置每种协议的端口、用户名及凭据。',
    ],
    [
      part(
        'Start with the address',
        '以地址为准',
        'Find the host by address before adding another record. A different port on the same address can represent another service on that machine.',
        '创建新记录前，先按地址查找。相同地址下的另一个端口可能只是这台机器提供的另一个服务。',
      ),
      part(
        'Add endpoints',
        '添加端点',
        'Use the host editor to add the protocols you need. For example, SSH can use ops on 22 and RDP a domain login on 3389.',
        '在主机编辑器添加所需协议。例如 SSH 使用 22 端口的 ops 账户，RDP 使用 3389 端口的域账户。',
      ),
      part(
        'Check shared fields',
        '核对共享字段',
        'Name, group, tags and jump host are shared. Check every affected protocol after changing the route. Each protocol has its own login settings.',
        '名称、分组、标签和跳板机由各端点共用。修改路线后逐个测试受影响的协议，分别检查登录配置。',
      ),
    ],
    [
      'Each host has at most one endpoint per protocol. Plan separate SSH login requirements before merging records.',
      '每台主机每种协议最多一个端点。合并记录前，先确认同一协议是否需要多种登录方式。',
    ],
    ['guides/rdp', 'guides/quick-connect', 'guides/jump-host'],
    { doc: 'docs/MULTI-PROTOCOL-HOSTS.md' },
  ),
  entry(
    'guides/rdp',
    'desktop-setup',
    ['Choose a route for RDP and VNC', 'RDP 和 VNC 应该从哪里连接'],
    [
      'Compare a native desktop connection, an SSH jump host and the browser gateway by which machine can see the target.',
      '按目标可达性，在原生直连、SSH 跳板和浏览器桌面网关之间选择合适的路径。',
    ],
    [
      part(
        'Direct access',
        '直连目标',
        'On supported Windows or Android builds, choose the local source for direct RDP when the target is reachable. Verify the server certificate before sign-in.',
        '在支持的 Windows 或 Android 版本中，目标可达时可选择本机直连 RDP。登录前核对服务器证书。',
      ),
      part(
        'Via a bastion',
        '经由跳板',
        'When a private desktop is visible to a bastion, select a saved SSH jump host in a supported native client. Check the final RDP or VNC port.',
        '内网桌面只有堡垒机可达时，在支持的原生客户端中选择已保存的 SSH 跳板，并检查最终的 RDP 或 VNC 端口。',
      ),
      part(
        'In a browser',
        '通过浏览器',
        'A server desktop session needs a configured relay and guacd. The gateway processes screen contents and login details. Use a server you trust.',
        '服务端桌面会话需要中继和 guacd。网关会处理屏幕内容和登录资料，请选择可信服务端。',
      ),
    ],
    [
      'A successful browser sign-in proves account access. Check gateway configuration separately if the remote screen stays blank.',
      '网页登录成功只能确认账户可用。屏幕空白时还要单独检查网关配置。',
    ],
    ['guides/multi-protocol', 'guides/jump-host', 'download/windows'],
    { doc: 'docs/REMOTE-DESKTOP.md' },
  ),
  entry(
    'guides/serial',
    'terminal',
    ['Open a local shell or serial console', '打开本机 Shell 或串口 Console'],
    [
      'Select a Windows COM port, a macOS serial device or an authorized Android USB adapter from the workspace.',
      '从工作区选择 Windows COM 端口、macOS 串口设备或已授权的 Android USB 转串口适配器。',
    ],
    [
      part(
        'Locate the device',
        '定位设备',
        'Check the port name after attaching the adapter. Android requires permission for the USB device. Use a plain console command for a desktop shell.',
        '插入适配器后核对端口名称，Android 需授予 USB 设备权限。只打开桌面本机 Shell 时输入 console 即可。',
      ),
      part(
        'Match the line speed',
        '匹配波特率',
        'Choose Serial in the Add menu or use a quick command. Replace the sample port and set the baud rate from the equipment manual.',
        '从添加菜单选串口或使用快捷命令。替换示例端口，按设备手册设置波特率。',
      ),
      part(
        'Watch the output',
        '观察输出',
        'Check for a readable prompt before sending input. Save the device and speed in a window layout if the adapter stays attached.',
        '先确认提示符可读再输入。固定使用的适配器可将设备和波特率保存在窗口组合中。',
      ),
    ],
    [
      'Unreadable output often means a baud-rate mismatch. A busy device may already be open in another terminal.',
      '输出乱码先核对波特率。设备忙时，检查其他终端是否占用串口。',
    ],
    ['guides/quick-connect', 'guides/split'],
    { command: 'console tty @COM12 -b 9600\nconsole tty @/dev/cu.usbserial-0001', doc: 'docs/QUICK-CONNECT.md' },
  ),
  entry(
    'guides/split',
    'split',
    ['Compare SSH sessions side by side', 'SSH 分屏与并排排查'],
    [
      'Arrange a working shell and live logs in a single tab, then use a second host as a reference during a rollout.',
      '在同一标签内同时放置操作终端和实时日志，发布时可再接入另一台主机作为参照。',
    ],
    [
      part(
        'Start with two panes',
        '从两个窗格开始',
        'Open the target terminal and split it horizontally or vertically with the pane control. Drag the divider to give long log lines more room.',
        '打开目标终端，用窗格控件横向或纵向拆分。拖动分隔线，为较长的日志留出空间。',
      ),
      part(
        'Separate observation from input',
        '分开观察与操作',
        'Keep the log viewer on one side. Use the other shell for commands and confirm its hostname before changing anything.',
        '一侧持续观察日志，另一侧用于输入。执行变更前核对当前窗格的主机名。',
      ),
      part(
        'Compare the same interval',
        '比较同一时段',
        'Add a pane for a healthy peer. Align timestamps and time zones when comparing the same request across hosts.',
        '为正常运行的同组主机再开一个窗格。在不同机器间比较同一请求时对齐时间戳和时区。',
      ),
    ],
    [
      'Closing the last shell may end a foreground command. Put long-running work in a persistent session first.',
      '关闭最后一个终端可能结束前台命令。长任务应先安排好会话保持。',
    ],
    ['guides/sftp', 'guides/ssh', 'guides/serial'],
    { doc: 'docs/FEATURES.md' },
  ),
  entry(
    'guides/import',
    'home',
    ['Import Termius hosts or OpenSSH settings', '从 Termius 或 OpenSSH 迁移主机'],
    [
      'Choose a supported import source, review the destination profile and verify a small sample before retiring your previous setup.',
      '按来源选择导入方式，确认本机资料或目标 Vault，抽查连接后再停用原配置。',
    ],
    [
      part(
        'Choose the source',
        '选择导入来源',
        'Windows and macOS support importing the current user’s local Termius desktop data. File options include compatible CSV, unencrypted JSON and OpenSSH configuration.',
        'Windows 和 macOS 可以从当前用户的本机 Termius 桌面版导入。文件方式支持兼容 CSV、未加密 JSON 和 OpenSSH 配置。',
      ),
      part(
        'Check the destination',
        '确认目标',
        'Select the local profile for a single device or the intended Vault for synchronized records. Review groups, endpoints and credential references before committing.',
        '单机使用选择本机资料，需要同步则选对应 Vault。提交前核对分组、端点和凭据引用。',
      ),
      part(
        'Validate a sample',
        '抽查连接',
        'Try one ordinary SSH host, one custom port and one jump route. Keep the original configuration available until all three work.',
        '分别测试普通 SSH、自定义端口和跳板路径。确认三类连接可用前保留原始配置。',
      ),
    ],
    [
      'Treat exported files as sensitive. Keep plaintext exports outside shared folders and remove temporary copies after verification.',
      '导出文件可能包含敏感内容。明文文件应避开共享目录，核验后清理临时副本。',
    ],
    ['guides/multi-protocol', 'guides/keys', 'guides/sync'],
    { doc: 'docs/IMPORT_EXPORT.md' },
  ),
  entry(
    'guides/sync',
    'sync',
    ['Sync a Vault to a second device', '把 Vault 同步到第二台设备'],
    [
      'Check the instance, device authorization and selected Vault when hosts appear on one computer but are missing on another.',
      '一台设备有主机、另一台没有时，逐项核对实例地址、设备授权和当前 Vault。',
    ],
    [
      part(
        'Check where data lives',
        '确认数据位置',
        'Local profiles stay on their device. Open the account workspace on the first device and check that the record belongs to the intended Vault.',
        '本机资料只保存在当前设备。先在第一台设备进入账户工作区，确认记录属于预期 Vault。',
      ),
      part(
        'Sign in at the same origin',
        '使用同一实例',
        'Use the same HTTPS server address and account on the new device. Complete the device authorization shown in the client and keep recovery material separately.',
        '新设备填写相同的 HTTPS 服务地址并使用同一账户。按客户端提示完成设备授权，单独保存恢复材料。',
      ),
      part(
        'Confirm one change',
        '用一项变更确认',
        'Open the same Vault and compare a harmless label on both devices. Check credential visibility separately if a host appears without a usable login.',
        '两端打开同一 Vault，对照一个非敏感标签。如果主机已出现但无法登录，单独核对凭据可见性。',
      ),
    ],
    [
      'A new browser profile uses separate storage. Keep an authorized device available while setting it up.',
      '新的浏览器资料有独立存储。配置期间保留一台已授权设备。',
    ],
    ['guides/keys', 'guides/import', 'guides/self-host'],
    { doc: 'docs/GETTING_STARTED.md' },
  ),
  entry(
    'guides/self-host',
    'admin',
    ['Self-host the Atermius server with Docker', '使用 Docker 自托管 Atermius'],
    [
      'Plan the public HTTPS origin, persistent data and account setup for a server you operate yourself.',
      '为自有实例规划公开 HTTPS 地址、持久化数据和账户初始化流程。',
    ],
    [
      part(
        'Plan the origin',
        '确定访问地址',
        'Choose a stable domain and configure HTTPS. Follow the server guide for the compose file and allowed browser origins before inviting users.',
        '确定固定域名并配置 HTTPS。参考服务端指南准备 Compose 配置和允许的浏览器来源，再邀请用户。',
      ),
      part(
        'Preserve the data',
        '保留持久化数据',
        'Identify persistent database, object storage and configuration paths before updating the container. Back them up together using the documented stop procedure.',
        '更新容器前先确认数据库、对象存储与配置所在路径。按部署指南停服，一起备份这些数据。',
      ),
      part(
        'Bootstrap the instance',
        '初始化实例',
        'Use the operator’s one-time bootstrap token for the first account. Review registration policy and test a second authorized device before enabling optional gateways.',
        '第一个账户使用运维人员持有的一次性初始化令牌。检查注册政策，测试第二台授权设备，再启用可选网关。',
      ),
    ],
    [
      'Check /health/ready after an upgrade. A working login page alone cannot verify the storage layer.',
      '升级后检查 /health/ready，仅能打开登录页还无法确认存储层就绪。',
    ],
    ['download/web', 'guides/sync', 'guides/rdp'],
    { doc: 'docs/install/server.md' },
  ),
  entry(
    'guides/mcp-access',
    'snippets',
    ['Connect an AI client through local MCP', '通过本机 MCP 接入 AI 客户端'],
    [
      'Authorize selected machines in an unlocked workspace and observe the first command before expanding access.',
      '在已解锁的工作区选择授权机器，观察第一条命令的执行，再决定是否扩大权限。',
    ],
    [
      part(
        'Enable the listener',
        '启用本机服务',
        'On a supported client, unlock the workspace and open Settings → AI / MCP. Select a port and enable external AI access.',
        '在支持的客户端解锁工作区，打开设置 → AI / MCP，选定端口并启用外部 AI 接入。',
      ),
      part(
        'Limit machine access',
        '限制机器范围',
        'Choose a single non-sensitive host under machine permissions. Copy the generated configuration directly into your AI client and protect its token.',
        '在机器访问权限中先选一台非敏感主机。将生成的配置直接复制到 AI 客户端，妥善保管令牌。',
      ),
      part(
        'Observe the first call',
        '观察第一次调用',
        'Ask the client to list authorized hosts and check the hostname on the selected machine. Review the visible session, then close it when done.',
        '让客户端先列出授权主机，再核对所选机器的主机名。查看执行会话，完成后关闭连接。',
      ),
    ],
    [
      'The local listener depends on the app and workspace state. Check both before issuing a new token.',
      '本机监听依赖应用和工作区状态。重新签发令牌前先检查两者。',
    ],
    ['guides/linux-mcp', 'guides/keys', 'guides/split'],
    { doc: 'docs/MCP.md' },
  ),
  entry(
    'guides/linux-mcp',
    'terminal',
    ['Run the standalone Linux MCP server', '在无桌面的 Linux 上运行 MCP 服务'],
    [
      'Select amd64 or arm64, verify the executable and create a private HTTP configuration for a local AI agent.',
      '选择 amd64 或 arm64 发行包，验证可执行文件，为本机 AI 生成独立的 HTTP 接入配置。',
    ],
    [
      part(
        'Check the archive',
        '校验发行包',
        'Download the matching archive and its .sha256 file from the same release. Verify the checksum, extract the package and run the version command.',
        '从同一发行版下载对应架构的压缩包和 .sha256 文件，核对校验和，解压后执行版本命令。',
      ),
      part(
        'Start in the foreground',
        '在前台启动',
        'Run the binary from its directory. On first start it writes YAML next to the executable. The default HTTP endpoint is http://127.0.0.1:8766/mcp.',
        '从解压目录执行程序。首次运行会在可执行文件旁生成 YAML，默认 HTTP 端点为 http://127.0.0.1:8766/mcp。',
      ),
      part(
        'Connect the agent',
        '接入本机 AI',
        'Run http-config from a second terminal. Give the generated JSON only to the intended client. Test hosts_list before opening an SSH session.',
        '另开一个终端执行 http-config。生成的 JSON 只交给目标客户端，先测试 hosts_list 再打开 SSH 会话。',
      ),
    ],
    [
      'Stopping the foreground process also closes the SSH sessions it owns. Keep the token file out of source control.',
      '停止前台进程也会关闭该进程建立的 SSH 会话。含令牌的文件应排除在版本控制之外。',
    ],
    ['download/linux', 'guides/mcp-access', 'guides/ssh'],
    {
      command:
        './atermius-mcp-linux version\n./atermius-mcp-linux\n\n# Terminal 2\n./atermius-mcp-linux http-config --output ./agent-mcp.json',
      doc: 'tools/atermius-mcp-linux/README.md',
    },
  ),
];

import { entry, part } from './core';

export const features = [
  entry(
    'features/vault-sync',
    'keychain',
    ['Encrypted SSH credential sync', '加密同步 SSH 登录凭据'],
    [
      'Keep a personal host book in sync while choosing where credentials are available and which path reaches each server.',
      '让个人主机清单保持同步，单独决定凭据可见范围，以及每台服务器的连接路径。',
    ],
    [
      part(
        'Local or synchronized',
        '选择保存位置',
        'Records created in the local profile stay on this device. Select the personal Vault before creating a connection that you want to use on another device.',
        '本机资料保留在当前设备。希望在其他设备复用连接时，先切换到个人保险库再新建。',
      ),
      part(
        'Authorize and verify',
        '授权并核对',
        'Sign in on the second client, authorize it and open the same Vault. Compare the SSH endpoint, username and credential reference.',
        '在第二台客户端登录并授权，打开同一保险库。对比 SSH 端点、用户名和凭据引用。',
      ),
      part(
        'Separate routes from records',
        '区分资料与网络',
        'A synchronized address can still be private. Direct connections originate on the device. Add a remote source only if it needs another network.',
        '已同步的地址仍可能属于内网。直连从当前设备发出，需要借用其他网络时再添加远端来源。',
      ),
    ],
    [
      'One Vault can hold many hosts. Count separate collections when choosing a plan.',
      '一个保险库可以容纳多台主机。选套餐时按需要独立管理的资料集合计数。',
    ],
    ['plans/free', 'features/device-access', 'solutions/personal'],
    { plan: 'free' },
  ),
  entry(
    'features/device-access',
    'jump-host',
    ['Use another device as your connection source', '借助另一台设备连接内网'],
    [
      'Let an authorized device inside a network open the final TCP connection to the target you selected.',
      '让网络内已授权的设备向目标建立最后一段 TCP 连接，在当前客户端操作远端主机。',
    ],
    [
      part(
        'Map the path',
        '确定路线',
        'Find an always-on machine that can resolve and reach the internal host. Test the destination port from that machine before publishing it.',
        '选择一台能解析并访问内网主机的常开设备。发布前先从这台机器验证目标端口可达。',
      ),
      part(
        'Select the source',
        '指定来源',
        'Enable remote access on that device. On a supported native client, edit the destination host and choose the published device as its source.',
        '在该设备启用远程访问。在受支持的原生客户端编辑目标主机，将连接来源设为已发布的设备。',
      ),
      part(
        'Verify both permissions',
        '分别确认权限',
        'Complete device authorization and authenticate to the target using its own account. The source and target are separate controls.',
        '完成来源设备授权，再用目标账户登录主机。来源设备和目标主机分别控制权限。',
      ),
    ],
    [
      'An online device may still have no route to the target. Check DNS and the final service port on the source side.',
      '节点在线不代表目标可达。请在连接来源一侧检查 DNS 与目标服务端口。',
    ],
    ['features/headless', 'solutions/home-lab', 'compare/relay-vs-device'],
    { plan: 'basic' },
  ),
  entry(
    'features/headless',
    'terminal',
    ['Register a Linux Headless node', '注册 Linux Headless 远端节点'],
    [
      'Turn an amd64 or arm64 machine into an always-on connection source, check when it uses a slot and release it safely.',
      '将 amd64 或 arm64 机器设为常驻连接来源，了解何时占用名额、如何释放名额。',
    ],
    [
      part(
        'Install and authorize',
        '安装并授权',
        'In the user center open Headless nodes. Get the package and checksum for your architecture. Verify and extract it, then run the account login command below.',
        '在用户中心打开 Headless 节点，下载匹配架构的程序和校验文件。核验并解压后运行下方账户登录命令。',
      ),
      part(
        'Publish the machine',
        '发布设备',
        'Set the remote access PIN interactively. Start the foreground service using a recognizable device name. Confirm it appears online from a second client.',
        '按提示设置远程访问 PIN，使用可辨认的设备名启动前台服务。在第二台客户端确认设备上线。',
      ),
      part(
        'Manage the slot',
        '管理名额',
        'First publication consumes a slot. Reconnecting the same device reuses it. Going offline retains the slot, pausing frees it and unlinking also revokes CLI access.',
        '首次发布占用名额，同一设备重连复用名额。离线会保留，暂停可释放，解绑还会撤销 CLI 授权。',
      ),
    ],
    [
      'After resuming a paused node, restart remote access on the Linux machine.',
      '恢复暂停的节点后，需要在 Linux 机器上重新启动远程访问。',
    ],
    ['plans/node-packs', 'features/device-access', 'features/node-checks'],
    {
      plan: 'basic',
      command:
        './atermius-mcp-linux account login --server https://business.kirito.cc\n./atermius-mcp-linux remote-access pin set\n./atermius-mcp-linux remote-access run --name office-01',
    },
  ),
  entry(
    'features/web-relay',
    'signin',
    ['SSH through a browser relay', '通过浏览器中继使用 SSH'],
    [
      'Reach an authorized host from the browser workspace and estimate relay capacity for several simultaneous sessions.',
      '从浏览器工作区连接授权主机，为多个同时使用的会话估算中继额度。',
    ],
    [
      part(
        'Check the exit network',
        '确认出口网络',
        'Open the workspace in a trusted browser. For a server route the relay must reach the destination. A private address on your laptop may be unreachable there.',
        '在可信浏览器打开工作区。选择服务器路径时，中继必须能够到达目标。笔记本可访问的私有地址在服务端可能不可达。',
      ),
      part(
        'Count simultaneous use',
        '计算同时使用量',
        'Basic allows up to 16 concurrent Web relay connections, Pro 32 and Business 64. Saved hosts and open relay connections are counted differently.',
        'Basic 最多 16 路 Web 中继并发，Pro 为 32 路，Business 为 64 路。保存的主机数与正在使用的连接数分别计算。',
      ),
      part(
        'Close unused sessions',
        '关闭空闲连接',
        'Disconnect unused tabs from the host and sign out on shared computers. A relay provides a connection path. Hosted SSH adds a separate session lifecycle.',
        '断开闲置标签的连接，共享电脑用完后退出账户。中继提供访问路径，云端 SSH 另有独立会话生命周期。',
      ),
    ],
    [
      'Site-wide limits still apply. Browser desktops also require a configured desktop gateway.',
      '仍受站点总容量限制，浏览器远程桌面还需要已配置的桌面网关。',
    ],
    ['compare/relay-vs-device', 'features/cloud-ssh', 'plans/basic'],
    { plan: 'basic' },
  ),
  entry(
    'features/cloud-ssh',
    'split',
    ['Resume a hosted SSH session on another device', '跨设备接回云端 SSH 会话'],
    [
      'Leave the workstation, sign in elsewhere and reconnect to the running server-side shell while its connection is alive.',
      '离开工作站后在另一台设备登录，在连接存续期间重新接入服务端运行的终端。',
    ],
    [
      part(
        'Start in hosted mode',
        '从云端模式启动',
        'Choose cloud SSH before launching the task. An existing direct session belongs to its original client and cannot be moved by syncing the host record.',
        '执行任务前选择云端 SSH。已有直连会话依附原客户端，同步主机资料不会迁移该会话。',
      ),
      part(
        'Detach and return',
        '离开并返回',
        'Leave the session running. On a second authorized device under the same account, select the existing session and verify the host before continuing.',
        '保留会话运行，在第二台授权设备登录同一账户，选择已有会话，确认主机后继续。',
      ),
      part(
        'End deliberately',
        '主动结束',
        'When the task finishes, exit the shell and confirm the hosted session closes. An explicit exit differs from closing the client window.',
        '任务完成后退出 Shell 并确认云端会话关闭。主动退出 Shell 与关闭客户端窗口效果不同。',
      ),
    ],
    [
      'A server restart or broken upstream SSH link can end the session. Run critical jobs under a process manager on the target.',
      '服务重启或上游 SSH 断开都可能结束会话。关键任务应由目标机上的进程管理器托管。',
    ],
    ['solutions/long-jobs', 'compare/basic-vs-pro', 'features/collaboration'],
    { plan: 'pro' },
  ),
  entry(
    'features/node-checks',
    'session-logs',
    ['Schedule Headless availability checks', '定时巡检 Headless 节点'],
    [
      'Track whether published devices are online and accepting connections at intervals from five minutes to one day.',
      '按 5 分钟至 1 天的间隔，查看已发布设备是否在线、是否接受连接。',
    ],
    [
      part(
        'Set the interval',
        '设置间隔',
        'Choose a published node and a check interval of 5–1440 minutes. A short interval suits a maintenance window. Daily checks suit an occasional access point.',
        '选择已发布的节点，设置 5 至 1440 分钟的巡检间隔。维护窗口可缩短间隔，偶尔使用的入口可按天检查。',
      ),
      part(
        'Read both signals',
        '区分两项状态',
        'Check the latest timestamp, online state and whether the device accepts connections. A positive result covers the node, not the application behind it.',
        '查看最近时间、在线状态和设备是否接受连接。结果描述节点本身，后方应用需另行验证。',
      ),
      part(
        'Review changes',
        '回看变化',
        'Compare consecutive results before troubleshooting. Use node_checks through a read-only token to bring the recent observations into a report.',
        '排障时比较相邻巡检结果。可使用只读令牌调用 node_checks，将近期记录带入报告。',
      ),
    ],
    [
      'Scheduled checks do not run shell commands or test a database query.',
      '定时巡检不会执行 Shell 命令，也不会测试数据库查询。',
    ],
    ['features/cloud-mcp', 'solutions/status-reports', 'features/headless'],
    { plan: 'pro' },
  ),
  entry(
    'features/cloud-mcp',
    'terminal',
    ['Read-only Cloud MCP for node status', '用只读云端 MCP 查询节点状态'],
    [
      'Give an AI client two tools for node availability and check history without sharing SSH or Vault credentials.',
      '只给 AI 客户端两个工具，用于查询节点可用性与巡检历史，无需交付 SSH 或保险库凭据。',
    ],
    [
      part(
        'Issue a limited token',
        '签发限期令牌',
        'Create a Cloud MCP token in the user center for 1–90 days. Store the full value when shown once and configure Bearer authentication in your client.',
        '在用户中心创建有效期 1 至 90 天的云端 MCP 令牌。完整值仅显示一次，保存后在客户端配置 Bearer 认证。',
      ),
      part(
        'Choose Streamable HTTP',
        '使用 Streamable HTTP',
        'Use the endpoint below with a compatible client. Start with nodes_list to see permitted active nodes and their availability.',
        '在兼容客户端配置下方端点，先调用 nodes_list，核对可访问的活跃节点和可用性。',
      ),
      part(
        'Read check history',
        '读取巡检历史',
        'Use node_checks to review recent observations. The hosted service exposes no shell execution or file transfer tools. Revoke tokens when reporting ends.',
        '用 node_checks 查看近期巡检记录。托管服务不提供执行命令或文件传输工具。报告任务结束后撤销令牌。',
      ),
    ],
    [
      'The token is scoped to this endpoint. Keep it separate from local MCP and account sign-in credentials.',
      '该令牌限此端点使用，与本机 MCP 和账户登录凭据分开保管。',
    ],
    ['features/team-mcp', 'features/node-checks', 'compare/cloud-vs-local-mcp'],
    { plan: 'pro', command: 'https://business.kirito.cc/api/v1/business/mcp' },
  ),
  entry(
    'features/vm',
    'desktop-setup',
    ['Request a cloud virtual machine', '申请云端虚拟机 VM'],
    [
      'Prepare a VM request for the operations team and understand which details are confirmed before a machine is delivered.',
      '向运营团队提交 VM 需求，了解申请、费用确认、交付和到期回收的边界。',
    ],
    [
      part(
        'Describe the workload',
        '描述工作负载',
        'In Cloud resources, specify the preferred region, operating system, expected compute and storage, workload duration and connectivity needs.',
        '在云资源申请中说明期望区域、操作系统、计算和存储需求、使用周期以及连通要求。',
      ),
      part(
        'Review the proposal',
        '核对方案',
        'Pro and Business include the request workflow. The operator confirms capacity, price and delivery separately. Submitting a request creates no VM and takes no payment.',
        'Pro 和 Business 包含申请入口。容量、价格和交付由运营方另行确认。提交申请不会创建 VM 或扣款。',
      ),
      part(
        'Verify delivery',
        '验收交付',
        'After manual provisioning, confirm the published access address, independent login method and expiry date. Plan to export required data before the term ends.',
        '人工开通后核对交付地址、独立登录方式和截止日期。到期前安排导出所需数据。',
      ),
    ],
    [
      'Leave private keys, passwords and access tokens out of the request and delivery notes.',
      '申请和交付备注中请勿填写私钥、密码或访问令牌。',
    ],
    ['features/regional-bastion', 'compare/hosted-ssh-vs-vm', 'plans/pro'],
    { plan: 'pro' },
  ),
  entry(
    'features/regional-bastion',
    'jump-host',
    ['Request a regional SSH jump host', '申请区域 SSH 跳板'],
    [
      'Plan a regional access point when the destination network needs a specific source and an existing device cannot provide it.',
      '目标网络需要特定来源，而已有设备无法满足时，规划一个区域接入点。',
    ],
    [
      part(
        'Define the route',
        '列出所需路线',
        'Describe where operators connect from, the preferred region and target network restrictions. List required protocols and the expected service window.',
        '说明操作人员所在地、期望区域与目标网络限制，列出所需协议和预计使用时间。',
      ),
      part(
        'Confirm scope and cost',
        '确认范围和费用',
        'Submit a regional jump host request under Cloud resources. Wait for the operator to confirm network limits, quote and provisioning schedule before depending on the route.',
        '通过云资源提交区域跳板申请。运营方确认网络限制、报价和开通时间后，再将其安排到日常流程。',
      ),
      part(
        'Check both hops',
        '验证两段路径',
        'After delivery, verify the SSH endpoint and independent identity first. Then test the final target through the jump host and record the service expiry.',
        '交付后先核验 SSH 入口和独立身份，再通过跳板连接最终目标并记录服务到期时间。',
      ),
    ],
    [
      'A regional request is reviewed manually. A subscription alone does not allocate a dedicated machine or IP.',
      '区域资源需要人工审核。购买订阅不会自动分配专属主机或 IP。',
    ],
    ['features/vm', 'features/device-access', 'solutions/multi-site'],
    { plan: 'pro' },
  ),
  entry(
    'features/team-seats',
    'home',
    ['Invite a teammate to a Business seat', '邀请同事使用 Business 席位'],
    [
      'Allocate the two member seats, share capacity and keep personal access separate from team permissions.',
      '分配两个成员席位、共用节点额度，同时单独管理个人访问与团队权限。',
    ],
    [
      part(
        'Check registration',
        '确认注册',
        'The owner occupies the first of three seats. Each colleague needs a registered account before the owner can enter their username under Team seats.',
        '三个席位中持有人占一个。其余同事先注册账户，持有人再到团队席位填写对应用户名。',
      ),
      part(
        'Wait for acceptance',
        '等待接受',
        'The seat becomes active when the recipient accepts it. Agree how to split the 20-node pool before publishing machines for multiple projects.',
        '对方接受后席位生效。多个项目发布机器前，先约定 20 台共享节点的名额分配。',
      ),
      part(
        'Grant project access separately',
        '单独授予项目权限',
        'Assign organization membership, Vault keys and specific team resources only where needed. A seat supplies subscription benefits without exposing private machines.',
        '按需另行授予组织成员资格、保险库密钥和团队资源。席位只分配订阅权益，不会公开成员的私有机器。',
      ),
    ],
    [
      'When someone leaves, review shared endpoints and target accounts alongside removing their seat.',
      '成员离开时，除移除席位外还要核对共享入口和目标账户。',
    ],
    ['features/team-mcp', 'features/collaboration', 'plans/business'],
    { plan: 'business' },
  ),
  entry(
    'features/team-mcp',
    'session-logs',
    ['Approve and audit team MCP access', '团队 MCP 审批与审计'],
    [
      'Limit team status queries to explicitly shared nodes, approve requests and check what happens when a member leaves.',
      '将团队状态查询限制在明确共享的节点，审批访问请求，并核对成员退出后的令牌状态。',
    ],
    [
      part(
        'Choose the shared set',
        '确定共享范围',
        'List the nodes required for the report. Share only those nodes with the intended team member and keep personal devices out of scope.',
        '列出报表需要的节点，仅向对应团队成员共享这些节点，排除私人设备。',
      ),
      part(
        'Review the request',
        '审核申请',
        'The member requests a team token. The subscription owner checks the purpose and duration before approval. Test the returned scope with nodes_list.',
        '成员申请团队令牌，订阅持有人核对用途和期限后批准。使用 nodes_list 检查返回范围。',
      ),
      part(
        'Verify revocation',
        '核对撤销',
        'Review recent tool activity in the audit view. Removing a seat revokes its associated team tokens. Review other independent credentials separately.',
        '在审计页面检查近期工具活动。移除席位会撤销对应的团队令牌，其他独立凭据需要另行核对。',
      ),
    ],
    [
      'Cloud MCP is read-only even after owner approval. Command execution needs a different access path.',
      '经持有人批准后，云端 MCP 依然只读。执行命令需要另外的访问方式。',
    ],
    ['features/cloud-mcp', 'features/team-seats', 'solutions/status-reports'],
    { plan: 'business' },
  ),
  entry(
    'features/collaboration',
    'split',
    ['Share an SSH endpoint or a live session', '共享 SSH 入口或实时终端'],
    [
      'Choose between giving colleagues a reusable address and inviting them into an active troubleshooting session.',
      '在分享可复用的连接地址与邀请同事加入当前排障会话之间做选择。',
    ],
    [
      part(
        'Publish a destination',
        '发布连接地址',
        'Publish a team SSH endpoint for repeated independent access. Include a recognizable name and the intended port. Keep credentials out of the shared address.',
        '需要成员各自重复连接时，发布团队 SSH 入口。注明易识别的名称和端口，避免在共享地址中写入凭据。',
      ),
      part(
        'Check independent access',
        '检查独立访问',
        'The receiving member needs a network route and separate SSH authentication. Sharing the address does not transfer device keys or a remote access PIN.',
        '接收方必须有可达路径和自己的 SSH 登录权限。共享地址不会传递设备密钥或远程访问 PIN。',
      ),
      part(
        'Work in one terminal',
        '在同一终端协作',
        'For joint diagnosis, use terminal collaboration instead. Review the incoming join request, approve the intended participant and end sharing when the task is complete.',
        '共同排障时改用终端协作。核对加入申请，由发起人批准指定成员，完成任务后结束共享。',
      ),
    ],
    [
      'Check the current terminal output for confidential information before inviting a colleague.',
      '邀请前检查终端中是否包含不宜分享的内容。',
    ],
    ['features/team-seats', 'solutions/on-call', 'features/cloud-ssh'],
    { plan: 'business' },
  ),
];

import { entry, part } from './core';

export const cases = [
  entry(
    'solutions/personal',
    'keychain',
    ['Keep SSH profiles on a laptop and a phone', '在笔记本和手机之间同步 SSH 资料'],
    [
      'For two devices and a handful of public servers, begin with a single personal Vault and test each network independently.',
      '两台个人设备、几台公网服务器，可以从一个个人保险库开始，分别确认各端的网络。',
    ],
    [
      part(
        'On the laptop',
        '在笔记本上',
        'Group hosts by project. Pick a short, recognizable name for each machine so it remains easy to identify on a narrow screen.',
        '按项目给主机分组，为每台机器设置简短且易识别的名称，让窄屏上也能分辨。',
      ),
      part(
        'On the phone',
        '在手机上',
        'Authorize the mobile client and open the same Vault. Check one public host over mobile data before depending on it while travelling.',
        '授权手机客户端，打开同一个保险库。出行前用移动数据测试一台公网主机。',
      ),
      part(
        'When to upgrade',
        '何时需要升级',
        'Stick with Free for native direct connections. If a machine only works on home Wi-Fi, identify a device there that could provide remote access.',
        '原生直连可以继续使用 Free。若有机器只有家中 Wi-Fi 能访问，就在家里选择可提供远端互联的常开设备。',
      ),
    ],
    [
      'More saved hosts do not by themselves require a Headless node.',
      '增加保存的主机数量本身不需要增加 Headless 节点。',
    ],
    ['features/vault-sync', 'compare/free-vs-basic', 'solutions/home-lab'],
    { plan: 'free' },
  ),
  entry(
    'solutions/home-lab',
    'mobile-home',
    ['Reach a home NAS while travelling', '出差时连接家中 NAS'],
    [
      'Use one always-on Linux device to reach a NAS and other authorized hosts on the same home network.',
      '用一台常开的 Linux 设备，访问家庭网络里的 NAS 和其他已授权主机。',
    ],
    [
      part(
        'Before leaving',
        '出发前',
        'Check that the Linux machine can reach the NAS by its home-network address. Keep it powered on and review its sleep settings.',
        '确认 Linux 机器可以通过家庭内网地址访问 NAS。保持供电并检查休眠设置。',
      ),
      part(
        'Publish once',
        '只发布一个入口',
        'Register the machine as your Basic node. On the laptop choose it as the connection source for the NAS and for other reachable home hosts.',
        '将该机器注册为 Basic 节点。在笔记本上把 NAS 和其他可达家庭主机的连接来源设为这台机器。',
      ),
      part(
        'Try an outside network',
        '切换外网测试',
        'Disconnect from home Wi-Fi and try a permitted SSH or SFTP operation. Check the source device status if it fails before reaching the login prompt.',
        '离开家庭 Wi-Fi 后测试一次获准的 SSH 或 SFTP 操作。若未出现登录提示，先检查来源设备状态。',
      ),
    ],
    [
      'One node can cover several reachable devices on the same network. Private addresses must be reachable from that node.',
      '同一网络下，一台节点可以服务多个目标，前提是这些私有地址从该节点可达。',
    ],
    ['features/headless', 'features/device-access', 'plans/basic'],
    { plan: 'basic' },
  ),
  entry(
    'solutions/multi-site',
    'home',
    ['Plan access for several offices', '多办公室远程接入规划'],
    [
      'Estimate node count by independent network paths. Compare three offices on Basic plus packs with the checks included in Pro.',
      '按独立网络路径估算节点数。以三间办公室为例，比较 Basic 加购与 Pro 巡检方案。',
    ],
    [
      part(
        'Draw a site map',
        '梳理站点',
        'List each network, the destinations it reaches and the source machine that can stay online. Overlapping private addresses need distinct source labels.',
        '记录网络、可达目标和可常驻的来源机器。多个站点使用相同私有地址时，为来源设置不同的名称。',
      ),
      part(
        'Budget for three sites',
        '估算三站点成本',
        'With one published device per site, Basic plus two single-node packs costs USD 5 per 30 days. Pro costs USD 9 and includes five nodes and scheduled checks.',
        '每站发布一台设备时，Basic 加两个单台包每 30 天 USD 5。Pro 每 30 天 USD 9，包含五台节点与定时巡检。',
      ),
      part(
        'Test each path',
        '逐条验证',
        'Select each source in turn and confirm the expected destination hostname. Record a local contact for a device that loses power.',
        '逐一切换来源，核对目标主机名。为失电或离线的设备留好现场联系人。',
      ),
    ],
    [
      'If each office needs its own operator account, evaluate team seats separately from node count.',
      '各地需要独立运维账号时，还应单独规划团队席位。',
    ],
    ['plans/node-packs', 'features/regional-bastion', 'features/node-checks'],
    { plan: 'basic' },
  ),
  entry(
    'solutions/long-jobs',
    'terminal',
    ['Follow a long SSH job across devices', '跨设备跟进长时间 SSH 任务'],
    [
      'Launch a build from your desk, check progress from another device and preserve a way to recover if the SSH transport fails.',
      '在桌面启动构建，外出后换设备查看进度，并为 SSH 连接中断准备恢复方式。',
    ],
    [
      part(
        'Decide what must survive',
        '确认任务容错要求',
        'Hosted SSH keeps the session on the server when a client closes. Put essential jobs in a target-side process manager and write progress to a log.',
        '云端 SSH 可以在客户端关闭后保留服务端会话。关键任务使用目标机进程管理器执行，将进度写入日志。',
      ),
      part(
        'Check the handoff',
        '验证换端',
        'Open a short test session, close the client and resume on the second authorized device. Check the working directory before launching the real task.',
        '先开一次短会话，关闭客户端，在第二台已授权设备接回。核对工作目录后再启动实际任务。',
      ),
      part(
        'Recover deliberately',
        '按状态恢复',
        'If a connection is gone, inspect the process and its last log entry before restarting work. An interrupted terminal does not prove the job failed.',
        '连接消失后，先检查目标进程和最后一条日志，再决定是否重启任务。终端中断不代表任务已失败。',
      ),
    ],
    [
      'For new compute capacity, request a VM separately. A hosted session uses an existing target.',
      '如果缺少计算资源，可另行申请 VM。托管会话使用已有目标机。',
    ],
    ['features/cloud-ssh', 'features/vm', 'compare/hosted-ssh-vs-vm'],
    { plan: 'pro' },
  ),
  entry(
    'solutions/status-reports',
    'session-logs',
    ['Build a read-only node status report', '生成只读节点状态报告'],
    [
      'Give an AI assistant enough information to summarize availability without handing it an interactive terminal.',
      '让 AI 助手整理节点的可用性变化，权限限定在状态查询和巡检记录。',
    ],
    [
      part(
        'Choose a reporting window',
        '选择统计时间段',
        'Schedule availability checks before the reporting window begins. For a morning summary, include overnight observations and note the time zone.',
        '统计时段开始前开启节点巡检。用于晨报时纳入夜间观测并注明时区。',
      ),
      part(
        'Collect two views',
        '获取两类信息',
        'Use nodes_list for current availability and node_checks for recent history. Ask the assistant to identify devices that changed state and show observation times.',
        '用 nodes_list 查看当前可用性，用 node_checks 查询近期记录。让助手列出状态变化的设备和观测时间。',
      ),
      part(
        'Keep uncertainty visible',
        '标注未知情况',
        'Report missing observations separately from offline results. Escalate an application issue only after a service-specific check by an authorized operator.',
        '区分缺失记录和明确离线。由有权限的操作人员检查具体服务后，再判断是否存在应用故障。',
      ),
    ],
    [
      'Team reports can only include nodes shared with the approved token holder.',
      '团队报告只能覆盖已明确向获批令牌持有人共享的节点。',
    ],
    ['features/cloud-mcp', 'features/node-checks', 'features/team-mcp'],
    { plan: 'pro' },
  ),
  entry(
    'solutions/on-call',
    'split',
    ['Share an on-call shift across three people', '三人值班团队的远程交接'],
    [
      'Split responsibilities between a subscription owner and two responders. Prepare reusable endpoints and a live escalation path.',
      '由订阅持有人和两名值班人员分工，准备可复用的连接入口与临时协作流程。',
    ],
    [
      part(
        'Before the shift',
        '值班前',
        'Confirm both members have accepted their seats. Test the shared SSH address with each operator’s own login and check node pool capacity.',
        '确认两名成员都接受席位。用各自的账户测试团队 SSH 入口，核对共享节点池余量。',
      ),
      part(
        'During an incident',
        '故障期间',
        'One responder opens the incident terminal. Invite the second responder only as needed and verify the request before approving the shared session.',
        '由一名值班人员打开故障终端。需要协助时再邀请第二人，核实加入申请后批准协作。',
      ),
      part(
        'At handoff',
        '交班时',
        'End live sharing, record open tasks and review the recent node audit. Confirm the next shift can reach the shared endpoint independently.',
        '结束实时共享，记录未完成任务，复核近期节点审计。确认下一班能独立连接共享入口。',
      ),
    ],
    [
      'Sharing one account makes access difficult to revoke individually. Use the two named member seats.',
      '多人共用同一账户难以单独撤权，建议分配两个独立成员席位。',
    ],
    ['features/collaboration', 'features/team-seats', 'compare/pro-vs-business'],
    { plan: 'business' },
  ),
  entry(
    'compare/free-vs-basic',
    'sync',
    ['Free vs Basic for SSH access', 'Free 和 Basic 如何选择'],
    [
      'Decide whether you need a synchronized address book or a route into a network you cannot reach directly.',
      '从资料同步和网络可达性判断，什么时候需要从免费同步升级到远端互联。',
    ],
    [
      part(
        'Try a direct login',
        '测试直接登录',
        'On your second device, open a synchronized host from a native client. If the login works on the networks you use, Free can cover that workflow.',
        '在第二台设备用原生客户端打开同步主机。如果常用网络都能登录，Free 即可满足这项需求。',
      ),
      part(
        'Identify the missing capability',
        '定位缺少的能力',
        'Basic adds a registered Headless node, device interconnection, Web relay, attachment uploads and paid cloud account access for the Linux CLI.',
        'Basic 增加一台注册 Headless 节点、设备互联、网页中继、附件上传和 Linux CLI 云账户授权。',
      ),
      part(
        'Check the price',
        '核对价格',
        'One private office with a suitable always-on machine can start at USD 3 per 30 days. Native direct use and local standalone MCP remain free.',
        '有合适常开设备的单个办公室可从每 30 天 USD 3 开始。原生直连和本地独立 MCP 仍可免费使用。',
      ),
    ],
    [
      'A single Vault holds multiple hosts. Count isolated collections, not SSH entries, against the Vault limit.',
      '一个保险库可包含多台主机。保险库额度按独立资料集合计算。',
    ],
    ['plans/free', 'plans/basic', 'features/device-access'],
  ),
  entry(
    'compare/basic-vs-pro',
    'terminal',
    ['Basic vs Pro for persistent SSH', 'Basic 和 Pro 的会话与巡检差异'],
    [
      'Compare the price of extra devices with the value of persistent sessions, scheduled checks and read-only AI access.',
      '结合增加设备的成本、云端会话保持、定时巡检和只读 AI 访问，决定是否升级 Pro。',
    ],
    [
      part(
        'If you need four nodes',
        '需要四台节点时',
        'Basic plus three individual slots costs USD 6 per 30 days for four nodes. This suits direct interactive access with no scheduled reporting.',
        'Basic 加三个单台名额，每 30 天 USD 6 可覆盖四台节点。适合只需交互式访问，无定时报表的使用方式。',
      ),
      part(
        'If a client closes',
        '客户端需要离开时',
        'Pro at USD 9 includes five nodes and supports hosted SSH. A node pack by itself does not add session persistence, checks or Cloud MCP.',
        'Pro 每 30 天 USD 9，包含五台节点和云端 SSH。单独加购节点不会增加会话保持、巡检或云端 MCP。',
      ),
      part(
        'If concurrency grows',
        '并发增长时',
        'Pro raises Web relay concurrency from 16 to 32 and the Vault allowance from 25 to 75. Check your peak usage alongside node count.',
        'Pro 将 Web 中继并发从 16 提升到 32，保险库从 25 提升到 75。统计节点时也要核对峰值使用量。',
      ),
    ],
    [
      'The 365-day plans cost USD 30 and USD 90 respectively. Extra node packs keep their 30-day period.',
      '两档 365 天价格分别为 USD 30 和 USD 90。节点包仍按 30 天计时。',
    ],
    ['plans/node-packs', 'plans/pro', 'features/cloud-ssh'],
  ),
  entry(
    'compare/pro-vs-business',
    'split',
    ['Pro vs Business for shared operations', 'Pro 与 Business 的个人和团队权限'],
    [
      'Compare one operator managing five nodes with a team sharing endpoints, capacity and approved status queries.',
      '比较个人管理五台节点与团队共用入口、节点池和审批查询的差别。',
    ],
    [
      part(
        'Separate access from volume',
        '区分身份和数量',
        'Pro suits one operator managing several machines. Buying more node capacity keeps the account personal and does not add member seats.',
        'Pro 适合一人管理多台机器。增加节点容量仍然属于个人账户，不会增加成员席位。',
      ),
      part(
        'Compare three people',
        '以三人为例',
        'Three separate Pro plans total USD 27 every 30 days. Business costs USD 29 for the owner and two members with a shared 20-node pool and team controls.',
        '三份独立 Pro 每 30 天共 USD 27。Business 为 USD 29，含持有人与两位成员、20 台共享节点和团队权限。',
      ),
      part(
        'Plan offboarding',
        '安排离职撤权',
        'Choose Business when the owner needs to approve team MCP, revoke a seat centrally or share a team SSH endpoint. Review target logins separately.',
        '当持有人需要审批团队 MCP、集中收回席位或发布团队 SSH 入口时选择 Business。目标机账户仍需另行管理。',
      ),
    ],
    [
      'A team seat grants plan benefits. Organization access and shared Vault keys have their own lifecycle.',
      '席位提供套餐权益，组织权限和共享保险库密钥分别管理。',
    ],
    ['plans/pro', 'plans/business', 'features/team-seats'],
  ),
  entry(
    'compare/relay-vs-device',
    'jump-host',
    ['Web relay or a remote device?', '网页中继与设备互联怎么选'],
    [
      'Choose the source by where the target is reachable and which software your current device can run.',
      '根据哪一侧可以到达目标、当前设备能运行什么客户端，选择远程连接来源。',
    ],
    [
      part(
        'Browser on a trusted computer',
        '只有浏览器时',
        'For a destination reachable from the server, open the browser workspace and use an available relay. Concurrent connections count toward the plan limit.',
        '目标从服务端可达时，打开网页工作区使用可用中继。同时运行的连接计入中继并发额度。',
      ),
      part(
        'Target inside a private network',
        '目标在内网时',
        'When only an office machine can reach the target, publish it as a device source. On a supported native client choose that source for the internal host.',
        '只有办公室的机器可达时，将该设备发布为连接来源。在支持的原生客户端为内网目标选择该来源。',
      ),
      part(
        'Desktop protocols',
        '涉及远程桌面时',
        'Server-rendered desktops require a desktop gateway that processes screen and login data. Check gateway availability and trust before choosing that route.',
        '服务端渲染的桌面需要处理画面和登录资料的桌面网关。选择前核对网关是否可用、是否可信。',
      ),
    ],
    [
      'Neither path creates the target user account. Have a valid destination login ready.',
      '两种路径都需要另行准备有效的目标登录账户。',
    ],
    ['features/web-relay', 'features/device-access', 'features/headless'],
  ),
  entry(
    'compare/hosted-ssh-vs-vm',
    'terminal',
    ['Hosted SSH vs a cloud VM', '云端 SSH 和云端 VM 的区别'],
    [
      'A hosted shell maintains a connection to an existing machine. A VM supplies a separate operating system and compute resources.',
      '云端终端维持到已有机器的连接，VM 则提供独立的操作系统与计算资源。',
    ],
    [
      part(
        'Where commands run',
        '命令在哪里运行',
        'With hosted SSH the destination runs every command. Its CPU, storage and account permissions determine what you can do.',
        '云端 SSH 的每条命令都在目标机执行，能力取决于目标机的 CPU、存储和登录账户权限。',
      ),
      part(
        'What a VM adds',
        '虚拟机提供什么',
        'A separate VM is useful for a new workload or operating system. Provide a regional and capacity request and confirm price and term before manual delivery.',
        '新负载或独立操作系统可使用 VM。提交区域和容量需求，确认价格与期限后由运营方人工交付。',
      ),
      part(
        'What starts immediately',
        '哪些能力随订阅生效',
        'Pro includes the hosted session feature and access to the resource request workflow. Any VM has its own provisioning, login and expiry.',
        'Pro 包含托管会话能力和资源申请入口。VM 的开通、登录和到期时间另行安排。',
      ),
    ],
    [
      'If your goal is only to reconnect after closing a laptop, try hosted SSH on your existing server first.',
      '只是希望合上电脑后能重新接回会话时，先在现有服务器上尝试云端 SSH。',
    ],
    ['features/vm', 'features/cloud-ssh', 'solutions/long-jobs'],
  ),
  entry(
    'compare/cloud-vs-local-mcp',
    'snippets',
    ['Local MCP vs Cloud MCP for AI agents', '本机 MCP 和云端 MCP 权限对比'],
    [
      'Match a reporting assistant to read-only status tools or use a locally authorized client for interactive SSH operations.',
      '根据报表查询和实际 SSH 操作的需求，选择云端只读工具或本机授权的 AI 接入。',
    ],
    [
      part(
        'Read status',
        '查看状态',
        'Cloud MCP offers nodes_list and node_checks through a dedicated expiring token. It suits shift reports without interactive machine access.',
        '云端 MCP 通过限期令牌提供 nodes_list 和 node_checks，适合无需进入机器的值班报表。',
      ),
      part(
        'Work on a host',
        '操作主机',
        'An unlocked local workspace or standalone Linux MCP can supply SSH and file tools according to its configuration. Review the host permissions before connecting an agent.',
        '已解锁的本机工作区或 Linux 独立 MCP 可按配置提供 SSH 与文件工具。接入 AI 前核对主机权限。',
      ),
      part(
        'Keep grants separate',
        '隔离授权',
        'Use different client configurations for reporting and execution. A Cloud token cannot sign into the local MCP service or unlock a Vault.',
        '查询和执行分别使用独立客户端配置。云端令牌不能登录本机 MCP 服务或解锁保险库。',
      ),
    ],
    [
      'Local standalone use is free. Cloud account authorization starts at Basic, hosted read-only MCP at Pro.',
      '本地独立使用免费。云账户授权从 Basic 开始，托管只读 MCP 从 Pro 开始。',
    ],
    ['features/cloud-mcp', 'features/team-mcp', 'plans/pro'],
  ),
  entry(
    'partners/affiliate',
    'signin',
    ['AFF referral links and account invitations', 'AFF 推广链接与注册邀请'],
    [
      'Choose a page that fits your audience, track the most recent valid referral and understand the separate invitation requirement.',
      '按受众选择推广落地页，了解最近有效来源的归因规则与独立的注册邀请要求。',
    ],
    [
      part(
        'Create one link per channel',
        '按渠道创建链接',
        'In the user center open AFF, name the campaign and choose a language and landing page. Use distinct links for a tutorial and a community post.',
        '在用户中心打开 AFF，填写推广名称、渠道并选择语言和落地页。教程与社群帖子可分别创建链接。',
      ),
      part(
        'Send invitations separately',
        '另行提供邀请',
        'A referral link records the source. Visitors must still meet registration requirements. In the same browser the last valid click can be used for up to 30 days.',
        '推广链接记录来源，访问者仍需满足注册邀请要求。同一浏览器最近一次有效点击可用于 30 天内的归因。',
      ),
      part(
        'Review applicable terms',
        '核对适用条款',
        'Check the current rate and hold period in your account. A tracked visit alone has no guaranteed payout. Refunds can reverse rewards.',
        '在账户查看当前比例和观察期。一次访问不保证产生收益，退款可能冲回奖励。',
      ),
    ],
    [
      'If no valid campaign is present at registration, an eligible user invitation can supply the referral source.',
      '注册时没有有效推广链接，适用的用户邀请码可提供邀请来源。',
    ],
    ['partners/advertisers', 'partners/invitations', 'compare/free-vs-basic'],
  ),
  entry(
    'partners/advertisers',
    'home',
    ['Advertiser applications and campaign pages', '广告商申请与推广页面'],
    [
      'Submit your channel for review, choose a relevant public page and keep registration and purchase rewards separate.',
      '提交渠道资料等待审核，选择相关公开页面，分别核对注册与付费订单奖励。',
    ],
    [
      part(
        'Describe the placement',
        '说明投放渠道',
        'Provide your business identity, contact method and channel in the advertiser application. Wait for approval before creating ad links.',
        '在广告商申请中填写主体、联系方式与推广渠道。审核通过后可创建广告链接。',
      ),
      part(
        'Match the reader',
        '匹配读者需求',
        'Send Linux readers to the Headless guide and buyers comparing costs to the pricing page. Create a separate campaign for each language and placement.',
        'Linux 读者可以直达 Headless 指南，比较费用的访客可以直达套餐页。每个语言和版位单独创建推广。',
      ),
      part(
        'Check settlement',
        '核对结算',
        'Check the agreed rates, UTC budget window and review status. Registration and purchase rewards are reviewed separately and may be subject to limits.',
        '核对约定费率、UTC 预算周期和审核状态。注册与付费订单奖励分别审核，并受适用额度限制。',
      ),
    ],
    [
      'Review the terms in your advertiser account before publishing. No fixed return is promised.',
      '投放前以广告商账户内的条款为准，收益没有固定承诺。',
    ],
    ['partners/affiliate', 'features/headless', 'plans/business'],
  ),
  entry(
    'partners/invitations',
    'signin',
    ['Account invitations and team seats', '账户邀请码和团队席位'],
    [
      'Understand the order of registration, seat acceptance and access grants when inviting someone to Atermius Cloud.',
      '邀请他人使用 Atermius Cloud 时，依次完成账户注册、席位接受和项目授权。',
    ],
    [
      part(
        'Register an account',
        '先注册账户',
        'Use an applicable account invitation or one-time registration code. A campaign URL alone cannot unlock registration. Ask the inviter for a fresh code if the previous one was used.',
        '使用适用的账户邀请或一次性注册邀请码。推广网址不能单独开启注册。若邀请码已使用，联系邀请人重新提供。',
      ),
      part(
        'Accept the seat',
        '再接受席位',
        'For a Business team, provide the registered username to the owner. Review and accept the team invitation from your own account.',
        '加入 Business 团队时，将已注册用户名提供给持有人。使用本人账户核对并接受席位邀请。',
      ),
      part(
        'Verify project access',
        '最后检查项目权限',
        'Confirm the intended SSH entry, your target credentials and any separate organization or Vault permissions with the project owner.',
        '与项目负责人确认需要使用的 SSH 入口、目标机身份，以及单独的组织或保险库权限。',
      ),
    ],
    ['Registration by itself never grants access to another person’s Vault.', '注册本身不会赋予访问他人保险库的权限。'],
    ['features/team-seats', 'partners/affiliate', 'plans/free'],
  ),
];

import { entry, part } from './core';

export const offers = [
  entry(
    'plans/free',
    'keychain',
    ['Free for personal SSH key sync', 'Free 个人 SSH 密钥同步'],
    [
      'One personal Vault for saved hosts and credentials. Start at USD 0 when each device already has a route to the server.',
      '每人一个保险库，用于同步主机和登录凭据。各台设备都能直达服务器时，从 USD 0 开始。',
    ],
    [
      part(
        'Move one connection first',
        '先同步一条连接',
        'Sign in on your usual machine, select the personal Vault and add a frequently used SSH login. Keep recovery material separate from the device.',
        '在常用电脑登录，选择个人保险库，添加一条常用 SSH 登录记录。恢复材料应另行保管。',
      ),
      part(
        'Verify from another device',
        '在另一端验证',
        'Authorize the second device, open the same Vault and check the host label and key reference. The native client dials the server from its own network.',
        '授权第二台设备，打开相同保险库，确认主机标签与密钥引用。原生客户端从本机所在网络发起连接。',
      ),
      part(
        'What stays local',
        '保留本地功能',
        'Direct client connections and standalone Linux MCP remain available. Web relay connections and registered Cloud nodes start with Basic.',
        '保留原生客户端直连和 Linux 独立 MCP 功能。网页中继和注册云端节点从 Basic 开始提供。',
      ),
    ],
    [
      'If a saved server appears on both devices but only connects at the office, check the network route before changing keys.',
      '两端都能看到主机，却只有办公室能连接时，先检查网络路径再考虑更换密钥。',
    ],
    ['features/vault-sync', 'compare/free-vs-basic', 'solutions/personal'],
    { plan: 'free' },
  ),
  entry(
    'plans/basic',
    'jump-host',
    ['Basic for remote access through your own device', 'Basic 跨设备远程互联'],
    [
      'USD 3 for 30 days or USD 30 for 365 days. Connect through one registered Linux node and use up to 16 simultaneous Web relay connections.',
      '30 天 USD 3，365 天 USD 30。注册一台 Linux 节点，支持最多 16 路 Web 中继并发。',
    ],
    [
      part(
        'Pick the machine that stays on',
        '选一台常开设备',
        'Install the Linux CLI on the device that can reach the private network. Authorize the account, then publish remote access and verify the node in the user center.',
        '在可以到达内网的设备安装 Linux CLI。完成云账户授权，发布远程访问，再到用户中心确认节点。',
      ),
      part(
        'Organize access',
        '整理连接资料',
        'Use up to 25 Vaults and upload attachments. Set a connection source on the visiting device and check one internal target before adding more.',
        '可使用 25 个保险库和附件上传。访问端选择连接来源，先验证一个内网目标，再增加其他连接。',
      ),
      part(
        'Scale connections separately',
        '分开估算并发与节点',
        'A single node can reach several hosts. Count published devices for capacity and simultaneous browser relay connections for the Web limit.',
        '一台节点可以访问多台主机。按发布远程访问的设备数计算节点，按同时使用的浏览器中继连接计算并发。',
      ),
    ],
    [
      'If you only need a second always-on device, compare a one-node pack with the extra tools in Pro.',
      '只缺第二台常开设备时，可以先比较单节点包和 Pro 附加功能。',
    ],
    ['features/headless', 'features/web-relay', 'compare/basic-vs-pro'],
    { plan: 'basic' },
  ),
  entry(
    'plans/pro',
    'terminal',
    ['Pro for hosted SSH and node monitoring', 'Pro 云端 SSH 与节点巡检'],
    [
      'USD 9 for 30 days or USD 90 for 365 days. Keep hosted shells open, check five nodes and let an AI read their status.',
      '30 天 USD 9，365 天 USD 90。保持云端终端、巡检 5 台节点，让 AI 只读查询节点状态。',
    ],
    [
      part(
        'Leave the client',
        '离开客户端',
        'Start a hosted SSH session before leaving the workstation. Return through the same account while the server session remains alive.',
        '离开工作站前启动云端 SSH 会话。只要服务端会话还在运行，就能用同一账户重新进入。',
      ),
      part(
        'Follow the fleet',
        '查看节点状态',
        'Pro includes 75 Vaults, 32 Web relay connections and five Headless nodes. Schedule checks and give a reporting tool read-only Cloud MCP access.',
        '包含 75 个保险库、32 路 Web 中继并发和 5 台 Headless 节点。安排巡检，为报表工具授权只读云端 MCP。',
      ),
      part(
        'Request infrastructure',
        '按需申请资源',
        'Request a regional jump host or VM with a description of the workload. Confirm availability and cost with the operator separately.',
        '需要区域跳板或 VM 时，描述工作负载并提交资源申请。可用性和费用与运营方单独确认。',
      ),
    ],
    [
      'For a task that must survive a service restart, use a process manager on the destination.',
      '任务若必须跨越服务重启，请在目标机使用进程管理器。',
    ],
    ['features/cloud-ssh', 'features/cloud-mcp', 'features/vm'],
    { plan: 'pro' },
  ),
  entry(
    'plans/business',
    'split',
    ['Business for a three-person operations team', 'Business 三人运维团队'],
    [
      'USD 29 for 30 days or USD 290 for 365 days. One owner and two invited members share a pool of 20 Headless nodes.',
      '30 天 USD 29，365 天 USD 290。持有人和两名受邀成员共用 20 台 Headless 节点额度。',
    ],
    [
      part(
        'Invite existing accounts',
        '邀请已注册成员',
        'Enter each registered username under team seats. Acceptance activates the seat. Keep organization membership and Vault key delivery as separate decisions.',
        '在团队席位中填写已注册用户名。成员接受后席位生效，组织成员关系和保险库密钥交付另行管理。',
      ),
      part(
        'Share a specific route',
        '按需共享入口',
        'Publish the SSH endpoints intended for the team. Each person still needs network reachability and their own target credentials. Plan around 200 Vaults and 64 Web relay connections.',
        '发布团队需要的 SSH 入口。成员仍需目标可达并使用各自的登录凭据。套餐额度为 200 个保险库和 64 路 Web 中继并发。',
      ),
      part(
        'Review AI access',
        '审核 AI 访问',
        'Approve team MCP requests individually, check the nodes shared with that member and review the audit history when responsibilities change.',
        '逐一审批团队 MCP 申请，核对向该成员共享的节点。职责变更时检查审计记录。',
      ),
    ],
    [
      'A paid seat does not grant instance administrator privileges. Assign administration separately.',
      '付费席位不会授予实例管理员权限。后台管理角色需要单独分配。',
    ],
    ['features/team-seats', 'features/team-mcp', 'solutions/on-call'],
    { plan: 'business' },
  ),
  entry(
    'plans/node-packs',
    'home',
    ['Headless node pack prices and examples', 'Headless 节点加购价格与算例'],
    [
      'Add 1, 5 or 10 nodes to a paid plan for 30 days. Compare USD 1, USD 4 and USD 7 packs against the number of devices you actually publish.',
      '付费主套餐可叠加 30 天节点包。按实际发布的设备数选择 1 台 USD 1、5 台 USD 4 或 10 台 USD 7。',
    ],
    [
      part(
        'Count the gap',
        '计算差额',
        'Subtract included nodes from the number of machines publishing remote access. Exclude saved SSH targets and CLI installations that only sign in.',
        '从发布远程访问的机器数减去主套餐名额。排除普通 SSH 目标和只登录未发布的 CLI。',
      ),
      part(
        'Price the next device',
        '计算新增成本',
        'A Basic account publishing two nodes needs one extra slot. For 30 days, USD 3 plus USD 1 totals USD 4. Six nodes fit Basic plus a five-pack at USD 7.',
        'Basic 发布两台节点，需要另加一个名额，30 天合计 USD 4。发布六台可选 Basic 加五台包，合计 USD 7。',
      ),
      part(
        'Check both dates',
        '核对两个到期日',
        'Packs run on their own 30-day clock. A 365-day base plan does not change the pack period. The subscription owner manages team capacity.',
        '节点包独立计时 30 天。主套餐购买 365 天不会改变加购周期。团队额度由订阅持有人管理。',
      ),
    ],
    [
      'Pausing an unused node releases capacity immediately. Check the inventory before buying more.',
      '暂停闲置节点即可释放名额。加购前先核对现有清单。',
    ],
    ['features/headless', 'plans/basic', 'plans/pro'],
    { plan: 'basic' },
  ),
  entry(
    'plans/renewal',
    'sync',
    ['Renewal, expiry and overlapping plans', '续费、到期与套餐重叠规则'],
    [
      'Understand how 30-day and 365-day periods combine and what changes if you let the subscription expire.',
      '了解 30 天与 365 天套餐如何顺延、不同档位同时有效时如何计算额度，以及到期影响。',
    ],
    [
      part(
        'Renew the same tier',
        '同档续费',
        'A same-tier renewal extends the series, including when switching between 30 and 365 days. Check the quoted term and USD amount before placing the order.',
        '同一档位在 30 天与 365 天之间切换也会顺延。提交订单前核对期限和美元金额。',
      ),
      part(
        'Compare overlapping tiers',
        '核对重叠期',
        'For different active tiers, Vault and Web relay limits take the highest applicable value. For example, Basic plus Pro gives 75 Vaults during the overlap.',
        '不同档位同时生效时，保险库和中继并发各取较高值。例如 Basic 和 Pro 重叠期间可使用 75 个保险库。',
      ),
      part(
        'Plan for expiry',
        '安排到期交接',
        'When the paid term ends, existing data is retained and limits return to the applicable level. Review published nodes and transfer active tasks before the date.',
        '付费期结束后保留已有数据，额度回落至适用档位。提前检查发布的节点，交接进行中的任务。',
      ),
    ],
    [
      'Orders are for fixed periods. Check the separate end date of each node pack.',
      '订单按固定期限购买。每个节点加购包的到期时间需单独查看。',
    ],
    ['plans/node-packs', 'plans/free', 'compare/pro-vs-business'],
  ),
];

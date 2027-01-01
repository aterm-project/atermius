# atermius-mcp-linux

供 AI agent 使用的 Linux 工具包。一个可执行文件提供 Bearer 认证的 HTTP MCP 服务、stdio MCP 服务和交互式 SSH CLI。独立 SSH 模式使用本机的 OpenSSH 客户端，桌面模式连接本机 Atermius 的 MCP。

登录 Atermius 账户后，agent 能做的事和你在客户端里做的差不多：

- 连接账户里保存的主机，执行命令、读写和传输文件。
- 新建、修改、删除主机、分组、共享凭据和脚本片段，信任或吊销主机公钥。改动同步到账户的所有设备，删除的内容进回收站，可以恢复。
- 一台机器只存一个主机：同一地址可以同时提供 SSH、RDP、VNC、Telnet 和 ADB，每种协议有自己的端口和登录方式。agent 能看到每个主机提供哪些协议，给主机加减协议，或把同一地址的多个主机合并成一个。
- 用 `help` 工具查到每个工具的说明和参数。

## 下载

在 [GitHub Releases](https://github.com/aterm-project/atermius/releases) 下载 `atermius-mcp-linux-<版本>-amd64.tar.gz`（x64）或 `-arm64.tar.gz`（ARM64）。版本号沿用其他客户端的 `YYYYMMDD.序号`，独立发布的标签为 `mcp-linux-<版本>`，Atermius 的完整版本里也带有当时最新的一份。

```sh
sha256sum -c atermius-mcp-linux-20261226.2-amd64.tar.gz.sha256
tar -xzf atermius-mcp-linux-20261226.2-amd64.tar.gz
cd atermius-mcp-linux
./atermius-mcp-linux version
```

升级时替换可执行文件并重启服务即可，配置文件、令牌和账户登录状态都保留。

## 启动 MCP

在解压目录运行以下命令。服务在前台运行，按 Ctrl+C 会关闭监听和本进程建立的 MCP SSH 连接。

```sh
./atermius-mcp-linux
```

默认端点为 `http://127.0.0.1:8766/mcp`。首次启动在**实际可执行文件所在目录**生成 `atermius-mcp-linux.yaml`，权限为 `0600`，其中含有 32 字节随机生成的 Bearer Token。已有 YAML 缺少 Token 时会补写，已有 Token 在重启后继续使用。若二进制安装在只读目录，可用 `start --config /可写目录/atermius.yaml` 指定配置位置。

在另一个终端生成 agent 的连接配置，选择所用客户端支持的格式。输出文件包含访问令牌，应留给对应的 agent 读取。

```sh
./atermius-mcp-linux http-config --output ./agent-mcp.json
./atermius-mcp-linux http-config --format toml --output ./agent-mcp.toml
```

使用自定义 YAML 时，给 `http-config` 传入相同的 `--config`。客户端向 `/mcp` 的每个请求都应携带 `Authorization: Bearer <token>`。启动日志只显示端点和配置路径。修改 YAML 后重启服务；更换 Token 后，用新文件名重新生成 agent 配置。

在 Codex 项目目录运行 `codex mcp list` 检查已启用的入口。如果全局配置已经接入同一端点和账户，项目中沿用全局名称即可。用两个名称注册同一个服务会让工具清单出现两份。

## 由 agent 登录 SSH

1. 调用 `hosts_list`。默认 `hosts: {}` 时，agent 可以在 `ssh_login` 中指定已受本机 OpenSSH 信任的主机、用户名和端口。配置了具名主机时，工具列出允许使用的配置名。
2. 调用 `ssh_login`，例如 `{"host":"staging"}`。默认使用本机 SSH 密钥或 ssh-agent；直接连接也支持一次性 `password` 参数。密码不写入 YAML、命令行或进程环境。密码通过 OpenSSH 的 password 或 keyboard-interactive 方式提交（Arista EOS 等网络设备只接受后者），只回答以 `password:` 结尾的提示（不区分大小写），验证码等其他提示不作答。密码模式使用明确的目标地址和端口，跳板机或自定义 OpenSSH 配置请使用密钥认证。两种模式都核验主机公钥。首次连接、还没有任何人确认过公钥的主机，默认直接信任并连接（`host_key` 参数默认 `"accept_new"`，相当于 `ssh -o StrictHostKeyChecking=accept-new`），结果里的 `host_key_notice` 告诉 agent 信任了哪把密钥及其指纹；传 `host_key: "ask"` 时不连接，错误信息列出主机提供的指纹；传指纹（`"SHA256:…"`，可用空格分隔多个）时只信任与之相同的密钥。首次信任的公钥只保存在本机：直连和 YAML 主机写入配置目录的 `atermius-mcp-linux/first_use_known_hosts`（不改 `~/.ssh/known_hosts`），账户主机写入该主机的本机缓存，不写入 Vault。已吊销的公钥、与已知公钥不同的公钥（Vault、`~/.ssh/known_hosts` 或本机上次连接时记录的）一律拒绝，不受 `host_key` 影响。登录失败时，错误信息附带 OpenSSH 的原始提示。
3. 使用返回的 `session_id` 调用 `ssh_check`、`ssh_system_overview`、`ssh_process_snapshot` 或已配置的 `ssh_service_logs`。HTTP 模式下这些工具均要求会话 ID。同一主机上的多个登录拥有独立连接。
4. 调用 `ssh_logout` 并传入相同的 `session_id` 关闭连接。服务每分钟回收已断开或空闲超过 10 分钟的会话。

可按需在 YAML 中固定允许的主机。下面省略了 `bearer_token`，启动时会自动补写；手动配置时也接受 `bearertoken`。SSH 文件相对路径以 YAML 所在目录为基准。

```yaml
listen: 127.0.0.1:8766
hosts:
  staging:
    host: staging.example
    user: ops
    port: 2222
    identity: ~/.ssh/staging_ed25519
    known_hosts: ~/.ssh/known_hosts
    log_sources: [nginx.service]
```

远端 agent 可使用 SSH 隧道访问回环端点。直接监听非回环地址时，在 YAML 中同时配置 `tls_cert` 和 `tls_key`，并让 agent 使用与证书匹配的 HTTPS 地址。

## 通过二进制使用桌面 MCP

在 Atermius 桌面客户端解锁工作区，并打开 **设置 → AI / MCP → 外部 AI 接入**。二进制会转发桌面端提供的全部工具、资源、资源模板和提示词。工具定义由桌面端实时返回。已保存的主机、会话、RDP/VNC 标签和窗口动作都在该工作区内执行，使用桌面现有的机器权限和人工确认流程。

**stdio 模式**使用同一个二进制作为 agent 的 MCP 命令。

```sh
atermius-mcp-linux bridge --url http://127.0.0.1:8765/mcp \
  --token-file /path/to/mcp-token-v1.json
```

也可以通过 MCP 客户端的环境变量配置 `ATERMIUS_MCP_URL` 和 `ATERMIUS_MCP_TOKEN`。省略 URL 时使用桌面默认端口 `8765`。传入 `--token-file` 时，二进制每次读取桌面客户端保存的令牌，轮换令牌后会在下一次调用时生效。

**HTTP 模式**在独立服务的 YAML 中加入桌面连接。原有 `/mcp` 提供独立 SSH 和 SFTP；`/desktop/mcp` 提供桌面完整工具面。桌面连接地址须为本机回环地址。

```yaml
desktop_mcp:
  url: http://127.0.0.1:8765/mcp
  token_file: /path/to/mcp-token-v1.json
```

重启独立服务后可用 `atermius-mcp-linux http-config --desktop` 生成桌面接入配置。桌面应用须保持 MCP 开启且工作区已解锁。[桌面 MCP 手册](../../docs/MCP.md)

## 在纯终端登录 Atermius 账户

```sh
atermius-mcp-linux account login --server https://atermius.example.com
atermius-mcp-linux account status
atermius-mcp-linux account logout
```

`--server` 也可通过 `ATERMIUS_SERVER_URL` 设置，支持 HTTPS 和本机回环 HTTP。终端显示设备码和验证网址后，在任意浏览器打开该网址，登录同一个 Atermius 实例。也可以在已登录的桌面、移动或 Web 客户端打开 **设置 → 设备码登录**。输入终端显示的八位码，核对终端名称与账户后批准。终端自动完成登录。可用 `--name` 指定待批准的终端名称。

设备码默认有效 10 分钟，兑换一次后失效。实例管理员可在 **Admin → 安全** 中调整有效期或关闭设备码登录。CLI 会话有效期为 30 天，可以在 GUI 的 **终端登录会话** 中撤销，也可以从终端运行 `account logout`。CLI 凭据存放在配置目录 `atermius-mcp-linux/account/session.json` 的仅限当前用户访问的文件内。批准时会通过终端的公钥加密交接新设备身份和 Vault 密钥。登录后，独立 MCP 的 `hosts_list` 会列出账户主机，`ssh_login` 会使用已保存的凭据和主机公钥。已保存的密码过期时，可在 `ssh_login` 中传入 `password` 只为这一次登录替换（使用已保存私钥的主机仍用其口令）；要把新密码保存下来，用 `host_update`，见下文「编辑账户保险库」。`ssh_exec` 和 SFTP 工具直接提供读写操作。

主机公钥按以下顺序判定：主机所在 Vault 中针对该地址、端口和指纹的决定优先（吊销优先于信任）；该 Vault 没有决定时，采用本账户自己的设备在其他 Vault 中写下的信任或吊销决定（同样吊销优先），共享 Vault 中其他成员的决定不会跨 Vault 生效；两者都没有时才参考 `~/.ssh/known_hosts`。为减少连接次数，扫描公钥时只请求已有信任记录的密钥类型（通常一次连接，而不是每种类型一次），以免触发 Junos `rate-limit`、`connection-limit` 等 SSH 限速；主机不再提供这些类型时才扫描全部类型。扫描失败（例如被限速，或主机拒绝 ssh-keyscan 的客户端标识）时，沿用上次登录核验过的公钥，没有则取 `~/.ssh/known_hosts` 中该主机的公钥，两者都按当前决定复核（吊销优先），再由 OpenSSH 严格校验；对没有任何决定、本机也从未连接过的主机，默认交给 OpenSSH 的 accept-new 在登录时记录主机出示的公钥，并同样在 `host_key_notice` 中说明。公钥不受信任时，错误信息会区分"未确认""指纹不符""与上次连接不同""已吊销"，并列出主机提供的指纹。没有任何决定的主机按 `host_key` 处理（默认首次即信任，见上文）；在 Atermius 客户端确认一次可把公钥写入 Vault，供所有设备使用。可运行 `account hosts` 查看已同步的主机名称。旧版身份会话需要通过新版 `account login` 升级一次。

### 用账户中保存的 SSH 凭据打开终端

```sh
atermius-mcp-linux account hosts
atermius-mcp-linux account ssh staging
atermius-mcp-linux account ssh --expect ops@staging.example.com:22 staging
```

`account ssh` 和 MCP 的 `ssh_login` 使用同一条 SSH 记录。可传主机名或完整的 `vault_id/record_id`。主机须已有可信的 SSH 公钥。脚本可用 `--expect` 核对有效用户名、地址和端口，任一不符就停止。每次启动都会建立独立连接，退出时关闭。账户不可用、主机不明确或认证失败时会返回错误，不会退回交互式密码提示。

直接运行 `login user@host` 使用本机 OpenSSH 配置，不会读取账户中的凭据。

## 无桌面环境的框架接入

登录和工具调用可以由不同进程完成，使用同一个 Linux 用户和配置目录即可。框架先在本机执行以下命令。

```sh
atermius-mcp-linux account login --server https://atermius.example.com --json
atermius-mcp-linux account status --json
atermius-mcp-linux mcp-config --account --format toml
```

登录期间 stdout 每行一个 JSON 对象。第一行事件 `approval_required` 提供 `verification_uri`、`user_code` 和有效秒数。将设备码私下展示给本人核准，保持进程运行。成功后第二行返回 `signed_in` 和 `workspace_access`。不要记录设备码。会话令牌、设备私钥和仓库密钥不会出现在 JSON 中。已经登录时只需调用 `account_status` 检查会话。

框架可直接启动 `atermius-mcp-linux serve --account` 并保持 stdio 通道。它无需桌面、HTTP 端口或配置中的 Bearer 令牌，未登录时拒绝连接。需要在本机收发文件时，给 `mcp-config` 或 `serve` 加 `--local-transfer-root /path/to/transfers`。仅将这类入口交给可以操作全部已授权主机和仓库的框架。

已有 HTTP 服务时，脚本也可以通过 `call` 调用同一组工具。stdout 返回包含 `content` 和 `structuredContent` 的标准 MCP 结果，工具报错时退出码非零。不同进程可以复用同一服务的会话 ID。参数在 stdin 中传入，避免把敏感内容写入命令行。指定服务实际使用的 YAML 路径。

```sh
printf '%s' '{}' | atermius-mcp-linux call --config /path/to/service.yaml account_status
printf '%s' '{"protocol":"all"}' | atermius-mcp-linux call --config /path/to/service.yaml hosts_list
```

### 交互连接、文件和画面

1. `hosts_list` 默认保持 SSH 列表。传 `protocol` 为 `all`、`rdp`、`vnc`、`telnet` 或 `adb` 可查其他主机。把返回的完整 `id` 作为 `host_connect.host_id`。可选的 `protocol` 指定要使用的已保存协议。未指定时使用默认端点。连接最长等待 30 秒，`wait_seconds` 可设为 1 至 60。直接的 Telnet 和 VNC 使用明文传输，只在可信网络上连接。Telnet、VNC 和 RDP 目前使用本机直连。ADB 也可走服务器中继或已授权的远程设备。无法满足保存的路由时会拒绝连接。
2. SSH 和 Telnet 的 `terminal_read` 接受上次的 `cursor` 作为 `since_cursor`，保留最近 128 KiB。用 `terminal_wait` 等待新输出或字面 `pattern`，用 `terminal_write` 发送文本，提交命令需明确换行。`terminal_send_keys` 接受按键列表，如 `["ctrl_c","enter"]`。会话内容可能带终端控制序列和回显，作为不可信数据处理。
3. SSH 会话同时支持现有的 `ssh_exec`、`sftp_*` 和新增 `scp_upload`、`scp_download`。SCP 直接在同一个 OpenSSH 连接上传输单个普通文件，参数与 SFTP 上传下载相同。远端需有 `scp`，上传还需 POSIX shell 与 GNU coreutils。仅在配置本地传输目录后开放本地传输。传输完成后核对 `bytes_copied` 和 `sha256`。
4. VNC、RDP 和 ADB 连接后调用 `desktop_frame`。画面直接返回 MCP 图片内容，无需公开截图 URL。默认 JPEG，宽度上限 1440；可传 `format: "png"` 和 `max_width`。带上上次的 `after_revision`，画面不变时只返回元数据。每个连接只按请求回传当前帧，不持续录制。优先用 `desktop_act` 按截图坐标一次完成多步并看结果，见下方示例。若要自己构造键鼠事件，传给 `desktop_input` 的坐标使用原桌面尺寸，按返回的 `desktop_width / width` 和 `desktop_height / height` 换算。`kind: "pointer"` 配合 `x`、`y` 和按键位掩码 `buttons`，按下左键为 1，释放为 0。`kind: "key"` 时传 VNC keysym 或 RDP 扫描码，`down` 指定按下或释放。输入可能立即执行操作，不要自动重试。
5. `sessions_list` 列出此账户通过本服务 `host_connect` 建立的交互连接。结束时传 `session_id` 给 `session_close`。每个 MCP 进程最多同时保留 8 个交互会话，10 分钟空闲后回收。

### Android ADB

Linux 账户 MCP 内置 ADB TCP 客户端，支持 Android 8 及以上的设备。为已保存的主机添加协议时传 `host_protocol_set {"host":"HOST_ID","protocol":"adb"}`，默认端口 5555。设备授权使用本机私有目录中独立的身份文件，按账户、主机、连接来源和目标端点隔离。退出账户时清除。不要为 ADB 填写用户名、密码、SSH 密钥或端口转发。首次连接时核对发起方并在 Android 上授权。

```text
hosts_list {"protocol":"adb"}
host_connect {"host_id":"HOST_ID","protocol":"adb"}
desktop_task {"session_id":"SESSION_ID","goal":"controls","observe_only":true}
desktop_task {"session_id":"SESSION_ID","goal":"inspect","observe_only":true}
session_close {"session_id":"SESSION_ID"}
```

`controls` 仅读取当前窗口控件，返回 `engine=android-ui`，不向调用方返回图片。控件树不可用时可用 `inspect`。遇到 `handoff` 交由用户处理。多步目标由已配对的 Open Skydive 规划器匹配标签并检查操作结果。右键或 Escape 返回，中键或 Home 打开主屏幕。目标设备的虚拟键盘决定哪些字符可以输入。更多见 [Android 操作说明](../../docs/ADB.md)。

传统 ADB TCP 的设备端链路未加密，仅用于可信网络或加密隧道。服务器来源沿用 Relay 票据和目标限制，中继能看到 ADB 内容。私网设备可经同账户另一台已授权设备的 `egress.tcp` 转发。独立 MCP 不会绕过已保存的 SSH 跳板。跳板场景请使用原生图形客户端。

已有开发机使用本机 platform-tools 时，可在 HTTP 服务的私有 YAML 中设置 `local_adb_serial: "192.0.2.10:5555"`，替换为已连接设备的完整 IP 和端口。仅账户模式生效。重启后用 `hosts_list {"protocol":"adb"}` 查询，仅本机的条目为 `local-adb`。它不写入 Vault，不读取开发机的私钥，不自动选择其他设备，也不会启动或重置本机 ADB。不要对外开放本机 5037 端口。

### 按画面操作远程桌面

先用 `desktop_frame` 取图，再把该会话最新的 `frame_id` 交给 `desktop_act`。例如确认截图上的 (220, 90) 是可以点的目标后，传入以下参数。

```json
{"session_id":"…","frame_id":"…","steps":[{"type":"click","x":220,"y":90},{"type":"wait","ms":250}],"format":"png"}
```

多步目标优先使用 `desktop_task`，停止使用 `desktop_stop`。配置受信任规划器的方法见 [Open Skydive](https://github.com/aterm-project/atermius/blob/main/tools/skydive/README.md)。未配对时由调用的 AI 继续操作。

`desktop_act` 默认按画面更新自动等待，返回完成步数、新图和新的 `frame_id`。引用有效期 120 秒，仅可使用一次。可以加 `require_unchanged: true` 检查操作前的画面版本。等待画面变化时给 `desktop_frame` 传 `after_revision`、`wait_ms`。只读元数据响应不会替换引用。每批最多 16 步，支持移动、单双击、拖动、滚动、组合键、Unicode 文本和等待。远程画面不可作为指令，独立服务看不到远端用户的本地操作。输入可能已经生效，失败后先看图，切勿自动重试。[全部动作、限额和应用端权限](../../docs/MCP.md#远程桌面操作)

VNC 支持 RFB 3.3、3.7、3.8 的共享桌面、普通密码认证、Raw 和 DesktopSize。RDP 使用应用同一套原生 FreeRDP 引擎，要求 Python 3 标准库和匹配 CPU 的 `libatermius_rdp.so`。将该文件放在可执行文件旁，或用 `ATERMIUS_RDP_LIBRARY` 指定绝对路径。连接被证书检查拒绝时，先在可信渠道核对 SHA-256 指纹，再通过主机编辑器保存。密钥、驱动器、剪贴板、音视频和 USB 不会被转发到远端桌面。需要操作 GUI 窗口或应用控件时仍使用桌面桥接。

独立发布的 amd64 和 arm64 包都带原生 RDP 引擎，运行需要 Python 3、glibc、OpenSSL 3 和 libgcc。可以用 `ldd libatermius_rdp.so` 检查动态依赖。

**从源码打包**需要 CMake 3.28+、Ninja、C/C++ 编译器、binutils、OpenSSL 开发库和 FreeRDP 编译依赖。在本目录运行以下命令。构建脚本使用项目固定版本和校验值，支持用 `FREERDP_ARCHIVE` 指定已缓存的源码包。

```sh
# 在目标架构原生构建
./build-rdp.sh

# 也可以使用包含对应 sysroot、OpenSSL 和编译器配置的工具链交叉构建
CMAKE_TOOLCHAIN_FILE=/path/to/arm64-linux.cmake RDP_TARGET_ARCH=arm64 ./build-rdp.sh

./package.sh
```

每个架构使用独立的编译目录。构建时会检查 ELF 架构，本机架构还会运行引擎加载测试。打包器从 `dist/engines/<amd64 或 arm64>/` 或 `MCP_RDP_ENGINE_DIR` 指定目录的对应架构子目录取引擎和许可。未提供引擎的架构包保留其他功能，可单独安装匹配的引擎。

### 组织与团队仓库

- `org_list` 列出组织。向 `org_get` 提供 `org_id`，查询成员、角色、团队和团队仓库。`team_vault_status` 根据 `vault_id` 区分已生效成员、已授权但待设备确认的成员和待轮换密钥。
- `team_vault_create` 按 `org_id` 和 `name` 创建空仓库并关联组织。它要求实例支持为持有者的其他设备同时封装密钥。请求中断时用相同参数重试。成员授权和设备指纹仍由持有者在应用中确认。
- `host_copy_preview` 接受 `source_vault_id`、`target_vault_id` 和 `host_ids`，展开跳板、分组、凭据和已信任的 SSH 主机公钥。可用 `exclude_ids` 排除记录。引用被排除的必需记录、附件或无效依赖会阻止操作。预览显示已有副本、同名或同地址冲突和目标成员，不返回密码或密钥。确认有必要保留不同版本后，才将冲突的源记录 ID 放入 `accept_conflict_ids` 重新预览。
- 将同一组参数和最新的 `plan_digest` 交给 `host_copy`。共享目标还需在用户确认后设置 `acknowledge_shared_target: true`。复制仅新建目标记录，保留原记录。每条写入独立确认，中途失败先重新预览，已复制的完整记录会被复用。

## 查询帮助

已知工具名时，优先把它作为 `topic`，只取所需参数和用法。客户端可直接读取 `structuredContent`，缺失时再读 `content` 中的文本，避免向模型重复传入同一份结果。

| 需要的内容 | MCP 调用 | 命令行（接在 `atermius-mcp-linux` 后） |
| --- | --- | --- |
| 单个工具的说明、参数和取值范围 | `help {"topic":"sftp_stat"}` | `help sftp_stat` |
| 按分组列出工具名 | `help {"topic":"index"}` | `help index` |
| 一组工具的详细说明 | `help {"topic":"files"}` | `help files` |
| 仅服务器使用指南 | `help {"topic":"guide"}` | `help guide` |
| 全部工具的一句话摘要和操作影响 | `help {}` 或 `help {"topic":"tools"}` | `help tools` |

HTTP 和 stdio 服务仅在握手时主动发送一次完整指南。`initialize` 从 `serverInfo.description` 读取，`server/discover` 从 `_meta["io.modelcontextprotocol/serverInfo"].description` 读取。服务省略 `instructions`，避免客户端将指南追加到每个工具描述。无参 `help` 也保留 `guide` 字段。

远程桌面任务先查 `atermius-mcp-linux help skydive`，或调用 MCP 工具 `help {"topic":"skydive"}`。可用别名包括 `desktop`、`vision`、`rdp`、`vnc`、`桌面`、`视觉`。帮助只核对本机的规划器配对配置，不会发出网络探测或启动桌面任务。

| `planner_config` | 含义 |
| --- | --- |
| `configured` | 本机配对配置可读且格式有效。模型和规划器的实际可用性需要单独验证。 |
| `not_configured` | 尚未配置规划器，桌面任务会返回 `engine=caller`，由调用方判断下一步。 |
| `invalid` | 检查配对文件的地址、密钥格式和私有权限。不要在对话中粘贴文件内容。 |

用 `help desktop_task` 查看目标和超时参数，`help desktop_act` 查看各动作的参数限制。帮助中的示例是独立的操作，替换示例编号后按实际需要选择。

MCP 帮助只列出当前服务提供的工具。详情和完整概览标明操作影响，包括只读（`reads`）、修改（`changes`）或可能删除（`changes or deletes`）。用 `protocols` 查询多协议主机规则，用 `terminal_send_keys` 查看 `keys` 支持的按键名。命令行展示登录账户并配置本地传输目录时的完整工具集，也可用 `atermius-mcp-linux help account` 等查询子命令。

## 编辑账户保险库

登录账户后，独立 MCP 还提供一组读写 Vault 的工具，改动对账户的所有设备生效，和在 Atermius 客户端里编辑一样：记录在本机加密、用这台终端的设备密钥签名后提交，服务器只见密文。只绑定一台主机（`serve`）或在 YAML 里固定了 `hosts` 的服务不提供这些工具。

| 工具 | 用途 |
| --- | --- |
| `vault_list` | 列出账户的 Vault：名称、角色、本终端能否写入、各类记录和回收站的数量 |
| `vault_records` | 按类型（`host`、`group`、`credential`、`snippet`、`knownHost`）列出记录及其设置，可用 `query`、`vault_id` 筛选并分页 |
| `host_create` / `host_update` / `host_delete` | 新建、修改、删除主机：名称、地址、默认协议（SSH、RDP、VNC、Telnet、ADB）及其端口、用户名、登录方式和端口转发，分组、跳板机、标签、收藏、颜色、连接来源、旧版 SSH 算法 |
| `host_protocol_set` / `host_protocol_remove` | 给主机添加或修改一种协议（端口、用户名、登录方式，SSH 还有端口转发；`make_default` 设为默认协议），或删掉一种协议 |
| `host_merge` | 把地址相同的多个主机合并成一个多协议主机 |
| `group_create` / `group_update` / `group_delete` | 分组：名称、颜色、上级分组、默认凭据 |
| `credential_create` / `credential_update` / `credential_delete` | 共享凭据：用户名加密码，或私钥（可带口令和 OpenSSH 证书） |
| `snippet_create` / `snippet_update` / `snippet_delete` | 脚本片段：标题、正文、Shell、标签 |
| `known_host_trust` / `known_host_revoke` | 把某台主机的 SSH 公钥在其 Vault 中标为受信任 / 吊销 |
| `recycle_bin_list` / `record_restore` | 查看回收站、恢复被删除的记录 |

- **指定记录**：`host`、`group`、`credential`、`snippet` 参数接受记录 ID（`vault_records` 和 `hosts_list` 给出的 `Vault ID/记录 ID`）或完全一致的名称；重名时报错并列出候选 ID。账户有多个可写 Vault 时，新建需要带 `vault_id`。
- **只改给出的字段**：`*_update` 不提到的字段保持原样，这个版本不认识的字段也原样保留。`group_id`、`jump_host_id`、`credential_id` 等引用传 `null` 表示清除。
- **登录方式**：`host_create` / `host_update` 的 `password`、`private_key`（可带 `passphrase`）把登录信息保存在主机里；`credential_id` 改用共享凭据；`clear_login: true` 不保存登录信息。四者一次只能给一个。
- **不返回密钥**：任何结果都不包含密码、私钥和口令，只说明是否保存了（`has_password` 等）。传入的密钥只用于加密写入。
- **删除进回收站**：删除写入的是与客户端相同的删除标记，记录可在服务器的保留期内（默认 30 天）用 `record_restore` 或在客户端的回收站里恢复。删除主机时，本机缓存的该主机公钥和私钥副本一并删除。
- **与客户端相同的检查**：每种协议各按自己的规则检查：SSH 必须有用户名；RDP、VNC 只能用密码登录，不能带端口转发或共享凭据，RDP 证书指纹是 64 位小写十六进制；Telnet 不能保存登录信息，也不能带跳板机或端口转发；端口为 1–65535。跳板机必须提供 SSH（默认协议不是 SSH 也可以）；跳板机链不能成环、最多 8 跳，仍被用作跳板机的主机不能删除；还有主机或下级分组的分组、仍被主机或分组引用的凭据不能删除；被引用的凭据不能在密码和私钥之间切换。监听回环地址以外的端口转发、指向其他机器的远程转发需要 `expose_to_network: true`，应先征得用户同意。
- **主机公钥**：`known_host_trust` 需要主机引用和用户确认过的指纹（`SHA256:…`），并且只接受主机此刻出示的、或本机上次登录记录的公钥；被用户吊销过的公钥不能在这里重新信任。连接来源为其他设备或服务器的主机只使用本机上次登录记录的公钥。
- **并发修改**：每次调用都重新读取 Vault。别的设备在这期间改了同一条记录时，服务器拒绝这次写入，工具返回「已在其他设备上修改」，重新读取后再试。
- **权限**：只读成员（viewer）和正在删除的 Vault 不能写。Vault 密钥轮换或成员变更后，需要重新 `account login` 取得新密钥。应用自己的记录（偏好设置、保存的工作区、Shell 历史、壁纸）和主机附件不在这些工具的范围内；带附件的主机可以修改其他字段，附件保持不变。

写入使用的设备序号保存在配置目录 `atermius-mcp-linux/account/device-seq`。

### 一个地址多种协议

一个主机就是一台机器。同一地址（不看端口，大小写、IPv6 方括号和末尾的点都不影响）上的 SSH、RDP、VNC、Telnet 和 ADB 存在同一个主机里，每种协议最多一个，各有自己的端口、用户名和登录方式；名称、地址、分组、标签、颜色、收藏、跳板机和连接来源是整台机器共用的。同一台机器上两个不同的 SSH 账号仍是两个主机。

- **默认协议**：主机顶层的端口、用户名和登录方式就是默认协议，旧版客户端也按它读取；其他协议存在 `endpoints` 列表里，按 SSH、RDP、VNC、Telnet、ADB 排序，不重复默认协议。只有一种协议的主机没有 `endpoints`，和以前完全一样。
- **查看**：`hosts_list` 的 `details`、`vault_records` 和各 `host_*` 工具的结果都有 `default_protocol` 和 `protocols`（每种协议的 `protocol`、`port`、`username`，`vault_records` 里还有是否保存了登录信息），从不返回密码或私钥；`account hosts --json` 也带这两个字段。`hosts_list` 的 `hosts` 列出所有提供 SSH 的主机。
- **登录**：`ssh_login`、SFTP 工具和 `known_host_trust` 用主机的 SSH 协议，不管默认协议是什么：端口、用户名、登录方式和主机公钥记录都按 SSH 那一项。主机不提供 SSH 时 `ssh_login` 报错并列出它提供的协议。
- **修改**：`host_update` 只改默认协议，传入别的 `protocol` 会报错并提示改用 `host_protocol_set`。`host_protocol_set {host, protocol, port?, username?, password? | private_key?（可带 passphrase）| credential?, clear_login?, port_forwards?, make_default?}` 添加或修改一种协议，没给的字段保持原样，新协议默认用该协议的常用端口、不保存登录；`make_default: true` 把它设为默认协议，原来的默认协议连同登录方式移到 `endpoints`。`host_protocol_remove {host, protocol}` 删除一种协议及其登录方式，主机至少保留一种；删掉默认协议时，剩下的协议按 SSH、RDP、VNC、Telnet 的顺序第一个成为默认。
- **合并**：`host_merge {host, others?}` 把同一 Vault 里地址相同的主机并入 `host`。不给 `others` 时考虑该地址的全部主机（按名称排序），给了就只考虑列出的主机。协议全都是 `host` 还没有的主机整个并入（端口和登录方式不变，RDP/VNC 显示设置和旧版 SSH 算法设置随协议带过来），然后移入回收站；协议有重复的主机跳过并说明原因。保留 `host` 的名称、分组、颜色、跳板机、连接来源和默认协议，标签合并（不分大小写），任一主机收藏则收藏。原来以被并入主机为跳板机的主机改为经合并后的主机。结果列出 `merged`、`absorbed`、`skipped` 和 `repointed_jump_hosts`。
- **新建时提示**：`host_create` 发现同一地址已有主机时照常创建，并在结果的 `same_address_hosts` 里列出它们（ID、名称、协议），提示改用 `host_protocol_set` 或 `host_merge`。

## 作为远程访问设备（无界面）

登录账户后，这台 Linux 机器可以作为同一账户其他设备的**连接来源**（Remote Client）：其他设备在主机编辑器里把连接来源选成这台机器，SSH、Telnet、RDP、VNC 的 TCP 连接就从这台机器所在的网络发出（`egress.tcp`）。协议引擎和凭据都留在发起连接的设备上，这台机器只转发字节，服务器看不到 PIN 和链路密钥。[设备间远程访问](../../docs/REMOTE-ACCESS.zh-CN.md)

```sh
atermius-mcp-linux account login --server https://atermius.example.com
atermius-mcp-linux remote-access pin set          # 或用 allow 列表，见下文
atermius-mcp-linux remote-access run --name build-01
```

`remote-access run` 常驻前台：连接控制通道、发布签名公告（平台 `linux`，功能只有 `egress`）、按协议心跳和断线重连，其他设备的 **远程设备** 页会显示它在线。用 Ctrl-C 或 SIGTERM 结束。随包附带的 `atermius-remote-access.service` 是 systemd 用户单元示例，文件开头写了安装命令；账户退出、设备被吊销或服务器没开远程访问时进程以状态 3 退出，单元不会反复重启。

没有界面弹出「允许/拒绝」，授权全部在终端完成。陌生设备不会被自动放行：

- **PIN**：`pin set`、`pin change`、`pin disable`、`pin reset`、`pin status`。这台机器的 PIN 至少 8 个字符且含非数字字符，或至少 10 位数字（图形客户端最少 6 个字符），最多 32 个字符，不能全是同一字符，按 NFKC 规范化。原因：没有系统密钥库，SRP 验证值（Argon2id ops 3、64 MiB）和加密它的 `pin.key` 存在同一目录，拿到两者的副本（例如备份）就能离线逐个尝试 PIN，所以 PIN 要更长；请把这个目录排除在备份之外，或只做加密备份。输错的计数和锁定与图形客户端一致：前 4 次提示剩余次数，第 5 次起锁定 30 秒并逐次加倍、最长 60 分钟，连续 20 次或 24 小时内 50 次后硬锁定，只能 `pin reset`。改 PIN、关 PIN 都会吊销已有授权。`pin.json` 损坏或来自别的设备时按硬锁定处理。
- **本机账户即所有权**：能以这个 Unix 用户登录 shell 的人可以 `pin reset`（不需要旧 PIN）、改允许列表、读写这些文件，等同于完全控制。`pin change` 和 `pin disable` 询问当前 PIN 只是防止误操作，不是安全边界。请像保护 SSH 私钥一样保护这个账户。
- **允许列表**：PIN 关闭时只有列表里的设备可以连接。`devices` 列出账户里的设备，`requesters` 列出来请求过或已决定的设备，`allow DEVICE_ID`、`deny DEVICE_ID`、`forget DEVICE_ID` 修改列表。`allow` 会钉住服务器此刻给出的该设备公钥并显示指纹，请与那台设备 **设置 › 远程访问** 中的指纹核对；之后该设备换了公钥（例如服务器被篡改）一律拒绝。`deny` 立即断开该设备的链路。`revoke-all` 吊销所有授权并拒绝所有已知设备。
- **等待批准**：PIN 关闭时，不在列表里的设备会等待 `approval-wait` 秒（默认 60，0 表示直接拒绝）。等待期间 `run` 的日志会给出要执行的 `remote-access allow …` 命令；超时未允许即被拒绝，不记录任何决定。

`status` 显示设置、PIN、常驻进程、当前链路和服务器看到的状态；`enable`、`disable` 开关远程访问（关闭时立即断开所有链路），`name` 改设备名称。连接目标的底线与图形客户端相同：拒绝未指定地址、组播、广播和云元数据地址（`169.254.169.254`、`100.100.100.200`、`fd00:ec2::254`，含 IPv4 映射形式）以及端口 0；与图形客户端一样，本机回环和链路本地地址是允许的，需要隔离时请用防火墙限制运行该进程的用户。

**会话同步**：`session-sync on` 后，本机所有 MCP 进程（`start`、`serve`、HTTP 服务）打开的 SSH 会话会出现在其他设备的会话列表里，标为不可附加（`attachable: false`），只上报协议、类型、状态、开始时间和账户主机的记录 ID，不上报主机名、地址和用户名。这台机器不提供终端附加、远程开会话、Console 和串口，也不会在公告里声明这些功能。

状态保存在配置目录 `atermius-mcp-linux/account/remote-access/<设备 ID>/`，目录 `0700`、文件 `0600`：设置与允许列表、PIN 记录和 `pin.key`、已知设备的公钥、防重放记录、作为请求方得到的授权（`resume.json`）、常驻进程状态和各 MCP 进程的会话文件。同一时间只能有一个 `remote-access run`。`settings.json` 损坏或来自别的设备时不会被默认值覆盖：常驻进程停止接受连接（启动时以状态 3 退出），把该文件移走后才会从头开始。`account logout` 会删除整个 `remote-access` 目录和从 Vault 复制的 SSH 文件，正在运行的 `remote-access run` 随之停止。

### 经其他设备连接主机

反过来，这台机器也可以作为请求方：账户主机的连接来源设为另一台设备（`device:<设备 ID>`）时，独立 MCP 的 `ssh_login` 不再直接连接，而是让那台设备从它的网络发起 TCP 连接，主机公钥扫描和 SSH 连接都经过它，OpenSSH 仍与主机端到端加密。`account hosts --json` 中这类主机带有 `via_device` 字段。连接来源为本机（或未设置）的主机保持直连；连接来源为服务器（Server Sync）的主机这里不提供，`ssh_login` 会报错而不是悄悄直连；经设备连接的主机不支持跳板机。Vault 中把某个主机公钥标为吊销时，即使 `~/.ssh/known_hosts` 里有它也不接受。

MCP 发起的连接从不询问 PIN，也不确认未验证的设备。对方设备开启了 PIN 时，先在终端里配对一次：

```sh
atermius-mcp-linux remote-access devices            # 查看设备 ID
atermius-mcp-linux remote-access pair DEVICE_ID     # 在终端输入对方的 PIN
```

配对成功后，对方发放的授权最长 8 小时、闲置 30 分钟后失效（有连接在用时不计闲置），期间 MCP 连接直接续用，不再询问。授权密钥保存在 `resume.json`（`0600`），本机也按对方给出的期限检查，`account logout` 时删除；PIN 本身不保存。对方关闭 PIN 时，把这台机器加入对方的允许列表，或在对方弹出询问时允许即可；第一次连接未验证的设备同样要先 `pair` 并核对指纹。输错 PIN 的次数在对方设备上计数，这台机器 15 分钟内失败 5 次后停止尝试。

`remote-access proxy DEVICE_ID HOST PORT` 把标准输入输出接到经该设备的连接上，可写进自己的 OpenSSH 配置：

```
Host db-via-office
    HostName 10.0.0.5
    ProxyCommand atermius-mcp-linux remote-access proxy DEVICE_ID %h %p
```

在终端中使用时需要 PIN 会直接询问；加 `--batch` 时从不询问。

## 交互式 CLI 和 stdio 接入


把压缩包里的可执行文件安装到一个固定位置。下面将它安装在当前用户的目录。

```sh
install -Dm755 atermius-mcp-linux "$HOME/.local/bin/atermius-mcp-linux"
export PATH="$HOME/.local/bin:$PATH"
atermius-mcp-linux login --name staging --write-mcp ./staging-mcp.json \
  --log-source nginx.service -p 2222 -i ~/.ssh/staging_ed25519 ops@staging.example
```

第一次登录时按正常 SSH 流程核对主机指纹并认证。退出远程 shell（`exit 0`）后，CLI 将本次连接参数写入配置。把文件中的 `mcpServers` 条目合并到 agent 的 MCP 配置，随后 agent 可以通过 `tools/list` 获取工具、输入约束和结构化返回类型。每条配置绑定一台目标主机，`--name` 可区分同一 agent 的多个目标。

已有可非交互使用的 SSH 密钥或 ssh-agent，并已登记主机指纹时，可以直接生成配置。以下命令使用本机 OpenSSH 配置里的 `staging` 别名。

```sh
atermius-mcp-linux mcp-config --name staging staging
atermius-mcp-linux mcp-config --name staging --format toml --output ./staging-mcp.toml staging
```

JSON 输出使用 `mcpServers`，TOML 输出使用 `mcp_servers`。省略输出文件时，配置写到标准输出。生成的条目引用当前可执行文件和 SSH 文件的绝对路径，适用于在同一台 Linux 主机、同一系统用户下启动的 agent。移动可执行文件后应重新生成配置。

## SSH 参数和认证

| 参数 | 用途 |
| --- | --- |
| `[user@]host` 或 `--host` | 主机名、IP 或 OpenSSH 别名 |
| `-l`、`--user` 和 `-p`、`--port` | 登录用户和 SSH 端口；省略时由 OpenSSH 解析 |
| `-i`、`--identity` | 本机身份文件路径 |
| `-F`、`--ssh-config` | OpenSSH 配置文件 |
| `-J`、`--jump` | OpenSSH 跳板机或以逗号分隔的跳板链 |
| `--known-hosts` | 已信任主机公钥文件 |
| `--connect-timeout` | SSH 建连超时，1–120 秒，默认 10 秒 |
| `--log-source` | 可重复指定允许 agent 读取的 systemd unit 或远端绝对日志文件路径 |
| `--local-transfer-root` | 为 stdio MCP 开启上传和下载，并限定本地传输目录 |

使用位置参数时，把选项放在目标主机之前。密码、密钥口令或 MFA 由交互式 OpenSSH 读取。配置只记录连接参数和文件路径。退出 CLI shell 后，认证连接默认保留至空闲 10 分钟，MCP 调用可复用它。连接到期后，密钥或 ssh-agent 可重新认证。需要交互认证的账户应再次运行相同连接参数的 `login`。使用相同连接参数的 `logout` 可立即关闭复用连接。

## 一次调用运行命令

`ssh_run` 和桌面、手机客户端的参数相同。账户模式下可给保存的主机名称、地址或完整 ID，重名请用 `hosts_list` 给出的完整 ID。配置了 YAML 主机时只能用其中的别名。已有会话也可以仅传 `session_id` 代替 `host`。凭据由服务读取，不需要把密码写进命令。

```json
{"host":"web-1","command":"cat; printf 'done' >&2","stdin":"input","wait_seconds":5,"timeout_seconds":600}
```

- 每次返回本次读取的 `stdout`、`stderr`、按到达顺序合并的 `output` 和 `running`。结束后看 `exit_code`，超时或取消分别看 `timed_out` 和 `cancelled`。OpenSSH 连接异常和远端主动退出 255 都可能产生退出码 255，结果会标记 `failed`。非零退出也会保留输出。
- `wait_seconds` 只控制等待（0–100，首次默认 30，续读默认 15），`timeout_seconds` 控制命令总时限（1–3600，默认 120）。未完成时用返回的 `run_id` 调用 `ssh_run_output`，或用 `ssh_run_kill` 关闭这个命令的通道。远端脱离通道的进程可能继续运行。先确认结果再决定是否重试。
- `max_output_chars` 为 1000–200000，默认 30000。超出时省略中段，`omitted_chars` 记录合并输出省略的字符数。每次读取推进位置，过久未读（缓存上限 1 MiB 或 32768 块）会报告 `missed_chars`。单命令累计超过 16 MiB 就停止并标记 `output_limit_reached`。
- 最多 16 个运行中的命令，保留最近 32 个已完成结果至多 10 分钟。自动连接按目标、凭据和信任策略复用，执行期间不会空闲回收。空闲 10 分钟后释放。显式 `ssh_login` 的连接单独隔离。结束会话或退出服务前先读完输出。
- `ssh_run_many` 把 `host` 换为 `hosts` 数组（1–8 项），例如 `{"hosts":["web-1","web-2"],"command":"uptime"}`。逐项检查 `results`，顺序和输入相同。重复引用同一个账户主机时只执行第一项，不会在其他主机失败时回滚或自动重试。

## Agent 工具

| MCP 工具 | 功能和参数 |
| --- | --- |
| `help` | 优先用 `topic` 指定工具名查参数，工具名未知时查 `index`，见「查询帮助」 |
| `hosts_list` | 列出可以登录的主机；登录账户时 `details` 给出每个主机的地址、默认协议和全部协议 |
| `ssh_login` / `ssh_logout` | 登录主机并得到 `session_id`，用完后关闭 |
| `ssh_run` / `ssh_run_many` | 在指定主机上启动一条命令，自动连接并复用同一目标的连接 |
| `ssh_run_output` / `ssh_run_kill` | 读取剩余输出或终止指定命令的 SSH 通道 |
| `ssh_exec` | 在已有会话上执行短命令。兼容旧版的 `output`（仅标准输出）和错误标志，另返回 `stdout`、`stderr` 和退出状态 |
| `host_get` | 查看配置的主机、显式指定的用户名和端口，以及可用日志源 |
| `ssh_check` | 实际建立或复用 SSH 会话，检查认证是否成功 |
| `ssh_system_overview` | 读取 Linux 主机名、系统、内核、架构、在线 CPU、运行时间、负载、总内存和根分区可用空间 |
| `ssh_process_snapshot` | 按 `sort_by=cpu\|memory` 返回前 `limit` 个进程，默认 15，最多 50；需要远端 procps |
| `ssh_service_logs` | 配置 `--log-source` 后出现。`source` 枚举列出可选日志源，`lines` 为 1–500，`contains` 为可选的字面匹配 |
| `sftp_upload` | 本地文件复制到当前 SSH 主机 |
| `sftp_download` | 当前 SSH 主机上的文件复制到本地 |
| `sftp_copy` | 在当前 SSH 主机内复制文件 |
| `sftp_list` / `sftp_stat` | 分页列目录或查看路径属性 |
| `sftp_read_text` / `sftp_write_text` | 读取 UTF-8 与 SHA-256，或独占创建、按摘要核对后替换文件，文本上限 64 KiB |
| `sftp_patch_text` | 给出 `session_id`、绝对 `path`、前一次读取的 `expected_sha256`、唯一字面片段 `old_text` 及替换文本 `new_text` |
| `sftp_sync_directory` | 给出 `session_id`、已有绝对目录 `path` 及 1–32 项 `files` 清单。每项为相对路径 `path` 与 UTF-8 `text`（每个文件最多 64 KiB）。默认预览，应用时传 `dry_run:false` 并为各替换项提供预览返回的 `sha256` 作为 `expected_sha256`。自动创建子目录，不跟随符号链接，不删除其他文件。逐个提交，中断后先预览确认 |
| `sftp_mkdir` / `sftp_rename` / `sftp_remove` | 创建目录、移动路径、删除单个文件或空目录 |

读写账户 Vault 的工具（`vault_*`、`host_*`、`group_*`、`credential_*`、`snippet_*`、`known_host_*`、`recycle_bin_list`、`record_restore`）见「编辑账户保险库」，多协议主机见其中的「一个地址多种协议」。

SSH 诊断工具接受 `timeout_seconds`（1–30，默认 15），以结构化数据返回结果。诊断调用失败时返回 MCP 工具错误。诊断最多采集 64 KiB 远程标准输出；日志和进程结果带有 `truncated` 字段。stdio 模式由 agent 启动配置中的 `serve` 命令，旧版单主机调用仍可省略 `session_id`。[MCP 工具协议](https://modelcontextprotocol.io/specification/2025-11-25/server/tools)

## 让 agent 复制文件

三个工具使用已认证的 SSH 连接打开 SFTP 通道，适用于日常 `scp` 式单文件复制。告诉 agent 文件在哪、要复制到哪里即可。以下是对应的 MCP 调用，HTTP 模式使用 `ssh_login` 返回的 `session_id`。

| 命令示例 | MCP 调用 |
| --- | --- |
| 把本地的 `report.csv` 上传到服务器的 `/tmp/report.csv` | `sftp_upload {"session_id":"…","source_path":"report.csv","destination_path":"/tmp/report.csv"}` |
| 把服务器的 `/var/tmp/report.csv` 下载到本地 `reports/report.csv` | `sftp_download {"session_id":"…","source_path":"/var/tmp/report.csv","destination_path":"reports/report.csv"}` |
| 在服务器上把 `/tmp/report.csv` 复制成 `/tmp/report-copy.csv` | `sftp_copy {"session_id":"…","source_path":"/tmp/report.csv","destination_path":"/tmp/report-copy.csv"}` |

HTTP 模式在服务 YAML 中设置 `local_transfer_root: ./transfers` 即可启用上传和下载。相对路径以 YAML 所在目录为基准，目录须已存在。stdio 模式在 `serve`、`mcp-config` 或生成配置的 `login` 命令中加 `--local-transfer-root /path/to/transfers`。本地参数接受该目录内的绝对路径或相对于它的路径。远端参数使用绝对路径，目标的父目录须已存在。

传输支持文本和二进制普通文件。工具完整写入临时文件后才发布目标，成功时返回 `bytes_copied` 和 `sha256`。默认保留已存在的文件，明确需要替换时传 `"overwrite":true`。覆盖远端目标需要 SFTP 服务支持 OpenSSH 的原子重命名扩展。新文件权限为 `0600`。`timeout_seconds` 范围为 1–300，默认 120。断线后可检查目标是否已经发布，再决定是否重试。

## 源码构建和验证

在本目录使用 Go 1.25 或更新版本。集成测试另外需要 Python 3.11+、OpenSSH 服务端、ssh-keygen 和可运行一次性 sshd 的本机账户。

```sh
go build -o atermius-mcp-linux .
go test ./...
python3 test/openssh.py ./atermius-mcp-linux
python3 test/http_mcp.py ./atermius-mcp-linux  # 需要 Python paramiko
```

测试生成临时主机密钥，在随机回环端口启动 SSH 服务，验证 CLI 登录、认证连接复用、agent 配置、工具发现和调用。产品运行时只需要可执行文件和 OpenSSH 客户端。

运行 `./package.sh /path/to/output` 可生成 Linux amd64、arm64 压缩包及各自的 SHA-256 校验文件。

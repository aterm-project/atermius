# Architecture map / 架构导览

## Flutter workspace / 客户端工作区

[AppShell](../apps/client/lib/ui/app_shell.dart) composes pages and owns workspace navigation. Follow a feature from its entry point to the code that owns the state change. The local profile and the signed-in workspace have separate lifetimes.

| Change / 改动 | Entry point / 入口 | Invariant / 约束 |
| --- | --- | --- |
| Administration and settings / 后台与设置 | [Admin sections](../apps/client/lib/ui/admin_sections.dart) · [Cloud settings](../apps/client/lib/ui/cloud_settings.dart) · [Account security](../apps/client/lib/ui/account_security.dart) | Keep feature-specific dialogs in their owning pane. Recheck permissions when submitting. 弹窗跟随所在窗格，提交时复核权限。 |
| Vault editing / 仓库编辑 | [Record editors](../apps/client/lib/ui/vault_record_editors.dart) · [Members](../apps/client/lib/ui/vault_members.dart) · [Replacement view](../apps/client/lib/ui/cloud_access/credential_replacement_view.dart) | The replacement view receives actions from its parent. Keep it independent of AppShell. 替换视图接收编辑动作，避免反向依赖工作区。 |
| Host metadata / 主机元数据 | [CloudHostWriteback](../apps/client/lib/cloud/host_writeback.dart) · [SSH](../apps/client/lib/ssh/host_operating_system_persistence.dart) · [RDP](../apps/client/lib/desktop/rdp_certificate_persistence.dart) | Re-read the current Host and save against its revision in the original scope. A late observation must never recreate a removed Host or undo a more recent edit. 写入前重读当前版本，锁定和切换后旧会话的结果失效。 |
| Offline startup / 离线启动 | [Restore](../apps/client/lib/cloud/offline_workspace.dart) · [Vault catalog](../apps/client/lib/storage/offline_vault_catalog.dart) · [Cache writes](../apps/client/lib/storage/offline_host_directory_cache.dart) | Recheck the remembered unlock, device and pinned instance. Verify signed memberships, sealed envelopes and encrypted records through the same Vault loader. The cached controller holds no server session. 离线启动复核自动解锁记录、设备与实例，复用保险库校验与加密记录，服务端会话须联网验证。 |
| Connections / 连接 | [SourceRouter](../apps/client/lib/remote_access/egress/source_router.dart) · [Device behavior](REMOTE-ACCESS.md) | The selected source, the transport and the device running a session are distinct. A refused connection must never silently switch to direct dialing. 区分连接来源、传输通道和会话运行位置，明确指定的来源失败时不改为直连。 |

## Controller responsibilities / 控制器职责

[AppController](../apps/client/lib/app_controller.dart) constructs one workspace per window, installs listeners and drains outstanding work on close. Feature mixins keep existing widget calls and overrides working. The [workspace context](../apps/client/lib/src/controller/workspace_context.dart) provides shared state and lifetime checks. [Constructor dependencies](../apps/client/lib/src/controller/workspace_dependencies.dart) stay separate from mutable feature state.

修改某个功能时，先找下表中的模块。业务规则和可独立测试的处理流程放进对应的服务。需要更新窗口状态时，由内部控制器在等待结束后复查发起操作的账号、Vault 或标签页，再发布结果。只有应用入口和界面层直接引用 AppController。

| Feature / 功能 | Workspace state and actions / 状态与动作 | Independent services / 独立服务 |
| --- | --- | --- |
| Sign-in and offline access / 登录与离线访问 | [Session](../apps/client/lib/src/controller/session/) · [Account](../apps/client/lib/src/controller/account/) | [Remembered session](../apps/client/lib/auth/remembered_session.dart) · [MFA](../apps/client/lib/auth/account_mfa_settings.dart) · [Cached view and revocation](../apps/client/lib/cloud/offline_workspace.dart) |
| Devices and Vaults / 设备与 Vault | [Devices](../apps/client/lib/src/controller/devices/) · [Vault](../apps/client/lib/src/controller/vault/) | [CLI device approval](../apps/client/lib/devices/cli_device_approval.dart) · [Verified catalog](../apps/client/lib/vault/verified_catalog.dart) |
| Records and sync / 记录与同步 | [Records](../apps/client/lib/src/controller/records/) · [Sync](../apps/client/lib/src/controller/sync/) | [Projection](../apps/client/lib/records/record_projection.dart) · [Sync cycle](../apps/client/lib/sync/sync_cycle.dart) |
| Terminal and connection source / 终端与连接来源 | [Terminal](../apps/client/lib/src/controller/terminal/) | [Dispatch](../apps/client/lib/remote_access/egress/source_dispatch.dart) · [SSH attempt](../apps/client/lib/ssh/ssh_tab_attempt.dart) · [Remote attachments](../apps/client/lib/remote_access/attach/app_adapters.dart) |
| Layout and preferences / 布局与偏好 | [Layout](../apps/client/lib/src/controller/layout/) · [Navigation](../apps/client/lib/src/controller/workspace_navigation.dart) | [Preference writes](../apps/client/lib/workspace/preference_writes.dart) · [Wallpaper](../apps/client/lib/workspace/workspace_wallpaper.dart) |

Use the smallest [consumer interface](../apps/client/lib/controller/) that supports the caller. For example, [MCP](../apps/client/lib/controller/terminal_workspace.dart) receives an opaque policy scope and terminal actions. [Page history](../apps/client/lib/controller/navigation_workspace.dart) needs only navigation and change notifications. Keep internal controller imports in the composition root and its [private implementation](../apps/client/lib/src/controller/).

会话与当前选择的生命周期不同。归档写库成功后，即使用户已切换到另一个 Vault，也要把密钥合并到原 Vault 仍有效的密钥表，并恢复同一登录的自动同步。只有仍处于原选择时才刷新当前页面。锁定、退出和关闭窗口会终止旧操作发布结果的权限。

| Area / 模块 | Owner / 入口 | What to preserve / 回归重点 |
| --- | --- | --- |
| Authentication / 认证 | [Sign-in](../apps/client/lib/auth/sign_in_attempt.dart) · [Refresh](../apps/client/lib/auth/session_refresh_service.dart) · [Instance trust](../apps/client/lib/auth/instance_trust.dart) | A refresh belongs to one server, account and device. 旧会话的结果不能替换新登录。 |
| Lock and sign-out / 锁定和退出 | [Unlock](../apps/client/lib/auth/workspace_unlock.dart) · [Local password checks](../apps/client/lib/auth/local_password_verifier.dart) · [Sign-out](../apps/client/lib/auth/session_exit.dart) | A token rotation stays within a login. A new login on the same device supersedes an older unlock. 同一登录的重复退出共用一个请求，关闭窗口也要完成该次登录的凭据撤销。 |
| Key lifetime / 密钥生存期 | [Retired secrets](../apps/client/lib/auth/retired_workspace_secrets.dart) · [Repository readers](../apps/client/lib/vault/repository_retirement.dart) | Detach the old workspace first. Erase its keys only when all readers have drained. 仓库无法确认读取结束时保留清理屏障，避免在读取期间擦除密钥。 |
| Recovery / 恢复 | [Recovery](../apps/client/lib/auth/full_account_recovery.dart) · [Password changes](../apps/client/lib/auth/account_password_change.dart) | Retries reuse the original request when the server outcome is uncertain. 重试沿用原请求和操作编号。 |
| Sync / 同步 | [Pass scheduling](../apps/client/lib/sync/sync_pass_scheduler.dart) · [Manual sync](../apps/client/lib/sync/sync_now.dart) · [Locked receive](../apps/client/lib/sync/locked_receive_coordinator.dart) | A retired pass can complete its own waiter but cannot release a newer one. 解锁要等锁定期间的接收结束。 |
| Background hints / 后台提示 | [Push](../apps/client/lib/mobile_push/mobile_push_controller.dart) · [Hint dispatch](../apps/client/lib/sync/sync_hint_dispatcher.dart) | Only a current subscription may request a refresh. 锁定保留用户选项，退出时注销服务端端点。 |
| Administration / 实例管理 | [Admin session](../apps/client/lib/admin/admin_session.dart) · [Accounts](../apps/client/lib/admin/accounts.dart) · [Jobs](../apps/client/lib/admin/jobs.dart) | Each feature clears its own state and calls the shared reset on account or permission changes. 旧请求不能跨账号发布令牌、修改错误信息或清除新操作的忙碌标记。 |
| Editing / 编辑 | [Three-way merge](../apps/client/lib/cloud/host_editor_merge.dart) · [References](../apps/client/lib/domain/host_references.dart) · [Credential selection](../apps/client/lib/domain/host_credential.dart) | Validate against the current revision. 明确选择的凭据丢失时不能擅自改用上级分组凭据。 |
| Remote sessions / 远程会话 | [Runtime](../apps/client/lib/remote_access/attach/attachment_runtime.dart) · [Viewer](../apps/client/lib/remote_access/attach/session_viewer.dart) · [Requester](../apps/client/lib/remote_access/attach/host_requester.dart) · [Terminal tab](../apps/client/lib/terminal/terminal_tab_session.dart) | The target owns the live transport. 离开观看、结束会话和关闭目标主机标签是不同操作。 |

[Cloud workspace](../apps/client/lib/ui/cloud_workspace/) and [local profile](../apps/client/lib/ui/local_profile/) hold page and dialog implementations. Keep navigation and window ownership in the shell. The [dependency test](../apps/client/test/workspace_dependencies_test.dart) checks imports, exports, feature reachability and the dependency paths from the controller to the UI. 组件接收动作回调，避免反向引用外壳。控制器使用独立的 Dart 库。入口限制为 500 行，内部每个模块限制为 650 行。添加新功能时，按职责选择模块并补充[模块测试](../apps/client/test/controller_modules/)。

## Vault, transport and workspace services / Vault、连接与工作区服务

The controller assembles these services and publishes changes to the UI. Each asynchronous operation captures a repository, account, connection or Vault selection. Check that identity again after waiting, before publishing results. 主控制器负责装配与通知。异步操作返回后，先确认发起时的账号、Vault 或连接仍然有效，再更新当前页面。

| Workflow / 流程 | Follow the code / 代码入口 | Lifetime / 有效范围 |
| --- | --- | --- |
| Opening a Vault / 打开 Vault | [Device approval](../apps/client/lib/vault/device_approval.dart) · [Hydration](../apps/client/lib/vault/vault_hydrator.dart) · [Keys](../apps/client/lib/vault/vault_key_store.dart) | Online and cached records use the same verification rules. 旧密钥等读取者退出后再清理，重叠加载不能清掉下一次加载仍在使用的密钥。 |
| Membership changes / 成员变更 | [Authority](../apps/client/lib/vault/membership_authority.dart) · [Invitations](../apps/client/lib/vault/membership_invitations.dart) · [Rotation](../apps/client/lib/vault/membership_rotation.dart) · [Commit verification](../apps/client/lib/vault/membership_commit.dart) | Check the selection again before publishing the result of a reload. 服务端接受邀请后，用户若重新选择 Vault，应保留最后的选择，区分提交成功与本地载入结果。 |
| Vault management / Vault 管理 | [Lifecycle](../apps/client/lib/vault/vault_lifecycle.dart) · [Migration](../apps/client/lib/vault/vault_migration.dart) · [Presence](../apps/client/lib/vault/vault_presence.dart) · [Device activity](../apps/client/lib/vault/device_activity.dart) | Polling the member list does not renew the device lease. 切换后，旧列表请求不能替代新请求。 |
| Record changes / 记录变更 | [Write store](../apps/client/lib/records/record_write_store.dart) · [Hosts](../apps/client/lib/records/host_record_writer.dart) · [References](../apps/client/lib/records/reference_writer.dart) · [Version restore](../apps/client/lib/records/version_restore.dart) · [Recycle bin](../apps/client/lib/records/recycle_bin.dart) | Writes check the saved revision and references. 恢复旧版本仍需校验关联记录，永久清理单独检查权限和截止时间。 |
| Direct SSH / 直连 SSH | [Route](../apps/client/lib/ssh/ssh_route.dart) · [Connection](../apps/client/lib/ssh/native_ssh_connection.dart) · [Trust](../apps/client/lib/ssh/known_host_trust.dart) · [Host key review](../apps/client/lib/ssh/ssh_host_key_verifier.dart) | A trust decision belongs to its endpoint and connection attempt. 跳板与最终主机分别检查，取消后不能沿用之前的确认。 |
| Server Sync / 服务端会话 | [Windows](../apps/client/lib/ssh/cloud_ssh_windows.dart) · [Session lifecycle](../apps/client/lib/terminal/cloud_ssh_sessions.dart) · [Shared size](../apps/client/lib/terminal/cloud_ssh_size.dart) | Joining an existing window and starting a new connection require different permissions. 退出共享窗口与结束服务器会话是两个操作。 |
| Files and commands / 文件与命令 | [SFTP](../apps/client/lib/sftp/sftp_session_service.dart) · [Review](../apps/client/lib/terminal/snippet_review.dart) · [Execution](../apps/client/lib/terminal/snippet_execution_service.dart) | A tab may reconnect with a different transport. 文件结果和批量命令都要复核连接身份。 |
| Terminal tabs / 终端标签 | [Tabs](../apps/client/lib/terminal/terminal_tabs.dart) · [Retry](../apps/client/lib/terminal/terminal_tab_recovery.dart) · [Resource cleanup](../apps/client/lib/terminal/terminal_tab_resources.dart) | A retry must still own the tab and its workspace after every prompt or directory lookup. 断开时保留终端内容，关闭时释放连接及资源。 |
| Desktop and console / 桌面和控制台 | [Desktop](../apps/client/lib/desktop/desktop_tab_sessions.dart) · [Tunnels](../apps/client/lib/desktop/desktop_tunnels.dart) · [Telnet](../apps/client/lib/terminal/telnet_sessions.dart) · [Console](../apps/client/lib/terminal/console_sessions.dart) | A late connection must never attach to a newer attempt. 连接完成前切换工作区时，结束原尝试的进度和日志。 |
| Command history / 命令历史 | [Shell integration](../apps/client/lib/terminal/terminal_shell_history.dart) · [Local store](../apps/client/lib/terminal/shell_history_storage.dart) · [Sync](../apps/client/lib/terminal/shell_history_sync.dart) | Opt-out stops new writes immediately. 锁定或退出时等待已受理的关闭同步操作完成，清理仅限当前设备尚未发送的历史记录。 |
| Saved layouts / 保存的布局 | [Catalog](../apps/client/lib/workspace/workspace_catalog.dart) · [Layouts](../apps/client/lib/workspace/workspace_layouts.dart) · [Panes](../apps/client/lib/workspace/workspace_panes.dart) · [tmux](../apps/client/lib/workspace/workspace_tmux.dart) | Saved layouts describe intent. 窗格与终端的运行时绑定仅保留在内存中。 |
| Preferences and browser tabs / 偏好与浏览器标签 | [State](../apps/client/lib/workspace/preference_state.dart) · [Repair](../apps/client/lib/workspace/preference_repair.dart) · [Snapshots](../apps/client/lib/workspace/open_workspace_sync.dart) | A repair requires verified readback of the retained record. 快照排队时绑定账号和 Vault，切换后旧请求不能写入新工作区。 |

[Module tests](../apps/client/test/controller_modules/) exercise the services directly. The [shared client check](../.github/checks/client.sh) runs these alongside the controller and widget regressions. 模块单测与控制器、界面回归共同验证行为。

[Source dispatch tests](../apps/client/test/remote_access/egress/source_dispatch_test.dart) run without network listeners. Keep [socket integration cases](../apps/client/test/remote_access/egress/source_dispatch_loopback_test.dart) outside the shared check. 连接来源的选择和重试使用无服务测试，依赖端口监听的用例单独存放。

## Server and tools / 服务端与工具

- [Instance capabilities](../server/src/instance_capabilities.rs) report the available transports. [Router registration](../server/src/lib.rs) and the [PostgreSQL allowlist](../server/src/pg_scope.rs) enforce runtime scope. [Cloud routes](../server/src/cloud_routes.rs) are SQLite-only. 服务端按实际配置公布能力，路由和授权分别检查。
- [Configuration](../server/src/config.rs) parses operator inputs. The [HTTP layer](../server/src/http_layer.rs) handles request IDs, CORS, headers and the Web fallback. [Log filtering](../server/src/wire_logging.rs) keeps frame payloads out of logs. 配置解析、HTTP 请求处理与日志过滤分别测试。
- [Administration](../server/src/admin.rs) dispatches account, Vault and health operations. [Jobs](../server/src/admin/jobs.rs) accept requests and the [worker](../server/src/admin/worker.rs) persists progress. [Backup](../server/src/backup.rs) separates [scheduling](../server/src/backup/schedule.rs), [SQLite archives](../server/src/backup/sqlite.rs) and [PostgreSQL staging](../server/src/backup/pg_stage.rs). 后台任务接口处理授权与提交，备份模块管理归档、保留和恢复。
- [Sync](../server/src/sync.rs) exposes shared request types and handlers. Changes to [push](../server/src/sync/push.rs), [cursors](../server/src/sync/cursors.rs), [history](../server/src/sync/history.rs) or [snapshots](../server/src/sync/snapshots.rs) must preserve response limits and generation checks. 修改同步接口时同时核对分页预算、实例代次和冲突处理。
- [Vault creation](../server/src/control.rs) decodes the same request for SQLite and [PostgreSQL](../server/src/pg_vault_lifecycle.rs). The [headless client](../tools/atermius-mcp-linux/team.go) requires the multi-device capability before creating a team Vault. An explicit empty list asserts that no other active devices exist. Missing means legacy creation. 设备集合变化时，重新获取设备并重新封装，不能丢掉新增设备。
- [Workspace administration](../server/src/workspace_admin.rs) sends authorized commands to the Hub over a local socket. The [Agent](../workspace-agent/README.md) owns node and migration state. SSH public keys and network reachability determine access to a published endpoint. 管理权限、网络可达性和 SSH 登录分别控制。

## Contract checks / 契约检查

The [Vault creation vector](../protocol/test-vectors/vault-creation-v1.json) is consumed by [Go](../tools/atermius-mcp-linux/vault_creation_test.go), [Rust](../server/src/vault_creation_interop_tests.rs) and [Dart](../apps/client/test/vault_creation_interop_test.dart). [Sharing checks](../server/tests/openapi_sharing.rs) compare HTTP registrations with [OpenAPI](../server/openapi.yaml). See [development checks](DEVELOPMENT.md) for commands and [acceptance boundaries](IMPLEMENTATION-STATUS.md) for platform limitations.

修改接口时一起检查能力名、路由、鉴权、响应和旧版行为。协议样例只使用公开测试材料。实际设备和线上验收单独记录。

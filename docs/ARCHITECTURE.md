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

[AppController](../apps/client/lib/app_controller.dart) owns the active workspace and wires the services below. It keeps the public entry points used by widgets, MCP and platform integrations. New service code takes the specific dependencies it needs. Its callbacks report results to the caller that owns the workspace.

| Area / 模块 | Owner / 入口 | What to preserve / 回归重点 |
| --- | --- | --- |
| Authentication / 认证 | [Sign-in](../apps/client/lib/auth/sign_in_attempt.dart) · [Refresh](../apps/client/lib/auth/session_refresh_service.dart) · [Instance trust](../apps/client/lib/auth/instance_trust.dart) | A refresh belongs to one server, account and device. 旧会话的结果不能替换新登录。 |
| Recovery / 恢复 | [Recovery](../apps/client/lib/auth/full_account_recovery.dart) · [Password changes](../apps/client/lib/auth/account_password_change.dart) | Retries reuse the original request when the server outcome is uncertain. 重试沿用原请求和操作编号。 |
| Sync / 同步 | [Pass scheduling](../apps/client/lib/sync/sync_pass_scheduler.dart) · [Manual sync](../apps/client/lib/sync/sync_now.dart) · [Locked receive](../apps/client/lib/sync/locked_receive_coordinator.dart) | A retired pass can complete its own waiter but cannot release a newer one. 解锁要等锁定期间的接收结束。 |
| Background hints / 后台提示 | [Push](../apps/client/lib/mobile_push/mobile_push_controller.dart) · [Hint dispatch](../apps/client/lib/sync/sync_hint_dispatcher.dart) | Only a current subscription may request a refresh. 锁定保留用户选项，退出时注销服务端端点。 |
| Administration / 实例管理 | [Admin session](../apps/client/lib/admin/admin_session.dart) · [Accounts](../apps/client/lib/admin/accounts.dart) · [Jobs](../apps/client/lib/admin/jobs.dart) | Each feature clears its own state and calls the shared reset on account or permission changes. 旧请求不能跨账号发布令牌、修改错误信息或清除新操作的忙碌标记。 |
| Editing / 编辑 | [Three-way merge](../apps/client/lib/cloud/host_editor_merge.dart) · [References](../apps/client/lib/domain/host_references.dart) · [Credential selection](../apps/client/lib/domain/host_credential.dart) | Validate against the current revision. 明确选择的凭据丢失时不能擅自改用上级分组凭据。 |
| Remote sessions / 远程会话 | [Runtime](../apps/client/lib/remote_access/attach/attachment_runtime.dart) · [Viewer](../apps/client/lib/remote_access/attach/session_viewer.dart) · [Requester](../apps/client/lib/remote_access/attach/host_requester.dart) · [Terminal tab](../apps/client/lib/terminal/terminal_tab_session.dart) | The target owns the live transport. 离开观看、结束会话和关闭目标主机标签是不同操作。 |

[Cloud workspace](../apps/client/lib/ui/cloud_workspace/) and [local profile](../apps/client/lib/ui/local_profile/) hold page and dialog implementations. Keep navigation and window ownership in the shell. The [dependency test](../apps/client/test/workspace_dependencies_test.dart) checks the direction of imports and exports. 组件接收动作回调，避免反向引用外壳。远程会话中需要访问控制器私有状态的适配器留在 [app_adapters.dart](../apps/client/lib/remote_access/attach/app_adapters.dart)。

## Server and tools / 服务端与工具

- [Instance capabilities](../server/src/instance_capabilities.rs) report the available transports. [Router registration](../server/src/lib.rs) and the PostgreSQL allowlist still enforce runtime scope. [Cloud routes](../server/src/cloud_routes.rs) are SQLite-only. 服务端按实际配置公布能力，路由和授权分别检查。
- [Vault creation](../server/src/control.rs) decodes the same request for SQLite and [PostgreSQL](../server/src/pg_vault_lifecycle.rs). The [headless client](../tools/atermius-mcp-linux/team.go) requires the multi-device capability before creating a team Vault. An explicit empty list asserts that no other active devices exist. Missing means legacy creation. 设备集合变化时，重新获取设备并重新封装，不能丢掉新增设备。
- [Workspace administration](../server/src/workspace_admin.rs) sends authorized commands to the Hub over a local socket. The [Agent](../workspace-agent/README.md) owns node and migration state. SSH public keys and network reachability determine access to a published endpoint. 管理权限、网络可达性和 SSH 登录分别控制。

## Contract checks / 契约检查

The [Vault creation vector](../protocol/test-vectors/vault-creation-v1.json) is consumed by [Go](../tools/atermius-mcp-linux/vault_creation_test.go), [Rust](../server/src/vault_creation_interop_tests.rs) and [Dart](../apps/client/test/vault_creation_interop_test.dart). [Sharing checks](../server/tests/openapi_sharing.rs) compare HTTP registrations with [OpenAPI](../server/openapi.yaml). See [development checks](DEVELOPMENT.md) for commands and [acceptance boundaries](IMPLEMENTATION-STATUS.md) for platform limitations.

修改接口时一起检查能力名、路由、鉴权、响应和旧版行为。协议样例只使用公开测试材料。实际设备和线上验收单独记录。

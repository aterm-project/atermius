# Architecture map / 架构导览

## Flutter workspace / 客户端工作区

[AppShell](../apps/client/lib/ui/app_shell.dart) composes pages and owns workspace navigation. Follow a feature from its entry point to the code that owns the state change. The local profile and the signed-in workspace have separate lifetimes.

| Change / 改动 | Entry point / 入口 | Invariant / 约束 |
| --- | --- | --- |
| Administration and settings / 后台与设置 | [Admin sections](../apps/client/lib/ui/admin_sections.dart) · [Cloud settings](../apps/client/lib/ui/cloud_settings.dart) · [Account security](../apps/client/lib/ui/account_security.dart) | Keep feature-specific dialogs in their owning pane. Recheck permissions when submitting. 弹窗跟随所在窗格，提交时复核权限。 |
| Vault editing / 仓库编辑 | [Record editors](../apps/client/lib/ui/vault_record_editors.dart) · [Members](../apps/client/lib/ui/vault_members.dart) · [Replacement view](../apps/client/lib/ui/cloud_access/credential_replacement_view.dart) | The replacement view receives actions from its parent. Keep it independent of AppShell. 替换视图接收编辑动作，避免反向依赖工作区。 |
| Host metadata / 主机元数据 | [CloudHostWriteback](../apps/client/lib/cloud/host_writeback.dart) · [SSH](../apps/client/lib/ssh/host_operating_system_persistence.dart) · [RDP](../apps/client/lib/desktop/rdp_certificate_persistence.dart) | Re-read the current Host and save against its revision in the original scope. A late observation must never recreate a removed Host or undo a more recent edit. 写入前重读当前版本，锁定和切换后旧会话的结果失效。 |
| Offline startup / 离线启动 | [Directory cache](../apps/client/lib/storage/offline_host_directory_cache.dart) · [Projection](../apps/client/lib/storage/offline_host_directory.dart) | The display-only projection contains no credentials. The cache checks account and device ownership under the session lock. 离线目录只读，写入和清理时在会话锁内校验归属。 |
| Connections / 连接 | [SourceRouter](../apps/client/lib/remote_access/egress/source_router.dart) · [Device behavior](REMOTE-ACCESS.md) | The selected source, the transport and the device running a session are distinct. A refused connection must never silently switch to direct dialing. 区分连接来源、传输通道和会话运行位置，明确指定的来源失败时不改为直连。 |

## Server and tools / 服务端与工具

- [Instance capabilities](../server/src/instance_capabilities.rs) report the available transports. [Router registration](../server/src/lib.rs) and the PostgreSQL allowlist still enforce runtime scope. [Cloud routes](../server/src/cloud_routes.rs) are SQLite-only. 服务端按实际配置公布能力，路由和授权分别检查。
- [Vault creation](../server/src/control.rs) decodes the same request for SQLite and [PostgreSQL](../server/src/pg_vault_lifecycle.rs). The [headless client](../tools/atermius-mcp-linux/team.go) requires the multi-device capability before creating a team Vault. An explicit empty list asserts that no other active devices exist. Missing means legacy creation. 设备集合变化时，重新获取设备并重新封装，不能丢掉新增设备。
- [Workspace administration](../server/src/workspace_admin.rs) sends authorized commands to the Hub over a local socket. The [Agent](../workspace-agent/README.md) owns node and migration state. SSH public keys and network reachability determine access to a published endpoint. 管理权限、网络可达性和 SSH 登录分别控制。

## Contract checks / 契约检查

The [Vault creation vector](../protocol/test-vectors/vault-creation-v1.json) is consumed by [Go](../tools/atermius-mcp-linux/vault_creation_test.go), [Rust](../server/src/vault_creation_interop_tests.rs) and [Dart](../apps/client/test/vault_creation_interop_test.dart). [Sharing checks](../server/tests/openapi_sharing.rs) compare HTTP registrations with [OpenAPI](../server/openapi.yaml). See [development checks](DEVELOPMENT.md) for commands and [acceptance boundaries](IMPLEMENTATION-STATUS.md) for platform limitations.

修改接口时一起检查能力名、路由、鉴权、响应和旧版行为。协议样例只使用公开测试材料。实际设备和线上验收单独记录。

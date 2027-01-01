#!/usr/bin/env bash
# Shared Flutter VM tests. Keep loopback servers, socat and device acceptance
# out of this list, and leave tests already run by a platform to that workflow.
set -euo pipefail
cd "$(dirname "$0")/../../apps/client"

unset RA_WRITE_VECTORS
tests=(
  test/workspace_dependencies_test.dart
  test/controller_modules
  test/page_address_test.dart
  test/cloud_file_tabs_widget_test.dart
  test/open_workspace_snapshot_test.dart
  test/workspace_layout_test.dart
  test/workspace_tmux_controller_test.dart
  test/saved_workspace_controller_test.dart
  test/record_history_test.dart
  test/vault_preference_controller_test.dart
  test/vault_presence_controller_test.dart
  test/auth_full_account_recovery_test.dart
  test/auth_session_refresh_service_test.dart
  test/cloud_workspace_components_test.dart
  test/local_profile_components_test.dart
  test/host_editor_merge_test.dart
  test/server_group_credential_controller_test.dart
  test/mobile_push_lifecycle_test.dart
  test/instance_admin_jobs_test.dart
  test/instance_admin_restore_stage_test.dart
  test/instance_admin_backup_schedule_test.dart
  test/instance_admin_sync_policy_test.dart
  test/account_deletion_controller_test.dart
  test/account_deletion_widget_test.dart
  test/account_mfa_controller_test.dart
  test/account_password_change_controller_test.dart
  test/account_recovery_full_flow_test.dart
  test/session_refresh_coordinator_test.dart
  test/locked_workspace_controller_test.dart
  test/sync_coordinators_test.dart
  test/remote_access/attach/session_lifecycle_test.dart
  test/remote_access/attach/app_controller_attach_test.dart
  test/remote_access/attach/attach_link_test.dart
  test/remote_access/attach/desktop_attach_test.dart
  test/remote_access/attach/desktop_frame_codec_test.dart
  test/remote_access/attach/remote_host_opened_notice_test.dart
  test/remote_access/attach/session_reporter_test.dart
  test/remote_access/attach/spawn_console_handler_test.dart
  test/remote_access/attach/spawn_session_app_test.dart
  test/remote_access/attach/spawn_session_handler_test.dart
  test/remote_access/attach/terminal_attach_client_test.dart
  test/remote_access/attach/terminal_attach_handler_test.dart
  test/remote_access/attach/view_only_indicator_test.dart
  test/remote_access/core
  test/remote_access/crypto
  test/remote_access/pin
  test/remote_access/egress/egress_floor_test.dart
  test/remote_access/egress/remote_egress_socket_test.dart
  test/remote_access/egress/server_source_ack_test.dart
  test/remote_access/egress/source_router_test.dart
  test/remote_access/egress/source_dispatch_test.dart
  test/shell_history_vault_sync_controller_test.dart
  test/remote_access_pin_dialogs_test.dart
  test/remote_access_settings_test.dart

  test/terminal_join_service_test.dart
  test/terminal_collaboration_controller_test.dart
  test/terminal_collaboration_crypto_test.dart

  test/offline_host_directory_cache_test.dart
  test/sync_repository_directory_test.dart
  test/sync_repository_offline_test.dart
  test/sync_outbox_recovery_test.dart
  test/sync_read_transport_exception_test.dart
  test/auto_sync_test.dart
  test/session_startup_restore_test.dart
  test/session_update_notifier_native_test.dart
  test/session_reconnect_cloud_widget_test.dart
  test/app_controller_session_race_test.dart
  test/home_all_vaults_test.dart
  test/cloud_remembered_unlock_test.dart

  test/cloud_host_writeback_test.dart
  test/host_operating_system_test.dart
  test/host_operating_system_persistence_test.dart
  test/rdp_certificate_persistence_test.dart

  test/mcp_ssh_run_test.dart
  test/mcp_file_changes_test.dart
  test/mcp_concurrency_test.dart
  test/mcp_docs_test.dart
  test/adb_test.dart
  test/mcp_native_bridge_test.dart
  test/remote_devices_mcp_test.dart
  test/vault_creation_interop_test.dart
)
exec flutter test --no-pub --concurrency=2 --reporter=expanded "${tests[@]}"

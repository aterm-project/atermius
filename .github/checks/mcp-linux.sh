#!/usr/bin/env bash
# Only in-process cases in the main package. The other cases start HTTP/SSH
# listeners or invoke ssh-keyscan. The native engine requires a separate build.
set -euo pipefail
cd "$(dirname "$0")/../../tools/atermius-mcp-linux"

cmp headless/adb/mirror.jar ../../apps/client/assets/adb/mirror.jar
unset UPDATE_VAULT_CREATION_VECTOR
tests=(
  AccountSSHRequiresSavedHost AccountSSHChecksEffectiveDestination
  HostSourceDevice ServerSourceIsNotLocal ViaTargetRefusesJumpAndBadIDs
  HostKeyDecisionAcrossOwnVaults KnownHostKeyTypes UntrustedHostKeySaysWhy
  VaultHostKeyDecisionBeatsKnownHosts ParseHostKeyPolicy OnlyRSA
  HostEndpointsParse HostProtocolViewsAndChanges HostAddressIdentity ValidateMultiProtocolHost
  TeamVaultRequiresDeviceEnvelopeCapability
  NewVaultPayloadVector NewVaultPayloadSingleDevice NewVaultPayloadRejectsInvalidDevices
  SealCloudRecordMatchesProtocolFixture NextDeviceSeqNeverRepeats CanonicalKnownHost
  RunOutputDrain RunLimits ExpireRun AccountSSHReferences ConcurrentLoginFailureShared RunToolInputs
  AccountModeAndNoSecrets HeadlessToolScope CopyGraphAndRepreview MCPFrameRoundTrip
  ADBHost ADBTreeTask ADBRotation
  DesktopObserveAct DesktopCancelReleasesInput DesktopEndpointRejectsNonLoopback DesktopPlannerGuards DesktopTaskUnpaired
  HelpCoversEveryTool HelpCommand HelpTopics AgentDiscoveryWithoutLogSources ServerGuide
  GeneratedSettingsSurviveDifferentWorkingDirectory RejectInvalidConnectionSettings
  ConfigFileIsCompleteAndPreservesOtherEntries ConcurrentFirstStartAndBackfill
  InvalidConfigIsPreserved ConfiguredTokenIsUsedWithoutRewriting
)
IFS='|'
go test -mod=readonly -count=1 -v -run "^Test(${tests[*]})$" .
go test -mod=readonly -count=1 -v -skip '^TestNativeEngineCreation$' ./headless ./remoteaccess ./sshcore

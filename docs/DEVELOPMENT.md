# Development and verification / 开发与验证

Use Flutter 3.47.5 / Dart 3.13, the committed lockfile and local dependency forks in `packages/`. / 使用固定工具链、锁文件和 `packages/` 中的本地依赖分支。

## How changes are made / 工作方式

- **Everything happens on `main`.** No feature or fix branches, no extra worktrees, no pull requests for the project's own changes. Start from the latest `main` (`git fetch origin && git merge --ff-only origin/main`), commit there and push to `origin main`. If the push is rejected, `git pull --rebase origin main` and push again; never force-push. / **所有改动直接在 `main` 上做。** 不开功能或修复分支，不建工作树，项目自己的改动不走 PR。先更新到最新的 `main`，在上面提交并推送到 `origin main`；推送被拒就 `git pull --rebase origin main` 后重推，禁止强制推送。
- **Add only the files you changed.** The checkout may hold someone else's uncommitted work: no `git add -A`, no stash, no restoring files that are not yours. / **只提交自己改的文件。** 工作目录里可能有别人未提交的改动，不用 `git add -A`，不 stash，不还原别人的文件。
- **There is no lab environment.** No private databases, sandbox containers, mock services, preview copies or staging sites, and no separate test machine. Run the checks below that need no environment, push, deploy, and check the result on the live instance. / **没有实验环境。** 不搭私有数据库、沙盒容器、模拟服务、预览副本或预发站点，也不配置独立的测试机器。跑完下面不需要环境的检查就推送、部署，然后在线上实例验证。
- **On the live instance use your own test accounts and test data.** Walk through the change the way a user would and remove what you created. Leave the accounts, Vaults and settings of real people alone, and never point a test suite that writes or clears data at it. Copy the database before an update that migrates it. / **线上验证只用自己的测试账号和测试数据。** 按用户的操作走一遍，用完清掉。不动真实用户的账号、Vault 和设置，也不让会写入或清空数据的测试套件连接线上。更新带数据库迁移时，先备份数据库。
- Say what was not checked. A skipped test is not a pass. / 没验证的要写明，跳过的测试不算通过。

## Flutter client / Flutter 客户端

From `apps/client` / 在 `apps/client` 执行:

```sh
flutter pub get --enforce-lockfile
flutter test --concurrency=2 test/session_workspace_actions_test.dart test/workspace_tab_drag_test.dart test/terminal_tools_sidebar_test.dart test/cloud_access_client_test.dart test/cloud_access_interop_test.dart test/credential_escrow_crypto_test.dart test/credential_escrow_interop_test.dart test/credential_escrow_admin_test.dart test/credential_visibility_api_test.dart test/credential_visibility_service_test.dart test/credential_visibility_clipboard_test.dart test/credential_visibility_widget_test.dart
```

These are the repository's focused source-CI checks, not the entire suite. Full Flutter baseline failures remain disclosed. Tests that ask for `ATERMIUS_TEST_SERVER_BINARY` start a server of their own; they are skipped without it, and what they cover is checked on the live instance instead. / 上述为针对性源码 CI，不能代表全套通过；需要 `ATERMIUS_TEST_SERVER_BINARY` 的用例会自己启动服务端，不提供时跳过，对应功能改在线上实例验证。

`apps/client/` is shared by every platform runner (`android/`, `ios/`, `macos/`, `windows/`, `linux/`, `web/`), so one change can affect all of them. Before the merge, the same code was kept in step across four client repositories by hand. / `apps/client/` 由所有平台启动工程共用，一处修改可能影响全部平台；合并前四个客户端仓库需要手动保持一致。

After intentional schema/catalog edits, run the appropriate generator, review changes and check the affected platforms. Preserve platform ownership and upstream notices. The pre-merge `SOURCE_SNAPSHOT.json` / `SOURCE_PROVENANCE.json` import records are kept unchanged in [provenance](provenance/); Git records subsequent documentation/code changes. / 模型与翻译生成仅在对应改动后进行，并按影响范围验证各平台；保留平台归属和上游说明。合并前的导入记录原样保存在 [provenance](provenance/)。

## Shared checks on Linux / Linux 上的共享检查

Run the relevant commands from the repository root. The Flutter script uses `--no-pub` after the locked dependency install above. Linux MCP needs Go 1.25 or newer. The agent uses Rust 1.94.1 and `protoc` (`protobuf-compiler` on Debian). / 在仓库根目录按需执行。Flutter 脚本复用上面按锁文件安装的依赖，运行时使用 `--no-pub`。Linux MCP 需要 Go 1.25 或更高版本，工作区 Agent 使用 Rust 1.94.1 和 `protoc`（Debian 的 `protobuf-compiler`）。

```sh
bash .github/checks/client.sh
bash .github/checks/mcp-linux.sh
(cd workspace-agent && cargo +1.94.1 test --locked --jobs 2 -- --test-threads=2)
```

- `checks-client.yml` runs the shared Flutter tests once on Linux. They cover remote routing and attach, terminal joins, offline directory recovery, SSH and RDP host updates, MCP batch commands and file changes. / 共享 Flutter 测试在 Linux 上执行一次，覆盖远程连接路由与接入、终端加入、离线目录恢复、SSH 与 RDP 主机回写、MCP 批量命令和文件变更。
- `checks-mcp-linux.yml` runs Go unit tests. Changes to the shared remote access and Vault creation vectors trigger both Go and Flutter checks. The two scripts exclude cases that start HTTP or SSH servers, require a native RDP engine or use a serial device. / Go 单元测试和 Flutter 测试都会随远程访问或 Vault 创建向量的改动运行。两个脚本均排除需启动 HTTP 或 SSH 服务、加载原生 RDP 引擎或连接串口的用例。
- `checks-workspace-agent.yml` runs the agent's Rust tests. Changes to `workspace-agent/admin-protocol/` also trigger the server checks. / 工作区 Agent 独立运行 Rust 测试。修改共享管理协议还会触发服务端检查。

These three workflows filter paths on pushes to `main` and pull requests. They also support manual runs and ignore tag pushes. Check path routing and workflow policy locally with PyYAML installed. / 这三项检查按路径响应 `main` 推送和拉取请求，也支持手动运行，忽略标签推送。安装 PyYAML 后可在本地检查触发路径与工作流规则。

```sh
python3 -I .github/daily-build/tests/test_inputs.py
python3 -I .github/daily-build/tests/lint_workflows.py
actionlint -shellcheck= .github/workflows/*.yml
```

## Web build / Web 构建

From `apps/client` / 在 `apps/client` 执行:

```sh
flutter build web --release --no-web-resources-cdn
dart run tool/web_cache_manifest.dart build/web
```

Then, from the repository root / 然后在仓库根目录:

```sh
python3 tools/verify_cloud_proxy.py --web-root apps/client/build/web
```

This uses Docker and the pinned real nginx runtime to check landing headers, API proxying and WebSocket upgrade/echo. The Web checks on GitHub run it for every relevant push, so there is no need to run it locally. / 此项使用真实固定 nginx 镜像验证响应头、API 与 WebSocket 转发。相关推送会由 GitHub 上的 Web 检查运行，本地不必再跑。

## Server and live checks / 服务端与线上验证

Rust build and test commands for `server/` are at the end of the [server installation guide](install/server.en.md) / [服务端部署](install/server.md). `cargo test` needs no database of its own; the PostgreSQL cases are skipped. Changes that involve both the server and a client are checked on the live instance after deployment. The assembled test workspace of the [integration guide](INTEGRATION.md) is no longer part of this workflow; its fixtures write and delete data, so never run them against a live instance. / `cargo test` 不需要另备数据库，PostgreSQL 用例会跳过。同时涉及服务端和客户端的改动，部署后在线上实例验证。[集成说明](INTEGRATION.md)里拼装的测试目录不再属于日常流程；其中的 fixture 会写入和删除数据，不能连接线上实例运行。

## Linux SDK helper / Linux SDK 脚本

The checked-in helper is also used by CI. From the repository root:

```sh
bash tools/install_flutter_linux.sh
export PATH="${RUNNER_TEMP:-/tmp}/atermius-flutter-3.47.5/flutter/bin:$PATH"
flutter --version
```

It writes GitHub's PATH file only inside Actions. In a normal shell use the explicit export above; its default SDK directory is temporary, so use the official archive/PATH installation for a persistent workstation setup. / 普通终端不会因运行子脚本自动修改父进程 PATH，需显式 export；默认临时目录不适合作为永久 SDK 安装位置。

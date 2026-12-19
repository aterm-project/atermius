# Termius SSH and Telnet host sync

## Publish new Atermius hosts to Termius

Run the Linux publisher from the repository root. It can read host metadata from the MCP listener of an unlocked Atermius account workspace and create hosts through an enrolled Termius API Bridge. The Atermius server stores encrypted records. The client supplies the decrypted metadata and enforces its host access settings. Configure the Bridge with the target Vault using the [official setup instructions](https://hub.docker.com/r/termius/api-bridge).

Use the MCP URL and access token from the client's MCP settings. Set `ATERMIUS_MCP_TOKEN` in the publisher's environment and obtain the Atermius Vault ID from the MCP `workspace_status` result. Each `hosts_list` page must include that same `vault_id`, which requires a client built with this change. The Bridge keeps its own Termius credentials.

```sh
python3 -m tools.termius_sync.publish \
  --mcp-url http://127.0.0.1:8765/mcp \
  --atermius-vault "$ATERMIUS_VAULT_ID" \
  --bridge-url http://127.0.0.1:8080 \
  --termius-vault Team \
  --state ./termius-receipts.sqlite
```

This command publishes all visible SSH and Telnet hosts that have no local creation receipt. A host that offers several protocols is published with its SSH endpoint (else Telnet), whatever its default protocol is. Use a dedicated target Vault for initial publication if hosts already exist under other IDs. Each Bridge external ID derives from the Vault pair and Atermius host ID. A matching name or address in Termius cannot establish that two records belong together. The payload contains the label, address, port, username and tags. Passwords and private keys are excluded.

Keep the receipt file between runs, including when invoking the command from a timer. An acknowledged, unchanged host is skipped. A subsequent local edit is reported as `review_update`. The [Termius API Bridge specification](https://termius.com/api-docs/) provides host creation and deletion. Reading back Termius edits and applying in-place updates still need a suitable transport.

To use previously collected snapshots, replace `--mcp-url …` with `--snapshot snapshot.json`. The publisher dispatches only the planner's `create_in_termius` actions. Use the exact Bridge Vault name as `termius_vault` and the Atermius host ID as the link when switching between snapshot and live inputs. All remaining planned actions appear in the report.

Exit status 0 means every selected creation was acknowledged now or in a previous run. Status 1 means at least one item needs review. Status 2 means a source, configuration or local storage error. The publisher reserves each external ID before sending. After an interrupted request or unexpected response, it reports `review_delivery` and suppresses automatic retries for that ID. Inspect the target Vault and Bridge records. With the same pairing, Bridge URL and state file, replace the source argument with `--confirm-created EXTERNAL_ID` after verifying creation, or `--confirm-absent EXTERNAL_ID` after verifying absence. The latter makes the ID eligible on the next run.

## Preview both directions

Run `python3 tools/termius_sync/plan.py < snapshot.json` to compare host metadata from two already unlocked Vaults. This offline diagnostic previews the changes and conflicts.

The input has a schema version of 1 and an explicit scope identifying the Termius Vault and the Atermius Vault. All three snapshots repeat the scope. The base is the last successfully acknowledged common state. Index records by a stable link identifier, not by hostname. For example:

```json
{
  "schema": 1,
  "scope": {"termius_vault": "sandbox-1", "atermius_vault": "sandbox-2"},
  "base": {"scope": {"termius_vault": "sandbox-1", "atermius_vault": "sandbox-2"}, "hosts": {}},
  "termius": {"scope": {"termius_vault": "sandbox-1", "atermius_vault": "sandbox-2"}, "hosts": {}},
  "atermius": {
    "scope": {"termius_vault": "sandbox-1", "atermius_vault": "sandbox-2"},
    "hosts": {
      "link-1": {"protocol": "ssh", "label": "Lab", "address": "lab.example", "port": 22, "username": "operator", "tags": ["lab"]},
      "link-2": {"protocol": "rdp"}
    }
  }
}
```

This example reports one create in Termius and ignores the RDP record. Changes to different fields can flow in opposite directions. Divergent edits to a single field require review. A missing record in a listing never authorizes deletion. The preview handles no SSH passwords, private keys, or Termius session credentials.

The device metadata shape was checked against the official Termius Linux amd64 10.4.1 package (SHA-256 `0bae28fa4e89b8824ea7901331457f313927f0ceaa16523c5732657db8f40df5`). A Linux connector must use its own identifier, name and version when enrolling. The metadata alone grants no access to either account.

Run the local fixture tests with `python3 -m unittest tools.termius_sync.test_plan tools.termius_sync.test_publish`. To exercise the live Atermius source with a disposable encrypted server and an HTTP Bridge fixture on Linux, set `ATERMIUS_TEST_SERVER_BINARY` to an absolute server binary path and run `flutter test --no-pub test/termius_bridge_publish_test.dart` from `apps/client`.

## Live sandbox check

The opt-in test in `apps/client/test/termius_sandbox_roundtrip_test.dart` starts a temporary Atermius server with an encrypted database. Set `ATERMIUS_TEST_SERVER_BINARY` to a built server binary and `ATERMIUS_TERMIUS_TEST_EXCHANGE` to an empty private directory, then run `flutter test --no-pub test/termius_sandbox_roundtrip_test.dart` from `apps/client`.

The test saves a randomly named SSH host ending in `.invalid` to the sandbox Vault. Using the official Termius client, create that address in the designated private test Vault. In a second, independently signed-in client, verify the address and change its port from 22 to 2222. Read the address and port back from the first client and place those observed values in `inbound.json` in the exchange directory. The test saves and reopens the updated record in Atermius, checks the port and that the encrypted write was acknowledged. Remove only the generated test host and discard the temporary profiles after the test.

This exercise passed with two fresh official Linux 10.4.1 client profiles on 2026-12-01. It exercises the actual Vaults, with the operator moving the synthetic record through the Termius UI. The preview command does not yet perform this transport automatically.

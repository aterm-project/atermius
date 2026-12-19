import contextlib
from copy import deepcopy
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

from .publish import endpoint, main, mcp_hosts, prepare


class PublishTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.scope = {"termius_vault": "Team", "atermius_vault": "v1"}
        self.row = {"label": "Test", "port": 2323, "protocol": "telnet", "tags": ["b", "a", "a"],
                    "address": "test.invalid", "username": "ops", "password": "PRIVATE"}
        self.snap = {"schema": 1, "scope": self.scope,
                     **{s: {"scope": self.scope.copy(), "hosts": {}} for s in ("base", "atermius", "termius")}}
        self.hosts = self.snap["atermius"]["hosts"]
        self.hosts["link/1"] = self.row
        self.requests = []
        self.status = 200

        class Handler(BaseHTTPRequestHandler):
            def do_POST(handler):
                self.requests.append((handler.path, dict(handler.headers),
                                      json.loads(handler.rfile.read(int(handler.headers["Content-Length"])))))
                if self.status is None:
                    handler.connection.shutdown(socket.SHUT_RDWR)
                    return
                handler.send_response(self.status)
                if self.status == 307:
                    handler.send_header("Location", "/redirect-target")
                handler.end_headers()
                handler.wfile.write(b"{}")

            def log_message(handler, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01})
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        self.url = f"http://127.0.0.1:{server.server_port}"
        self.common = ["--bridge-url", self.url, "--termius-vault", "Team", "--atermius-vault", "v1",
                       "--state", str(self.root / "state.db")]

    def snapshot(self):
        path = self.root / "snapshot.json"
        path.write_text(json.dumps(self.snap))
        return ["--snapshot", str(path)]

    def run_command(self, args=None):
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
            code = main(self.common + (self.snapshot() if args is None else args))
        return code, json.loads(output.getvalue()) if output.getvalue() else None

    def test_metadata_only_and_rerun(self):
        self.hosts["rdp"] = {"protocol": "rdp"}
        code, report = self.run_command()
        self.assertEqual(code, 0)
        path, headers, body = self.requests[0]
        self.assertEqual(path, f"/v1/host/{report[0]['external_id']}/")
        self.assertEqual(body, {"vault": "Team", "address": "test.invalid", "label": "Test",
                                "tags": ["a", "b"], "telnet": {"port": 2323, "credentials": {"username": "ops"}}})
        self.assertNotIn("Authorization", headers)
        self.assertEqual(self.run_command()[1][0]["action"], "already_created")
        self.row["address"] = "edited.invalid"
        self.assertEqual(self.run_command()[1][0]["action"], "review_update")
        self.assertEqual(len(self.requests), 1)

    def test_conflicts_absences_and_reverse_changes_stay_in_report(self):
        for key in ("incoming", "conflict", "missing", "edit"):
            self.snap["termius"]["hosts"][key] = deepcopy(self.row)
        self.hosts["conflict"] = {**self.row, "port": 1234}
        self.snap["base"]["hosts"]["missing"] = self.row
        self.snap["base"]["hosts"]["edit"] = self.row
        self.hosts["edit"] = {**self.row, "port": 42}
        code, report = self.run_command()
        self.assertEqual(code, 1)
        self.assertEqual({r["action"] for r in report},
                         {"created", "conflict", "review_missing", "update_termius", "create_in_atermius"})
        self.assertEqual(len(self.requests), 1)

    def test_malformed_last_host_or_wrong_pair_causes_no_writes(self):
        self.hosts["z"] = {**self.row, "port": True}
        self.assertEqual(self.run_command()[0], 2)
        del self.hosts["z"]
        self.common[self.common.index("Team")] = "Another"
        self.assertEqual(self.run_command()[0], 2)
        self.assertFalse(self.requests)

    def test_pending_after_redirect_and_explicit_reconciliation(self):
        self.hosts["z"] = deepcopy(self.row)
        self.status = 307
        code, report = self.run_command()
        self.assertEqual(code, 1)
        self.assertEqual([r["action"] for r in report], ["review_delivery", "not_attempted"])
        key = report[0]["external_id"]
        self.status = 200
        code, report = self.run_command()
        self.assertEqual(code, 1)
        self.assertEqual([r["action"] for r in report], ["review_delivery", "created"])
        self.assertEqual(self.run_command(["--confirm-absent", key])[0], 0)
        self.assertEqual(self.run_command()[0], 0)
        self.assertEqual(self.requests[0][0], self.requests[-1][0])
        self.assertEqual(len(self.requests), 3)

    def test_unknown_result_confirmed_with_original_body_and_pinned_state(self):
        self.status = None  # The receiver got the body, but the reply was lost.
        key = self.run_command()[1][0]["external_id"]
        self.assertEqual(self.run_command()[1][0]["action"], "review_delivery")
        self.row["label"] = "changed after ambiguous write"
        self.assertEqual(self.run_command(["--confirm-created", key])[0], 0)
        self.assertEqual(self.run_command()[1][0]["action"], "review_update")
        self.common[self.common.index("Team")] = "Another"
        self.assertEqual(self.run_command(["--confirm-absent", key])[0], 2)
        self.assertEqual(len(self.requests), 1)

    def test_duplicate_rejection_is_not_an_acknowledgement(self):
        self.status = 400
        code, report = self.run_command()
        self.assertEqual((code, report[0]["action"], report[0]["reason"]),
                         (1, "review_delivery", "HTTP 400"))
        self.assertEqual(self.run_command()[1][0]["action"], "review_delivery")
        self.assertEqual(len(self.requests), 1)

    def test_two_publishers_only_dispatch_once(self):
        args = [sys.executable, "-B", "-m", "tools.termius_sync.publish", *self.common, *self.snapshot()]
        processes = [subprocess.Popen(args, stdout=subprocess.PIPE) for _ in range(2)]
        actions = [json.loads(p.communicate(timeout=10)[0])[0]["action"] for p in processes]
        self.assertCountEqual(actions, ["created", "already_created"])
        self.assertEqual([p.returncode for p in processes], [0, 0])
        self.assertEqual(len(self.requests), 1)

    def test_page_scope_change_or_repeated_id_aborts_batch(self):
        url = endpoint("http://localhost/mcp", "/mcp")
        row = {**self.row, "id": "x", "name": "test"}
        def page(offset, vault, rows):
            return {"id": offset + 1, "result": {"structuredContent": {
                "items": rows, "total": 101, "vault_id": vault,
                **({"next_offset": 100} if offset == 0 else {}),
            }}}
        first = page(0, "v1", [{**row, "id": str(i)} for i in range(100)])
        for second in (page(100, "other", [row]), page(100, "v1", [{**row, "id": "0"}])):
            with patch("tools.termius_sync.publish.post", side_effect=[first, second]):
                with self.assertRaises(ValueError):
                    mcp_hosts(url, "v1", "x" * 32)
        with patch("tools.termius_sync.publish.post", side_effect=[first, page(100, "v1", [row])]):
            hosts = mcp_hosts(url, "v1", "x" * 32)
        self.assertEqual(len(hosts), 101)
        self.assertNotIn("PRIVATE", str(prepare(hosts, self.scope)))

    def test_multi_protocol_hosts_publish_their_ssh_endpoint(self):
        url = endpoint("http://localhost/mcp", "/mcp")
        rows = [
            {"id": "rdp-default", "name": "Workstation", "address": "10.0.0.5", "tags": [],
             "protocol": "rdp", "port": 3389, "username": "Administrator",
             "default_protocol": "rdp",
             "protocols": [{"protocol": "rdp", "port": 3389, "username": "Administrator"},
                           {"protocol": "telnet", "port": 23, "username": ""},
                           {"protocol": "ssh", "port": 2222, "username": "root"}]},
            {"id": "desktop", "name": "Desktop", "address": "10.0.0.6", "tags": [],
             "protocol": "vnc", "port": 5900, "username": "", "default_protocol": "vnc",
             "protocols": [{"protocol": "vnc", "port": 5900, "username": ""}]},
            {"id": "legacy", "name": "Old", "address": "10.0.0.7", "tags": [],
             "protocol": "ssh", "port": 22, "username": "ops"},
        ]
        reply = {"id": 1, "result": {"structuredContent": {
            "items": rows, "total": 3, "vault_id": "v1"}}}
        with patch("tools.termius_sync.publish.post", side_effect=[reply]):
            hosts = mcp_hosts(url, "v1", "x" * 32)
        self.assertEqual(hosts["rdp-default"], {
            "protocol": "ssh", "label": "Workstation", "address": "10.0.0.5",
            "port": 2222, "username": "root", "tags": []})
        self.assertEqual(hosts["desktop"], {"protocol": "vnc"})
        self.assertEqual(hosts["legacy"]["port"], 22)
        repeated = deepcopy(rows[:1])
        repeated[0]["protocols"].append({"protocol": "ssh", "port": 22, "username": "x"})
        bad = {"id": 1, "result": {"structuredContent": {
            "items": repeated, "total": 1, "vault_id": "v1"}}}
        with patch("tools.termius_sync.publish.post", side_effect=[bad]):
            with self.assertRaises(ValueError):
                mcp_hosts(url, "v1", "x" * 32)


if __name__ == "__main__":
    unittest.main()

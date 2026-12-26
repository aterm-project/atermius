"""Exercise the generated MCP entry with an isolated loopback OpenSSH server.

Usage: python3 test/openssh.py /absolute/path/to/atermius-mcp-linux
Requires Linux, sshd, ssh-keygen and a local account permitted to run sshd.
"""
import contextlib
import hashlib
import json
import os
from pathlib import Path
import pwd
import pty
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import tomllib


def check(args, **kwargs):
    return subprocess.run(args, check=True, timeout=15, capture_output=True, text=True, **kwargs)


def tty_login(argv):
    master, slave = pty.openpty()
    try:
        with subprocess.Popen(argv, stdin=slave, stdout=slave, stderr=slave) as shell:
            os.close(slave)
            slave = None
            try:
                # Shell input echo must not itself contain the success marker.
                os.write(master, b"test -t 0 && printf '%s%s\\n' CLI_TTY_ OK\nexit 0\n")
                output = bytearray()
                deadline = time.monotonic() + 15
                while b"CLI_TTY_OK" not in output and time.monotonic() < deadline:
                    if select.select([master], [], [], 0.25)[0]:
                        output.extend(os.read(master, 4096))
                assert b"CLI_TTY_OK" in output, "interactive CLI failed to allocate a remote TTY"
                assert shell.wait(timeout=5) == 0
            finally:
                shell.kill()
    finally:
        if slave is not None:
            os.close(slave)
        os.close(master)


def run(binary, root):
    # The tool keeps state (keys accepted on first use) in the configuration directory.
    os.environ["XDG_CONFIG_HOME"] = str(root / "config")
    for key in ("server", "client"):
        check(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", root / key])
    user = pwd.getpwuid(os.getuid()).pw_name
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    (root / "known hosts").write_text(f"[127.0.0.1]:{port} " + (root / "server.pub").read_text())
    sample = root / "operator's service log"
    sample.write_text("busy\nready\n")
    transfers = root / "local transfers"
    transfers.mkdir()
    outside = root / "outside transfers"
    outside.write_text("outside")
    (transfers / "outside link").symlink_to(outside)
    (transfers / "outside folder").symlink_to(root, target_is_directory=True)
    (root / "sshd_config").write_text(
        f"Port {port}\nListenAddress 127.0.0.1\nHostKey {root}/server\nPidFile {root}/pid\n"
        f"AuthorizedKeysFile {root}/client.pub\nAllowUsers {user}\nStrictModes no\n"
        "PasswordAuthentication no\nKbdInteractiveAuthentication no\nUsePAM no\n"
        "PermitRootLogin prohibit-password\nAllowAgentForwarding no\nAllowTcpForwarding no\n"
        "Subsystem sftp internal-sftp\n")
    sshd = shutil.which("sshd") or "/usr/sbin/sshd"
    with contextlib.ExitStack() as cleanup:
        daemon = subprocess.Popen([sshd, "-D", "-e", "-f", root / "sshd_config"],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        cleanup.callback(daemon.wait, 5)
        cleanup.callback(daemon.terminate)
        for _ in range(100):
            if daemon.poll() is not None:
                raise RuntimeError("temporary sshd exited; check sshd and local account availability")
            try:
                with socket.create_connection(("127.0.0.1", port), 0.1):
                    break
            except OSError:
                time.sleep(0.03)
        destination = ["-F", "/dev/null", "-l", user, "-p", str(port), "-i", str(root / "client"),
                       "--known-hosts", str(root / "known hosts"), "--host", "127.0.0.1"]
        options = ["--log-source", str(sample), "--local-transfer-root", str(transfers), *destination]
        file = root / "mcp.json"
        tty_login([binary, "login", "--write-mcp", file, *options])
        cleanup.callback(subprocess.run, [binary, "logout", *destination], capture_output=True, timeout=5)
        entry = json.loads(file.read_text())["mcpServers"]["atermius-mcp-linux"]
        toml = check([binary, "mcp-config", "--format", "toml", *options]).stdout
        assert tomllib.loads(toml)["mcp_servers"]["atermius-mcp-linux"] == entry
        assert "PRIVATE KEY" not in file.read_text()
        proc = subprocess.Popen([entry["command"], *entry["args"]], stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, text=True)
        cleanup.callback(proc.wait, 5)
        cleanup.callback(proc.kill)
        next_id = 0

        def send(method, params, notification=False):
            nonlocal next_id
            msg = {"jsonrpc": "2.0", "method": method, "params": params}
            if not notification:
                next_id += 1
                msg["id"] = next_id
            proc.stdin.write(json.dumps(msg) + "\n")
            proc.stdin.flush()
            if not notification:
                response = json.loads(proc.stdout.readline())
                assert response["id"] == next_id, response
                return response["result"]

        init = send("initialize", {"protocolVersion": "2025-11-25", "clientInfo": {"name": "smoke", "version": "1"},
                                   "capabilities": {}})
        assert init["serverInfo"]["name"] == "atermius-mcp-linux"
        send("notifications/initialized", {}, notification=True)
        tools = {tool["name"]: tool for tool in send("tools/list", {})["tools"]}
        assert set(tools) == {"help", "hosts_list", "ssh_login", "ssh_logout", "host_get", "ssh_check", "ssh_exec",
                              "ssh_run", "ssh_run_output", "ssh_run_kill", "ssh_run_many", "sftp_patch_text", "sftp_sync_directory",
                              "ssh_system_overview", "ssh_process_snapshot", "ssh_service_logs",
                              "sftp_upload", "sftp_download", "sftp_copy", "sftp_list", "sftp_stat",
                              "sftp_read_text", "sftp_write_text", "sftp_mkdir", "sftp_rename", "sftp_remove"}
        assert tools["ssh_service_logs"]["inputSchema"]["properties"]["source"]["enum"] == [str(sample)]
        assert all("outputSchema" in tool for tool in tools.values())

        def call(name, **arguments):
            return send("tools/call", {"name": name, "arguments": arguments})

        isolated = call("ssh_login")["structuredContent"]["session_id"]
        # Any successful channel after this point must reuse one of the two masters.
        (root / "client.pub").unlink()
        assert call("host_get")["structuredContent"]["host"] == "127.0.0.1"
        assert call("ssh_check")["structuredContent"]["authenticated"]
        assert call("ssh_exec", command="printf account-write-test", timeout_seconds=5)["structuredContent"]["output"] == "account-write-test"
        assert call("ssh_system_overview")["structuredContent"]["cpu_cores"] > 0
        assert len(call("ssh_process_snapshot", limit=2)["structuredContent"]["items"]) == 2
        assert call("ssh_service_logs", source=str(sample), contains="ready")["structuredContent"]["lines"] == ["ready"]
        assert call("ssh_service_logs", source="/not-configured")["isError"]
        assert call("ssh_process_snapshot", limit=0)["isError"]
        assert call("ssh_check", host="elsewhere")["isError"]

        data = bytes(range(256)) * 1100 + b"binary\x00fixture"
        source = transfers / "source [中文].bin"
        source.write_bytes(data)
        remote = root / "upload ' [中文].bin"
        copy = root / "remote copy.bin"
        local = transfers / "local copy.bin"
        expected = {"bytes_copied": len(data), "sha256": hashlib.sha256(data).hexdigest()}
        assert call("sftp_upload", source_path=source.name, destination_path=str(remote))["structuredContent"] == expected
        assert remote.read_bytes() == data
        assert remote.stat().st_mode & 0o777 == 0o600
        assert call("sftp_copy", session_id=isolated, source_path=str(remote),
                    destination_path=str(copy))["structuredContent"] == expected
        assert copy.read_bytes() == data
        assert call("sftp_download", session_id=isolated, source_path=str(copy),
                    destination_path=str(local))["structuredContent"] == expected
        assert local.read_bytes() == data
        assert local.stat().st_mode & 0o777 == 0o600
        source.write_bytes(b"replacement")
        assert call("sftp_upload", source_path=str(source), destination_path=str(remote))["isError"]
        assert remote.read_bytes() == data
        assert call("sftp_upload", source_path=str(source), destination_path=str(remote),
                    overwrite=True)["structuredContent"]["bytes_copied"] == len(b"replacement")
        assert remote.read_bytes() == b"replacement"
        assert call("sftp_download", source_path=str(remote), destination_path=local.name)["isError"]
        assert local.read_bytes() == data
        assert call("sftp_download", source_path=str(remote), destination_path=local.name,
                    overwrite=True)["structuredContent"]["bytes_copied"] == len(b"replacement")
        assert local.read_bytes() == b"replacement"
        for invalid in ("../outside transfers", str(outside), "outside link"):
            assert call("sftp_upload", source_path=invalid, destination_path=str(root / "unwanted"))["isError"]
            assert call("sftp_download", source_path=str(remote), destination_path=invalid, overwrite=True)["isError"]
        assert outside.read_text() == "outside"
        assert call("sftp_download", source_path=str(remote), destination_path="outside folder/escaped.bin")["isError"]
        assert not (root / "escaped.bin").exists()
        assert not (root / "unwanted").exists()
        assert call("sftp_copy", source_path=str(remote), destination_path=str(remote), overwrite=True)["isError"]
        assert not list(root.rglob(".atermius-transfer-*"))

        folder = root / "text operations"
        original = str(folder / "original.txt")
        renamed = str(folder / "renamed.txt")
        assert call("sftp_mkdir", path=str(folder))["structuredContent"]["created"]
        assert not call("sftp_stat", path=original)["structuredContent"]["exists"]
        assert call("sftp_write_text", path=original, text="中文\n", mode="create")["structuredContent"]["saved"]
        baseline = call("sftp_read_text", path=original)["structuredContent"]
        assert baseline["text"] == "中文\n" and baseline["bytes"] == 7
        assert baseline["sha256"] == hashlib.sha256("中文\n".encode()).hexdigest()
        assert call("sftp_write_text", path=original, text="changed", mode="replace",
                    expected_sha256=baseline["sha256"])["structuredContent"]["saved"]
        conflict = call("sftp_write_text", path=original, text="stale write", mode="replace",
                        expected_sha256=baseline["sha256"])
        assert conflict["isError"] and conflict["structuredContent"]["error"] == "file_changed"
        assert call("sftp_read_text", path=original)["structuredContent"]["text"] == "changed"
        assert call("sftp_rename", **{"from": original, "to": renamed})["structuredContent"]["renamed"]
        items = call("sftp_list", path=str(folder), limit=1)["structuredContent"]["items"]
        assert items[0]["name"] == "renamed.txt" and items[0]["is_file"]
        assert call("sftp_remove", path=str(folder), type="directory")["isError"]
        link = folder / "link"
        link.symlink_to(outside)
        assert call("sftp_stat", path=str(link))["structuredContent"]["type"] == "symlink"
        assert call("sftp_read_text", path=str(link))["isError"]
        assert call("sftp_remove", path=str(link), type="file")["structuredContent"]["removed"]
        assert outside.read_text() == "outside"
        assert call("sftp_remove", path=renamed, type="file")["structuredContent"]["removed"]
        assert call("sftp_remove", path=str(folder), type="directory")["structuredContent"]["removed"]

        check([binary, "logout", *destination])
        assert call("ssh_check")["isError"]
        assert call("ssh_logout", session_id=isolated)["structuredContent"]["closed"]
        assert call("sftp_copy", session_id=isolated, source_path=str(remote), destination_path=str(copy))["isError"]
        proc.stdin.close()
        assert proc.wait(timeout=5) == 0


if __name__ == "__main__":
    signal.alarm(60)
    with tempfile.TemporaryDirectory(prefix="atermius-openssh-") as folder:
        run(str(Path(sys.argv[1]).resolve()), Path(folder))
    print("CLI SSH login, connection reuse, JSON/TOML configuration, MCP discovery and SFTP tools passed.")

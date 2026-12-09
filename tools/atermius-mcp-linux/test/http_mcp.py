"""Test HTTP MCP password/key login against a private, disposable SSH fixture.

python3 test/http_mcp.py /path/to/atermius-mcp-linux  (requires paramiko)
"""
import contextlib
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import urllib.error
import urllib.request

import paramiko


@contextlib.contextmanager
def ssh_fixture(root):
    password = secrets.token_urlsafe(24)
    user_key = paramiko.RSAKey.generate(2048)
    user_key.write_private_key_file(str(root / "identity"))
    os.chmod(root / "identity", 0o600)
    host_key = paramiko.RSAKey.generate(2048)
    ready = threading.Event()
    class Server(paramiko.ServerInterface):
        def get_allowed_auths(self, username):
            return "publickey,password"

        def check_auth_password(self, username, supplied):
            if username == "fixture" and secrets.compare_digest(supplied, password):
                return paramiko.AUTH_SUCCESSFUL
            return paramiko.AUTH_FAILED

        def check_auth_publickey(self, username, key):
            if username == "fixture" and key == user_key:
                return paramiko.AUTH_SUCCESSFUL
            return paramiko.AUTH_FAILED

        def check_channel_request(self, kind, chanid):
            return paramiko.OPEN_SUCCEEDED if kind == "session" else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

        def check_channel_exec_request(self, channel, command):
            if command != b"true":
                return False
            channel.send_exit_status(0)
            ready.set()
            return True

    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        listener.settimeout(0.1)
        transports = []
        done = threading.Event()
        def serve_peer(peer):
            t = paramiko.Transport(peer)
            transports.append(t)
            t.add_server_key(host_key)
            try:
                t.start_server(server=Server())
                while t.is_active() and not done.is_set():
                    chan = t.accept(0.1)
                    if chan is not None:
                        until = time.monotonic() + 3
                        while (not ready.wait(0.02) and t.is_active()
                               and time.monotonic() < until):
                            pass
                        ready.clear()
                        chan.close()
            except (EOFError, OSError, paramiko.SSHException):
                pass
            finally:
                t.close()
        def accept():
            while not done.is_set():
                try:
                    peer, _ = listener.accept()
                    threading.Thread(target=serve_peer, args=(peer,), daemon=True).start()
                except socket.timeout:
                    continue
        thread = threading.Thread(target=accept)
        thread.start()
        try:
            port = listener.getsockname()[1]
            (root / "hosts").write_text(f"[127.0.0.1]:{port} {host_key.get_name()} {host_key.get_base64()}\n")
            yield port, password
        finally:
            done.set()
            thread.join(2)
            for t in transports:
                t.close()


def test(binary, root):
    binary = Path(shutil.copy2(binary, root / "atermius-mcp-linux"))
    # Exercise default filename relative to the executable, from another cwd.
    envfile = root / "atermius-mcp-linux.yaml"
    command = [str(binary), "http-config"]
    first = subprocess.check_output(command, cwd="/", text=True)
    assert envfile.is_file() and envfile.stat().st_mode & 0o777 == 0o600
    assert first == subprocess.check_output(command, cwd="/", text=True)
    agent = json.loads(first)["mcpServers"]["atermius-mcp-linux"]
    auth = agent["headers"]["Authorization"]
    assert auth.startswith("Bearer ") and len(auth) > 45
    with ssh_fixture(root) as (ssh_port, password), socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
        probe.close()
        # Keep the existing custom listener and profiles when adding a missing token.
        envfile.write_text(f"listen: 127.0.0.1:{port}\nhosts:\n  test:\n    host: 127.0.0.1\n"
                           f"    port: {ssh_port}\n    user: fixture\n    identity: identity\n    known_hosts: hosts\n")
        # Keys accepted on first use go to the configuration directory: keep it in the fixture.
        config = root / "config"
        service = subprocess.Popen([str(binary)], cwd="/", stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                   env={**os.environ, "XDG_CONFIG_HOME": str(config)})
        try:
            for _ in range(150):
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=.1):
                        break
                except OSError:
                    assert service.poll() is None, "HTTP daemon exited before listening"
                    time.sleep(.03)
            entry = json.loads(subprocess.check_output(command, text=True))["mcpServers"]["atermius-mcp-linux"]
            auth = entry["headers"]["Authorization"]
            assert entry["url"] == f"http://127.0.0.1:{port}/mcp"
            counter = 0
            def rpc(method, params, *, token=auth, notify=False):
                nonlocal counter
                counter += 1
                msg = {"jsonrpc": "2.0", "method": method, "params": params}
                if not notify:
                    msg["id"] = counter
                request = urllib.request.Request(entry["url"], data=json.dumps(msg).encode(), headers={
                    "Content-Type": "application/json", "Accept": "application/json, text/event-stream",
                    "Authorization": token, "MCP-Protocol-Version": "2025-11-25"})
                with urllib.request.urlopen(request, timeout=15) as reply:
                    if not notify:
                        body = json.load(reply)
                        assert body["id"] == counter and "result" in body
                        return body["result"]
            try:
                rpc("tools/list", {}, token="Bearer wrong")
                raise AssertionError("invalid token accepted")
            except urllib.error.HTTPError as err:
                assert err.code == 401
            rpc("initialize", {"protocolVersion": "2025-11-25", "clientInfo": {"name": "fixture", "version": "1"},
                               "capabilities": {}})
            rpc("notifications/initialized", {}, notify=True)
            def call(name, **args):
                return rpc("tools/call", {"name": name, "arguments": args})
            assert call("hosts_list")["structuredContent"]["hosts"] == ["test"]
            assert call("ssh_login", host="test", password="incorrect")["isError"]
            key = call("ssh_login", host="test")["structuredContent"]["session_id"]
            pw = call("ssh_login", host="test", password=password)["structuredContent"]["session_id"]
            assert key != pw
            for session in [key, pw]:
                assert call("ssh_check", session_id=session)["structuredContent"]["authenticated"]
                assert call("ssh_logout", session_id=session)["structuredContent"]["closed"]
                assert call("ssh_check", session_id=session)["isError"]
            (root / "hosts").write_text("")
            # A host nobody trusted yet: "ask" refuses and names its key; the default trusts it on first use.
            refused = call("ssh_login", host="test", password=password, host_key="ask")
            assert refused["isError"] and "SHA256:" in refused["content"][0]["text"]
            first = call("ssh_login", host="test", password=password)["structuredContent"]
            assert "Trusted a new SSH host key" in first["host_key_notice"]
            assert call("ssh_logout", session_id=first["session_id"])["structuredContent"]["closed"]
            # Remembered on this machine: no notice, and "ask" connects as well.
            again = call("ssh_login", host="test", password=password, host_key="ask")["structuredContent"]
            assert "host_key_notice" not in again
            assert call("ssh_logout", session_id=again["session_id"])["structuredContent"]["closed"]
            # A key that changed since then is refused, whatever host_key says.
            other = paramiko.RSAKey.from_private_key_file(str(root / "identity"))
            (config / "atermius-mcp-linux" / "first_use_known_hosts").write_text(
                f"[127.0.0.1]:{ssh_port} {other.get_name()} {other.get_base64()}\n")
            assert call("ssh_login", host="test", password=password)["isError"]
            assert password not in envfile.read_text()
            toml = subprocess.check_output([*command, "--format", "toml"], text=True)
            native = tomllib.loads(toml)["mcp_servers"]["atermius-mcp-linux"]
            assert native["url"] == entry["url"] and native["http_headers"] == entry["headers"]
        finally:
            service.terminate()
            out, err = service.communicate(timeout=10)
            assert auth.split()[-1] not in out + err and password not in out + err


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="atermius-http-test-") as folder:
        test(Path(sys.argv[1]).resolve(), Path(folder))
    print("YAML bootstrap, HTTP Bearer authentication, SSH key/password login and independent session logout passed.")

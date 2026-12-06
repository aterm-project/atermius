#!/usr/bin/env python3
"""Run file-manager acceptance tests against an isolated local OpenSSH server.

Requires OpenSSH client/server and Flutter. Set FLUTTER_BIN if Flutter is not
on PATH. Temporary keys and configuration leave existing SSH settings intact.
"""

import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import time


def main():
    client_dir = Path(__file__).resolve().parents[1]
    flutter = os.environ.get("FLUTTER_BIN") or shutil.which("flutter")
    if not flutter:
        raise SystemExit("Set FLUTTER_BIN to the flutter executable.")

    with tempfile.TemporaryDirectory(prefix="atermius-file-transfer-") as directory:
        root = Path(directory)
        for name in ("client_key", "host_key"):
            subprocess.run(
                ["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(root / name)],
                check=True,
            )
        commands = root / "bin"
        commands.mkdir()
        ssh = commands / "ssh"
        ssh.write_text(
            f'#!/bin/sh\nexec /usr/bin/ssh -i {root}/client_key -oIdentitiesOnly=yes "$@"\n'
        )
        ssh.chmod(0o700)
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            port = listener.getsockname()[1]
        config = root / "sshd_config"
        config.write_text(
            f"""Port {port}
ListenAddress 127.0.0.1
HostKey {root}/host_key
PidFile {root}/sshd.pid
AuthorizedKeysFile {root}/client_key.pub
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin yes
PubkeyAuthentication yes
UsePAM no
PrintMotd no
Subsystem sftp internal-sftp
LogLevel ERROR
"""
        )
        with (root / "sshd.log").open("w") as log:
            server = subprocess.Popen(
                ["/usr/sbin/sshd", "-D", "-e", "-f", str(config)],
                stdout=log,
                stderr=log,
            )
            try:
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                            break
                    except OSError:
                        time.sleep(0.05)
                else:
                    raise RuntimeError((root / "sshd.log").read_text())
                env = os.environ.copy()
                env.update(
                    ATERMIUS_FILE_TRANSFER_FIXTURE=str(root),
                    ATERMIUS_FILE_TRANSFER_PORT=str(port),
                )
                test_log = root / "test.log"
                with test_log.open("w") as output:
                    result = subprocess.run(
                        [flutter, "test", "--no-pub", "test/file_manager_native_transfer_test.dart",
                         "--reporter", "expanded"],
                        cwd=client_dir,
                        env=env,
                        stdout=output,
                        stderr=subprocess.STDOUT,
                        timeout=200,
                    )
                print("\n".join(test_log.read_text().splitlines()[-40:]), flush=True)
                return result.returncode
            finally:
                server.terminate()
                try:
                    server.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait()


if __name__ == "__main__":
    raise SystemExit(main())

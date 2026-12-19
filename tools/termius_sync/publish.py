"""Publish new SSH/Telnet hosts to an operator's Termius API Bridge."""
import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import http.client
import ipaddress
import json
import os
import sqlite3
import sys
from urllib.parse import urlsplit

from .plan import PROTOCOLS, plan, projection

PAGE_SIZE = 100
MAX_BYTES = 8 * 1024 * 1024


class TransportError(Exception):
    pass


class PublishError(ValueError):
    """Operator-facing message containing no host fields or credentials."""


def endpoint(value, path):
    url = urlsplit(value)
    if (not url.hostname or url.username is not None or url.password is not None
            or url.query or url.fragment or url.path.rstrip("/") != path):
        raise PublishError("Invalid endpoint")
    if url.scheme == "http" and url.hostname != "localhost":
        try:
            loopback = ipaddress.ip_address(url.hostname).is_loopback
        except ValueError:
            loopback = False
        if not loopback:
            raise PublishError("Plain HTTP requires a loopback address")
    if url.scheme not in ("http", "https"):
        raise PublishError("Expected HTTP or HTTPS")
    # Validate the port before starting a batch.
    if url.port == 0:
        raise PublishError("Invalid port")
    return url


def post(url, path, body, headers=None):
    # Direct connection. Redirects must never forward the token or host data.
    connection = (http.client.HTTPSConnection if url.scheme == "https"
                  else http.client.HTTPConnection)(url.hostname, url.port, timeout=20)
    try:
        connection.request("POST", path, json.dumps(body).encode("utf-8"),
                           {"Content-Type": "application/json", **(headers or {})})
        response = connection.getresponse()
        if response.status != 200:
            raise TransportError(f"HTTP {response.status}")
        data = response.read(2 * 1024 * 1024 + 1)
        if len(data) > 2 * 1024 * 1024:
            raise TransportError("Response too large")
        result = json.loads(data)
        if not isinstance(result, dict):
            raise TransportError("Invalid JSON response")
        return result
    except (OSError, http.client.HTTPException, UnicodeError, ValueError) as error:
        raise TransportError("No valid acknowledgement received") from error
    finally:
        connection.close()


def supported_endpoint(row):
    """The SSH, else Telnet, endpoint of a listed Host, or None.

    `protocols` lists every protocol a Host offers with its own port and
    username (default first); hosts listed without it offer only `protocol`.
    """
    offered = row.get("protocols")
    if offered is None:
        offered = [{k: row[k] for k in ("protocol", "port", "username")}]
    if not isinstance(offered, list) or not all(isinstance(item, dict) for item in offered):
        raise PublishError("Invalid host protocol list")
    names = [item.get("protocol") for item in offered]
    if len(names) != len(set(names)):
        raise PublishError("Invalid host protocol list")
    for protocol in ("ssh", "telnet"):
        for item in offered:
            if item["protocol"] == protocol and protocol in PROTOCOLS:
                return {k: item[k] for k in ("protocol", "port", "username")}
    return None


def mcp_hosts(url, expected_vault, token):
    if len(token) < 32 or not all(33 <= ord(char) <= 126 for char in token):
        raise PublishError("Set ATERMIUS_MCP_TOKEN to the local MCP access token")
    headers = {"Authorization": "Bearer " + token, "Accept": "application/json, text/event-stream",
               "MCP-Protocol-Version": "2025-11-25"}
    hosts = {}
    offset = 0
    total = None
    while True:
        reply = post(url, "/mcp", {
            "jsonrpc": "2.0", "id": offset + 1, "method": "tools/call",
            "params": {"name": "hosts_list", "arguments": {"offset": offset, "limit": PAGE_SIZE}},
        }, headers)
        result = reply.get("result") or {}
        page = result.get("structuredContent") or {}
        if (reply.get("id") != offset + 1 or result.get("isError")
                or page.get("vault_id") != expected_vault):
            raise PublishError("Host listing failed or the active Atermius Vault changed")
        count, rows = page.get("total"), page.get("items")
        if (type(count) is not int or count < 0 or not isinstance(rows, list)
                or (total is not None and total != count)
                or len(rows) != min(PAGE_SIZE, count - offset)):
            raise PublishError("Incomplete or changing host listing")
        total = count
        for row in rows:
            key = row["id"]
            if not isinstance(key, str) or not key or key in hosts:
                raise PublishError("Duplicate or missing host ID")
            # A Host may offer several protocols, each with its own port and
            # username: publish its SSH (else Telnet) endpoint, whatever its
            # default protocol is. Keep unsupported IDs during pagination to
            # detect repeated pages.
            chosen = supported_endpoint(row)
            hosts[key] = ({"protocol": chosen["protocol"], "label": row["name"],
                           "address": row["address"], "port": chosen["port"],
                           "username": chosen["username"], "tags": row["tags"]}
                          if chosen is not None else {"protocol": row["protocol"]})
        offset += len(rows)
        if offset == count:
            if page.get("next_offset") is not None:
                raise PublishError("Invalid final host page")
            return hosts
        if page.get("next_offset") != offset:
            raise PublishError("Invalid host page cursor")


def candidate_hosts(snapshot, scope):
    changes = plan(snapshot)
    if snapshot["scope"] != scope:
        raise PublishError("Snapshot does not match the configured Vault pair")
    creates = {change["link"]: snapshot["atermius"]["hosts"][change["link"]]
               for change in changes if change["action"] == "create_in_termius"}
    reviews = [change for change in changes if change["action"] != "create_in_termius"]
    return creates, reviews


def digest(value):
    return hashlib.sha256(json.dumps(value, ensure_ascii=True, sort_keys=True,
                                     separators=(",", ":")).encode("ascii")).hexdigest()


def prepare(hosts, scope):
    requests = []
    for link, row in sorted(hosts.items()):
        if row["protocol"] not in PROTOCOLS:
            continue
        metadata = projection(row)
        settings = {"port": metadata["port"]}
        if metadata["username"]:
            settings["credentials"] = {"username": metadata["username"]}
        body = {"vault": scope["termius_vault"], "address": metadata["address"],
                "label": metadata["label"], "tags": metadata["tags"], row["protocol"]: settings}
        external_id = "atermius-" + digest([scope, link])
        requests.append((link, external_id, body))
    return requests


@contextmanager
def receipts(path, scope, bridge):
    # Hold the same lock during dispatch and manual reconciliation. Commit
    # pending before sending so a crash cannot turn an unknown write into a retry.
    fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
    with os.fdopen(fd, "rb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        db = sqlite3.connect(path)
        try:
            db.execute("CREATE TABLE IF NOT EXISTS pairing (identity TEXT NOT NULL)")
            db.execute("CREATE TABLE IF NOT EXISTS hosts (id TEXT PRIMARY KEY, "
                       "body_hash TEXT NOT NULL, status TEXT NOT NULL)")
            identity = digest([scope, bridge])
            saved = db.execute("SELECT identity FROM pairing").fetchone()
            if saved is None:
                db.execute("INSERT INTO pairing VALUES (?)", (identity,))
                db.commit()
            elif saved != (identity,):
                raise PublishError("Receipt file belongs to another Bridge or Vault pair")
            yield db
        finally:
            db.close()


def publish(db, bridge, requests, report):
    for index, (link, external_id, body) in enumerate(requests):
        body_hash = digest(body)
        saved = db.execute("SELECT body_hash, status FROM hosts WHERE id = ?",
                           (external_id,)).fetchone()
        if saved is None:
            db.execute("INSERT INTO hosts VALUES (?, ?, 'pending')", (external_id, body_hash))
            db.commit()
            try:
                post(bridge, f"/v1/host/{external_id}/", body)
            except TransportError as error:
                report.append({"link": link, "external_id": external_id,
                               "action": "review_delivery", "reason": str(error)})
                report.extend({"link": unsent, "action": "not_attempted"}
                              for unsent, _, _ in requests[index + 1:])
                break
            db.execute("UPDATE hosts SET status = 'created' WHERE id = ?", (external_id,))
            db.commit()
            action = "created"
        elif saved[1] == "pending":
            action = "review_delivery"
        elif saved[0] != body_hash:
            action = "review_update"
        else:
            action = "already_created"
        report.append({"link": link, "external_id": external_id, "action": action})


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge-url", required=True)
    parser.add_argument("--atermius-vault", required=True, help="Atermius Vault ID")
    parser.add_argument("--termius-vault", required=True, help="Exact Termius Vault name")
    parser.add_argument("--state", required=True, help="SQLite receipts for this pairing")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--mcp-url", help="Read permitted hosts from the unlocked Atermius client")
    source.add_argument("--snapshot", metavar="FILE", help="Apply create_in_termius from a planner snapshot")
    source.add_argument("--confirm-created", metavar="EXTERNAL_ID", help="Record a pending creation verified in Termius")
    source.add_argument("--confirm-absent", metavar="EXTERNAL_ID", help="Release a pending creation verified absent in Termius")
    args = parser.parse_args(argv)
    try:
        bridge = endpoint(args.bridge_url, "")
        scope = {"termius_vault": args.termius_vault, "atermius_vault": args.atermius_vault}
        if any(not value.strip() for value in scope.values()):
            raise PublishError("Both Vaults are required")
        report = []
        hosts = {}
        if args.snapshot:
            with open(args.snapshot, "rb") as stream:
                data = stream.read(MAX_BYTES + 1)
            if len(data) > MAX_BYTES:
                raise PublishError("Snapshot too large")
            hosts, report = candidate_hosts(json.loads(data), scope)
        elif args.mcp_url:
            hosts = mcp_hosts(endpoint(args.mcp_url, "/mcp"), args.atermius_vault,
                              os.environ.get("ATERMIUS_MCP_TOKEN", ""))
        requests = prepare(hosts, scope)
        with receipts(args.state, scope, bridge.geturl().rstrip("/")) as db:
            if args.confirm_absent or args.confirm_created:
                external_id = args.confirm_absent or args.confirm_created
                sql = ("DELETE FROM hosts" if args.confirm_absent
                       else "UPDATE hosts SET status = 'created'")
                if db.execute(sql + " WHERE id = ? AND status = 'pending'", (external_id,)).rowcount != 1:
                    raise PublishError("No pending receipt for that external ID")
                db.commit()
            else:
                publish(db, bridge, requests, report)
        print(json.dumps(report))
        return int(any(row["action"] not in ("created", "already_created") for row in report))
    except PublishError as error:
        print(str(error), file=sys.stderr)
    except TransportError as error:
        print(f"Source request failed: {error}", file=sys.stderr)
    except (OSError, sqlite3.Error, UnicodeError, ValueError, TypeError, AttributeError, KeyError,
            RecursionError):
        print("Cannot publish. Check endpoints, MCP authorization, Vault pairing, input and receipt file.",
              file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())

"""Install the pinned MIT planner as an import-only dependency, outside the checkout."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import secrets
import tarfile
import urllib.request
import zipfile

ROOT = Path(os.getenv("XDG_CONFIG_HOME") or Path.home()/".config")/"atermius-skydive"
REV = "c8b7d2a9c4631a951a42b41f5e0f4f7d28779de5"
SOURCE = "83da2d1e1ab4dcd729c06c881c543fe0590c52de54fcfe0f78479591d24a7ccd"
LIB = "f52cbf88a61ce634ff2655900db8862cb5cbe3d1152cb88adfd5aa5fb0ec0670"
MODULES = """__init__ clock commands config draw elements platforms redact telemetry types
act/__init__ act/events act/executor act/keys act/mapping
brain/__init__ brain/loop brain/prompt decide/__init__ decide/base decide/local
providers/__init__ providers/base safety/__init__ safety/gate safety/killswitch tasks/__init__"""


def build():
    url = "https://codeload.github.com/Anil-matcha/open-skydive/tar.gz/" + REV
    with urllib.request.urlopen(url, timeout=40) as response:
        source = response.read(32 << 20)
    if hashlib.sha256(source).hexdigest() != SOURCE:
        raise SystemExit("Unexpected upstream archive digest")
    paths = {"src/openskydive/" + x + ".py" for x in MODULES.split()} | {"LICENSE"}
    buf = io.BytesIO()
    with tarfile.open(fileobj=io.BytesIO(source), mode="r:gz") as src, zipfile.ZipFile(buf, "w") as out:
        for name in sorted(paths):
            entry = src.getmember(f"open-skydive-{REV}/{name}")
            if not entry.isfile() or entry.size > 1 << 20:
                raise SystemExit("Unexpected archive member")
            info = zipfile.ZipInfo(name.removeprefix("src/"))
            info.create_system = 3
            info.external_attr = 0o100444 << 16
            out.writestr(info, src.extractfile(entry).read())
    return buf.getvalue()


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--bundle", type=Path, help="Previously built, digest-checked library")
    args = parser.parse_args()
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    target = ROOT/"planner.zip"
    if not target.exists():
        lib = args.bundle.read_bytes() if args.bundle else build()
        if hashlib.sha256(lib).hexdigest() != LIB:
            raise SystemExit("Unexpected Open Skydive library digest")
        with target.open("xb") as out:
            out.write(lib)
    if hashlib.sha256(target.read_bytes()).hexdigest() != LIB:
        raise SystemExit("Existing library failed integrity check")
    if not (ROOT/"client.json").exists():
        with (ROOT/"client.json").open("x") as out:
            json.dump({"url": "ws://127.0.0.1:18796", "key": secrets.token_hex(32)}, out)
    print("Open Skydive ready:", REV, ROOT)

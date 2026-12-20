"""Package the managed BE6500 release in an empty directory."""
import gzip
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

import build
import panel_v2_build as panel

HERE = Path(__file__).resolve().parent
MANAGER = ("permanent.sh", "permanent-selection.sh", "permanent-selection.lua",
           "permanent-slots.sh", "storage-preflight.sh", "trial-profile-verify.sh")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def manager(files):
    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode="wb", mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode="w") as tar:
            for name, data in sorted(files.items()):
                item = tarfile.TarInfo(name)
                item.size = len(data)
                item.mode = 0o700 if name.endswith(".sh") else 0o600
                tar.addfile(item, io.BytesIO(data))
    return buf.getvalue()


def inspect(payload):
    hashes = {}
    with tarfile.open(fileobj=io.BytesIO(payload), mode="r:gz") as tar:
        for entry in tar:
            name = entry.name
            if (not entry.isfile() or name in hashes or name.startswith("/")
                    or ".." in Path(name).parts or name.startswith(("configs/", "state/"))
                    or Path(name).name in ("CrashCore", "CrashCore.raw", "authorized_keys", "cache.db")
                    or name.endswith((".yaml", ".yml", ".key", ".pem"))):
                raise ValueError("Unexpected member " + name)
            data = tar.extractfile(entry).read()
            if re.search(rb"-----BEGIN [A-Z ]*PRIVATE KEY-----|https?://sub[.]109091[.]xyz/|(?:ss|vless|hy2|hysteria2)://[^\s]{12,}", data):
                raise ValueError("Possible private data in " + name)
            if name.endswith(".sh") or name == "web/cgi-bin/profile":
                subprocess.run(["busybox", "ash", "-n"], input=data, check=True)
            if name.endswith(".lua"):
                subprocess.run(["luac", "-p", "-"], input=data, check=True)
            hashes[name] = digest(data)
    return hashes


def package():
    with tempfile.TemporaryDirectory() as tmp:
        build.OUT = Path(tmp)
        build.build()
        build.build(panel_v2=True)
        files = {n: (HERE / n).read_bytes() for n in MANAGER}
        files["trial.sh"] = (build.OUT / "trial.sh").read_bytes()
        if digest((build.OUT / build.NAME).read_bytes()).encode() not in files["trial.sh"]:
            raise ValueError("Missing trial digest")
        runtime = (build.OUT / panel.NAME).read_bytes()
    result = {"runtime.tar.gz": runtime, "manager.tar.gz": manager(files)}
    archives = {k: {"sha256": digest(v), "bytes": len(v), "files": inspect(v)}
                for k, v in result.items()}
    members = archives["runtime.tar.gz"]["files"]
    if (members.get("be6500-permanent.abi") != digest(b"3\n")
            or members.get("be6500.version") != digest((panel.VERSION + "\n").encode())):
        raise ValueError("Unexpected ABI or version")
    for name in ("CHANGELOG.md", "UPGRADE.md"):
        result[name] = (HERE / name).read_bytes()
    if not result["CHANGELOG.md"].startswith(("# " + panel.NUMBER + "\n").encode()):
        raise ValueError("Changelog version mismatch")
    manifest = dict(version=panel.VERSION, commit=panel.COMMIT, abi=3,
                    target="BE6500 Pro managed", archives=archives)
    result["manifest.json"] = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode()
    result["SHA256SUMS"] = "".join(f"{digest(v)}  {k}\n" for k, v in sorted(result.items())).encode()
    return result


if __name__ == "__main__":
    if len(sys.argv) != 2 or panel.COMMIT == "local":
        sys.exit("Usage in a git checkout: python3 -B be6500/release.py EMPTY_DIRECTORY")
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        sys.exit("Destination must be empty")
    bundle = package()
    if bundle != package():
        sys.exit("Non-reproducible release")
    for name, data in bundle.items():
        (out / name).write_bytes(data)

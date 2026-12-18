"""Synthetic controller and official GitHub fixtures for the read-only core action."""
from __future__ import annotations

import json
import os
import pathlib
import shlex
import shutil
import subprocess
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
HEAD = "148bb6b3c8cc473abf6fc7a5b42070ea4e6e9330"
BASE = "3b5380eaed1d5dd4d34fc1fdac0fe2b7b6d9842f"
API = "https://api.github.com/repos/MetaCubeX/mihomo/"
SHELL = shlex.split(os.environ.get("TEST_SHELL", "sh"))

CURL = r'''#!/usr/bin/env python3
import json, os, pathlib, stat, sys
args = sys.argv[1:]
assert args[0] == "-q" and "-L" not in args and "-k" not in args
assert os.environ.get("INSIDE_CORE_CHECK_LOCK") is None
assert args[args.index("--proto")+1] == "=https"
assert args[args.index("--noproxy")+1] == "*"
assert args[args.index("--max-redirs")+1] == "0"
assert args[args.index("--max-time")+1] == "4"
assert args[args.index("--max-filesize")+1] == "524288"
assert "-u" not in args and "SECRET_SENTINEL" not in " ".join(args)
assert len([a for a in args if a.startswith("https://")]) == 1
url = args[-1]
temp = pathlib.Path(args[args.index("-o")+1])
assert temp.parent == pathlib.Path("/tmp") and temp.name.startswith("sc-core-check.")
assert stat.S_IMODE(temp.stat().st_mode) == 0o600
with open(os.environ["CALLS"], "a") as f:
    f.write(json.dumps([url, str(temp)])+"\n")
data = json.loads(os.environ["MOCK_RESPONSES"])
assert url in data, url
if os.environ.get("DELETE_PARSER") == "yes":
    pathlib.Path(os.environ["CRASHDIR"], "libs", "panel-v2-core-check.lua").unlink(missing_ok=True)
body = data[url]
if body == "__network_error__": sys.exit(22)
if body == "__oversize__":
    temp.write_bytes(b"x" * 524289)
elif body == "__malformed__":
    temp.write_text("SECRET_SENTINEL malformed data")
else:
    temp.write_text(json.dumps(body))
'''

class CoreCheck(unittest.TestCase):
    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory(prefix="sc-test-core-check-")
        self.root = pathlib.Path(self.tempdir.name)
        (self.root / "libs").mkdir()
        self.parser = self.root / "libs" / "panel-v2-core-check.lua"
        shutil.copyfile(HERE / "core-check.lua", self.parser)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        mock = self.bin / "curl"
        mock.write_text(CURL)
        mock.chmod(0o755)
        self.calls_path = self.root / "calls"
        self.env = {
            **os.environ,
            "PATH": str(self.bin) + ":" + os.environ["PATH"],
            "CRASHDIR": str(self.root),
            "CALLS": str(self.calls_path),
            "DELETE_PARSER": "no",
        }

    def tearDown(self):
        self.tempdir.cleanup()

    def check(self, current, responses, expected, failure=False, delete_parser=False,
              external_commands=None):
        self.calls_path.unlink(missing_ok=True)
        env = self.env | {
            "CURRENT_JSON": json.dumps(current),
            "MOCK_RESPONSES": json.dumps({API + k: v for k, v in responses.items()}),
            "CURRENT_LOCK_FAIL": "yes" if failure else "no",
            "DELETE_PARSER": "yes" if delete_parser else "no",
        }
        script = r'''
permanent_with_lock() (
  [ "$CURRENT_LOCK_FAIL" = no ] || return 1
  INSIDE_CORE_CHECK_LOCK=yes; export INSIDE_CORE_CHECK_LOCK
  "$@"
)
permanent_panel_controller() {
  [ "$INSIDE_CORE_CHECK_LOCK" = yes ] &&
  [ "$#" = 2 ] && [ "$1:$2" = GET:version ] || return 1
  printf '%s' "$CURRENT_JSON"
}
. "$1"
permanent_core_check
'''
        proc = subprocess.run(SHELL + ["-c", script, "test", str(HERE / "core-check.sh")],
                              env=env, capture_output=True, text=True, timeout=15)
        self.assertEqual(proc.returncode, 0, proc.stderr or proc.stdout)
        self.assertEqual(proc.stderr, "")
        self.assertNotIn("SECRET_SENTINEL", proc.stdout)
        self.assertEqual(proc.stdout, json.dumps(expected, separators=(",", ":")) + "\n")
        calls = [json.loads(row) for row in self.calls_path.read_text().splitlines()] if self.calls_path.exists() else []
        if external_commands is not None:
            self.assertEqual([u for u, _ in calls], [API + x for x in external_commands])
        for _, temp in calls:
            self.assertFalse(pathlib.Path(temp).exists(), temp)

    @staticmethod
    def reported(current, channel, official, status):
        return {"current": current, "channel": channel, "official": official, "status": status}

    @staticmethod
    def stable(latest):
        return {"tag_name": latest, "draft": False, "prerelease": False,
                "assets": [{"url": "SECRET_SENTINEL"}], "body": "SECRET_SENTINEL"}

    @staticmethod
    def tag(sha=HEAD):
        return {"ref": "refs/tags/Prerelease-Alpha", "object": {"type": "commit", "sha": sha}}

    @staticmethod
    def comparison(status="ahead", base=BASE, merge=BASE, ahead=1, behind=0):
        return {"status": status, "base_commit": {"sha": base}, "merge_base_commit": {"sha": merge},
                "ahead_by": ahead, "behind_by": behind, "files": "SECRET_SENTINEL"}

    def test_stable_num_compare(self):
        for current, status in [("v1.19.9", "update_available"), ("1.19.17", "up_to_date"),
                                ("v1.19.101", "ahead"), ("v1.18.900", "update_available")]:
            with self.subTest(current=current):
                self.check({"version": current, "secret": "SECRET_SENTINEL"},
                           {"releases/latest": self.stable("v1.19.17")},
                           self.reported(current, "stable", "v1.19.17", status),
                           external_commands=["releases/latest"])

    def test_stable_refuses_invalid_official(self):
        bodies = [self.stable("v1.019.17"), self.stable("v1.20.1-beta"),
                  self.stable("v1.20.1") | {"prerelease": True},
                  self.stable("v1.20.1") | {"draft": True},
                  "__network_error__", "__oversize__", "__malformed__"]
        for body in bodies:
            with self.subTest(body=body):
                self.check({"version": "v1.19.17"}, {"releases/latest": body},
                           self.reported("v1.19.17", "stable", None, "unavailable"),
                           external_commands=["releases/latest"])

    def test_alpha_immutable_compare(self):
        current = "alpha-" + BASE[:7]
        ep = f"compare/{BASE[:7]}...{HEAD}?per_page=1&page=2"
        bodies = [
            (self.comparison(), "update_available"),
            (self.comparison(base="7" * 40), "alpha_different"),
            (self.comparison(merge="7" * 40), "alpha_different"),
            (self.comparison(ahead=1.5), "alpha_different"),
            (self.comparison(ahead=0, behind=1), "alpha_different"),
            (self.comparison(status="behind", merge=HEAD, ahead=0, behind=1), "ahead"),
            ("__network_error__", "alpha_different"),
        ]
        for body, status in bodies:
            with self.subTest(body=body):
                self.check({"version": current}, {"git/ref/tags/Prerelease-Alpha": self.tag(), ep: body},
                           self.reported(current, "alpha", "alpha-" + HEAD[:7], status),
                           external_commands=["git/ref/tags/Prerelease-Alpha", ep])

    def test_alpha_matching_and_unordered(self):
        for v, status in [("alpha-" + HEAD[:7], "up_to_date"), ("Alpha-20261213", "alpha_different")]:
            with self.subTest(v=v):
                self.check({"version": v}, {"git/ref/tags/Prerelease-Alpha": self.tag()},
                           self.reported(v, "alpha", "alpha-" + HEAD[:7], status),
                           external_commands=["git/ref/tags/Prerelease-Alpha"])

    def test_invalid_alpha_tag_never_drives_compare(self):
        current = "alpha-" + BASE[:7]
        for data in [self.tag("0../head"), self.tag() | {"ref": "refs/heads/Alpha"},
                     self.tag() | {"object": {"type": "tag", "sha": HEAD}}]:
            with self.subTest(data=data):
                self.check({"version": current}, {"git/ref/tags/Prerelease-Alpha": data},
                           self.reported(current, "alpha", None, "unavailable"),
                           external_commands=["git/ref/tags/Prerelease-Alpha"])

    def test_unrecognized_or_unavailable_is_offline(self):
        for doc in [{"version": "local_build-v1"}, {"version": "bad\n<unsafe>"},
                    {"version": [1]}, {"version": "v01.1.0"}, {"version": "ß"}]:
            with self.subTest(doc=doc):
                v = doc["version"] if doc["version"] in ("local_build-v1", "v01.1.0") else ""
                self.check(doc, {}, self.reported(v, "unknown", None, "unrecognized"),
                           external_commands=[])
        self.check({}, {}, self.reported("", "unknown", None, "unavailable",), failure=True,
                   external_commands=[])

    def test_parser_pinned_during_runtime_removal(self):
        self.check({"version": "v1.19.17"}, {"releases/latest": self.stable("v1.19.18")},
                   self.reported("v1.19.17", "stable", "v1.19.18", "update_available"),
                   delete_parser=True, external_commands=["releases/latest"])

if __name__ == "__main__":
    unittest.main()

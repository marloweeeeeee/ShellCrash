"""Check the opt-in build does not change the deployed LAN runtime."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest

import build
import panel_v2_build
import permanent_build


class PanelV2Build(unittest.TestCase):
    def test_versioned_lan_bundle_only(self):
        prior = build.OUT
        with tempfile.TemporaryDirectory() as work:
            build.OUT = Path(work)
            try:
                build.build(permanent=True)
                build.build(panel_v2=True)
                old = build.OUT / permanent_build.NAME
                new = build.OUT / panel_v2_build.NAME
                self.assertEqual(hashlib.sha256(old.read_bytes()).hexdigest(),
                                 "82173bed1a92542b484e796961aa4255f34b7dd8bea216663843ae5c39046701")
                with tarfile.open(old, "r:gz") as a, tarfile.open(new, "r:gz") as b:
                    self.assertEqual(set(b.getnames()) - set(a.getnames()),
                                     {"libs/panel-v2-control.lua", "libs/panel-v2-core-check.lua"})
                    delta = {name for name in a.getnames()
                             if a.extractfile(name).read() != b.extractfile(name).read()}
                    self.assertEqual(delta, {"be6500.version", "menus/6_core_config.sh",
                                             "web/index.html", "web/style.css", "web/app.js",
                                             "web/cgi-bin/profile", "libs/nodes.lua"})
                    self.assertEqual(b.extractfile("be6500-permanent.abi").read(), b"1\n")
                    v = panel_v2_build.VERSION.encode()
                    page = b.extractfile("web/index.html").read()
                    self.assertIn(b'name="shellcrash-panel-version" content="' + v + b'"', page)
                    self.assertIn(b'href="style.css?v=' + v + b'"', page)
                    self.assertIn(b'src="app.js?v=' + v + b'"', page)
                    self.assertIn(b'data-panel-boot', page)
                    self.assertNotIn(b'@PANEL_VERSION@', page)
                    self.assertGreater(panel_v2_build.static_mtime(), 0)
                    for name in panel_v2_build.STATIC_WEB:
                        self.assertEqual(b.getmember(name).mtime, panel_v2_build.static_mtime())
                        self.assertEqual(a.getmember(name).mtime, 0)
                    self.assertIn(b"0.0.0.0:9998", b.extractfile("panel.sh").read())
                    self.assertEqual(b.getmember("web/cgi-bin/profile").mode, 0o755)
                    cgi = b.extractfile("web/cgi-bin/profile").read()
                    old_cgi = a.extractfile("web/cgi-bin/profile").read()
                    for probe in (b"$REMOTE_ADDR", b"$HTTP_HOST", b"$HTTP_ORIGIN",
                                  b"$REQUEST_METHOD", b"$CONTENT_TYPE"):
                        before = [line for line in old_cgi.splitlines() if probe in line]
                        after = [line for line in cgi.splitlines() if probe in line]
                        self.assertTrue(before)
                        self.assertEqual(before, after)
                digest = hashlib.sha256(new.read_bytes()).hexdigest()
                build.build(panel_v2=True)
                self.assertEqual(hashlib.sha256(new.read_bytes()).hexdigest(), digest)
            finally:
                build.OUT = prior

    def test_physical_nodes_and_nested_selectors(self):
        lua = shutil.which("lua")
        if not lua or subprocess.run([lua, "-e", 'require("cjson")'], capture_output=True).returncode:
            self.skipTest("Lua/cjson unavailable")
        with tempfile.TemporaryDirectory() as d:
            script = Path(d, "nodes.lua")
            script.write_text(panel_v2_build.typed_nodes(
                (build.ROOT / "be6500" / "nodes.lua").read_text()))
            proxies = {
                "默认": {"type": "Selector", "now": "香港", "all": ["香港", "DIRECT"]},
                "游戏": {"type": "Selector", "now": "默认",
                         "all": ["默认", "自动", "香港", "东京", "DIRECT", "遗漏"]},
                "自动": {"type": "URLTest", "all": ["香港", "东京"]},
                "香港": {"type": "Shadowsocks"},
                "东京": {"type": "Hysteria2"},
                "DIRECT": {"type": "Direct"},
            }
            def run(op, group="", item=""):
                return subprocess.run([lua, str(script), op],
                                      input=f"{group}\n{item}\n" + json.dumps({"proxies": proxies}, ensure_ascii=False),
                                      capture_output=True, text=True)
            result = run("groups")
            self.assertEqual(result.returncode, 0, result.stderr)
            game = next(g for g in json.loads(result.stdout)["groups"] if g["name"] == "游戏")
            self.assertEqual(game["kinds"], {"默认": "group", "自动": "group", "香港": "node",
                                            "东京": "node", "DIRECT": "action", "遗漏": "unknown"})
            for item in ("默认", "自动", "DIRECT", "遗漏"):
                self.assertNotEqual(run("measure", "游戏", item).returncode, 0)
            self.assertEqual(run("measure", "游戏", "东京").returncode, 0)
            nested = run("select", "游戏", "默认")
            self.assertEqual(nested.returncode, 0)
            self.assertEqual(json.loads(nested.stdout.splitlines()[-1]), {"name": "默认"})


if __name__ == "__main__":
    unittest.main()

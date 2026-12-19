"""Check the opt-in build does not change the deployed LAN runtime."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import shlex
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
                                     {"libs/panel-cache.json", "web/icon.png", "libs/dashboard.lua", "libs/panel-v2-control.lua", "libs/panel-v2-core-check.lua", "libs/net-tune.sh", "libs/managed-launch.sh"})
                    retired = {n for n in a.getnames() if n.startswith(("menus/", "lang/")) and
                               n not in {"menus/6_core_config.sh", "menus/task_cmd.sh", "lang/chs/task_cmd.lang"}}
                    self.assertEqual(set(a.getnames()) - set(b.getnames()), retired | {
                        "libs/sb_endpoints.sh", "libs/sb_inbounds.sh",
                        "starts/singbox_check.sh", "starts/singbox_modify.sh",
                        "starts/singbox_config_check.sh", "menus/providers_singbox.sh",
                        "starts/check_network.sh", "starts/clash_check.sh",
                        "starts/clash_config_check.sh", "starts/clash_modify.sh",
                        "singbox_providers.list",
                        "starts/check_core.sh", "starts/core_exchange.sh", "libs/check_cpucore.sh",
                        "libs/check_dir_avail.sh", "libs/gen_base64.sh", "libs/get_ecsip.sh",
                        "libs/meta_listeners.sh", "libs/urlencode.sh", "libs/web_get_lite.sh",
                        "dns_direct_domains.list", "servers.list"})
                    delta = {name for name in set(a.getnames()) & set(b.getnames())
                             if a.extractfile(name).read() != b.extractfile(name).read()}
                    self.assertEqual(delta, {"panel.sh", "libs/get_config.sh", "menu.sh", "libs/set_cron.sh", "libs/web_save.sh", "libs/web_restore.sh", "start.sh", "starts/bfstart.sh", "starts/afstart.sh", "be6500.version", "menus/6_core_config.sh",
                                             "web/index.html", "web/style.css", "web/app.js",
                                             "web/cgi-bin/profile", "libs/nodes.lua"})
                    self.assertEqual(b.extractfile("be6500-permanent.abi").read(), b"1\n")
                    v = panel_v2_build.VERSION.encode()
                    page = b.extractfile("web/index.html").read()
                    self.assertIn(b'name="shellcrash-panel-version" content="' + v + b'"', page)
                    self.assertIn(b'-H "$PWD/libs/panel-cache.json"', b.extractfile("panel.sh").read())
                    rule, = json.load(b.extractfile("libs/panel-cache.json"))["request"]
                    self.assertEqual(rule[:3], ["if", ["eq", "SCRIPT_NAME", "/index.html"],
                                                ["add-header", "Cache-Control", "no-cache"]])
                    expected = ["or"]
                    for asset in ("style.css", "app.js", "icon.png"):
                        digest = hashlib.sha256(b.extractfile("web/" + asset).read()).hexdigest()
                        self.assertIn(f'{asset}?v={digest[:16]}"'.encode(), page)
                        expected.append(["eq", "REQUEST_URI", f"/{asset}?v={digest[:16]}"])
                    self.assertEqual(rule[3], ["if", expected, ["add-header", "Cache-Control",
                                                               "public, max-age=31536000, immutable"]])
                    self.assertIn(panel_v2_build.COMMIT[:10].encode(), page)
                    self.assertIn(v, b.extractfile("web/app.js").read())
                    self.assertIn(b'data-panel-boot', page)
                    self.assertNotIn(b'@PANEL_VERSION@', page)
                    self.assertGreater(panel_v2_build.static_mtime(), 0)
                    for name in panel_v2_build.STATIC_WEB:
                        self.assertEqual(b.getmember(name).mtime, panel_v2_build.static_mtime())
                        if name == "web/icon.png":
                            self.assertIn(b'href="icon.png?v=',page)
                            self.assertTrue(b.extractfile(name).read().startswith(b'\x89PNG\r\n\x1a\n'))
                        else:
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

    def test_unchanged_avoids_second_core(self):
        files = panel_v2_build.collect_panel_v2(permanent_build.collect_permanent(build.collect()))
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / 'menu').write_bytes(files['menus/6_core_config.sh'])
            for name in ('start.sh', 'starts/bfstart.sh', 'starts/afstart.sh', 'libs/net-tune.sh'):
                subprocess.run(['sh','-n'], input=files[name], check=True)
            self.assertNotIn(b'set_udp_buffer_limit', files['starts/bfstart.sh'])
            self.assertIn(b'net-tune.sh" restore', files['start.sh'])
            self.assertIn(b'net-tune.sh" apply', files['starts/afstart.sh'])
            script = r'''
set -e
CRASHDIR=$PWD TMPDIR=$PWD BINDIR=$PWD crashcore=meta
mkdir -p configs/direct/a
printf 'a\n\n100\n' >configs/direct/active
echo contents >configs/direct/a/config.yaml
echo https://fixture.invalid/a >configs/direct/a/url
echo 100 >crash_start_time
printf '#!/bin/sh\necho validate >>calls\nexit 1\n' >CrashCore
chmod +x CrashCore
. ./menu
direct_preflight() { return 0; }
pidof() { [ ! -f stopped ]; }
direct_ready() { [ ! -f offline ]; }
curl() { cat >/dev/null; cp download "$TMPDIR/direct.lock/download"; }
cp configs/direct/a/config.yaml download
cp download config.yaml
permanent_direct_apply "" ""
[ ! -f calls ]
for flag in offline .start_error; do
    touch "$flag"
    if permanent_direct_apply "" "" >out; then exit 1; fi
    grep -q 运行状态未确认 out
    rm "$flag"
done
echo different >config.yaml
if permanent_direct_apply "" "" >out; then exit 1; fi
grep -q 运行状态未确认 out
[ ! -f calls ] && [ ! -e configs/direct/b ] && [ ! -e direct.lock ]
touch stopped
if permanent_direct_apply "" ""; then exit 1; fi
rm stopped
echo changed >download
if permanent_direct_apply "" ""; then exit 1; fi
[ "$(wc -l <calls)" -eq 2 ]
'''
            subprocess.run(['sh','-c',script],cwd=d,check=True)

    def test_physical_nodes_and_nested_selectors(self):
        lua = shutil.which("lua")
        if not lua or subprocess.run([lua, "-e", 'require("cjson")'], capture_output=True).returncode:
            self.skipTest("Lua/cjson unavailable")
        with tempfile.TemporaryDirectory() as d:
            script = Path(d, "nodes.lua")
            script.write_bytes((build.ROOT / "be6500/panel-v2/nodes.lua").read_bytes())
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
                                      input=f"{group}\n{item}\n" + json.dumps({"providers": {}}) + "\n" + json.dumps({"proxies": proxies}, ensure_ascii=False),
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


    def test_cgi_routes_provider_members_before_generic_delay(self):
        lua = shutil.which("lua")
        if not lua or subprocess.run([lua, "-e", 'require("cjson")'], capture_output=True).returncode:
            self.skipTest("Lua/cjson unavailable")
        busybox = shutil.which("busybox")
        shell = [busybox, "ash"] if busybox else ["/bin/sh"]
        parent = os.getenv("SC_PANEL_BASELINE_ARCHIVE")
        src = Path(__file__).resolve().parent
        proxies = {
            "🚀 默认": {"type": "Selector", "all": ["东京 + 一", "DIRECT"]},
            "🎮 游戏": {"type": "Selector", "all": ["🚀 默认", "香港 & 二", "本地"]},
            # Provider-only member deliberately absent from /proxies.
            "香港 & 二": {"type": "Hysteria2"},
            "本地": {"type": "Shadowsocks"},
            "DIRECT": {"type": "Direct"},
        }
        owner = {"vehicleType": "HTTP", "proxies": [{"name": "东京 + 一"}, {"name": "香港 & 二"}]}
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            archive = root / panel_v2_build.NAME
            prior = build.OUT
            try:
                build.OUT = root
                build.build(panel_v2=True)
            finally:
                build.OUT = prior

            def install(archive, path):
                path.mkdir()
                with tarfile.open(archive, "r:gz") as tar:
                    for member in ("be6500.version", "web/cgi-bin/profile", "libs/nodes.lua",
                                   "menus/6_core_config.sh", "menu.sh", "libs/get_config.sh"):
                        target = path / member
                        target.parent.mkdir(parents=True, exist_ok=True)
                        target.write_bytes(tar.extractfile(member).read())
                (path / "configs").mkdir()
                (path / "configs/command.env").touch()
                tools = path / "tools"
                tools.mkdir()
                for tool in ("tr", "cat", "sed", "head", "tail", "wc", "grep", "awk"):
                    (tools / tool).symlink_to(shutil.which(tool))
                (path / "configs/ShellCrash.cfg").write_text(f'''
PATH="$PWD/tools"
TMPDIR=$PWD db_port=9999 secret=synthetic dns_nameserver=synthetic
for unavailable in od jq python python3 nohup hostname unshare; do
    command -v "$unavailable" >/dev/null && exit 1
done
lua() {{ LUA_CPATH={shlex.quote(os.getenv('LUA_CPATH', ';;'))} {shlex.quote(lua)} "$@"; }}
curl() {{
    IFS= read -r auth
    [ "$auth" = 'Authorization: Bearer synthetic' ] || return 1
    for v do last=$v; done
    printf '%s\\n' "$last" >> received
    case "$last" in
        */providers/proxies) cat providers.json ;;
        */proxies) cat proxies.json ;;
        */providers/proxies/%E8%AE%A2%E9%98%85%20%2B/*/healthcheck\\?*)
            case "$last" in
                */%E4%B8%9C%E4%BA%AC%20%2B%20%E4%B8%80/healthcheck\\?*) n=41 ;;
                */%E9%A6%99%E6%B8%AF%20%26%20%E4%BA%8C/healthcheck\\?*) n=103 ;;
                *) return 1 ;;
            esac
            if [ -f timeout ]; then return 22
            else printf '{{"delay":%s}}' "$n"; fi ;;
        */proxies/%E6%9C%AC%E5%9C%B0/delay\\?*) printf '{{"delay":19}}' ;;
        */proxies/*/delay\\?*) printf '{{"message":"synthetic unavailable"}}\\n503' ;;
        *) return 1 ;;
    esac
}}
''')
                (path / "proxies.json").write_text(json.dumps({"proxies": proxies}))
                (path / "providers.json").write_text(json.dumps({"providers": {"订阅 +": owner,
                    "virtual": {"vehicleType": "Compatible", "proxies": owner["proxies"]}}}))
                return path

            def request(path, group, node, status):
                body = f"{group}\n{node}\n".encode()
                calls = path / "received"
                calls.write_text("")
                proc = subprocess.run(shell + ["web/cgi-bin/profile"], cwd=path, input=body,
                    capture_output=True, check=True, timeout=5, env=dict(os.environ,
                        REMOTE_ADDR="192.168.31.12", HTTP_HOST="192.168.31.1:9998",
                        HTTP_ORIGIN="http://192.168.31.1:9998", REQUEST_METHOD="POST",
                        CONTENT_TYPE="application/x-shellcrash", CONTENT_LENGTH=str(len(body)),
                        DOCUMENT_ROOT=str(path / "web"), QUERY_STRING="measure"))
                headers, result = proc.stdout.split(b"\r\n\r\n")
                self.assertIn(f"Status: {status}".encode(), headers, calls.read_text())
                self.assertNotIn(b"synthetic", result)
                return json.loads(result), calls.read_text().splitlines()

            cases = (("🚀 默认", "东京 + 一", 41), ("🎮 游戏", "香港 & 二", 103))
            if parent:
                old = install(Path(parent), root / "old")
                for group, node, _ in cases[:1]:
                    result, calls = request(old, group, node, 503)
                    self.assertEqual(result, {"error": "nodes"})
                    self.assertEqual(len(calls), 1, calls)
            new = install(archive, root / "new")
            listed = subprocess.run(shell + ["menu.sh", "profile", "groups"], cwd=new,
                                    capture_output=True, check=True)
            groups = {g["name"]: g for g in json.loads(listed.stdout)["groups"]}
            self.assertEqual(groups["🚀 默认"]["kinds"]["东京 + 一"], "node")
            for group, node, delay in cases:
                cli = subprocess.run(shell + ["menu.sh", "profile", "measure"], cwd=new,
                                     input=f"{group}\n{node}\n", text=True,
                                     capture_output=True, check=True)
                self.assertEqual(json.loads(cli.stdout), {"delay": delay})
                result, calls = request(new, group, node, 200)
                self.assertEqual(result, {"delay": delay})
                self.assertEqual(len(calls), 3)
                self.assertTrue(calls[1].endswith("/providers/proxies"))
                self.assertIn("/healthcheck?", calls[2])
            result, calls = request(new, "🎮 游戏", "本地", 200)
            self.assertEqual(result, {"delay": 19})
            self.assertIn("/delay?", calls[-1])
            (new / "timeout").touch()
            _, calls = request(new, "🚀 默认", "东京 + 一", 503)
            self.assertEqual(len(calls), 3)
            self.assertIn("/healthcheck?", calls[-1])
            (new / "timeout").unlink()
            for group, node in (("🎮 游戏", "🚀 默认"), ("🚀 默认", "DIRECT"),
                                ("🚀 默认", "香港 & 二"), ("缺失", "本地")):
                _, calls = request(new, group, node, 503)
                self.assertEqual(len(calls), 2)
            for inventory in ({"providers": {"甲": owner, "乙": owner}}, {"wrong": {}},
                              {"providers": {"甲": False}}):
                (new / "providers.json").write_text(json.dumps(inventory))
                _, calls = request(new, "🚀 默认", "东京 + 一", 503)
                self.assertEqual(len(calls), 2)


if __name__ == "__main__":
    unittest.main()

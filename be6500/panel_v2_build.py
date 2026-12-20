"""Opt-in LAN panel trial. Does not change the existing runtime artifacts."""
from calendar import timegm
from pathlib import Path

import subprocess
import permanent_build

import textwrap
import hashlib
import json
import os
import re


def revision():
    root = Path(__file__).resolve().parent
    if "BE6500_COMMIT" in os.environ:
        commit, stamp = os.environ["BE6500_COMMIT"], os.environ["BE6500_EPOCH"]
    else:
        try:
            commit, stamp = subprocess.check_output(
                ["git", "log", "-1", "--format=%H %ct"], cwd=root,
                stderr=subprocess.DEVNULL, text=True).split()
        except (FileNotFoundError, subprocess.CalledProcessError):
            return "local", 0
    if not re.fullmatch("[0-9a-f]{40}", commit) or not stamp.isdecimal():
        raise ValueError("Invalid revision")
    return commit, int(stamp)


COMMIT, EPOCH = revision()
NUMBER = Path(__file__).with_name("VERSION").read_text().strip()
if not re.fullmatch(r"(?:0|[1-9][0-9]{0,2})(?:[.](?:0|[1-9][0-9]{0,2})){2}", NUMBER):
    raise ValueError("Invalid VERSION")
VERSION = NUMBER + "-permanent-preview"
NAME = f"ShellCrash-BE6500Pro-v{VERSION}.tar.gz"
STATIC_WEB = frozenset(("web/index.html", "web/style.css", "web/app.js", "web/icon.png"))


def icon_png(size=180):
    """Pine-green home-screen icon: layered mountains + sun, stdlib only."""
    import struct, zlib
    def px(x, y):
        u, v = x / size, y / size
        # deep green gradient sky
        r, g, b = 18, 61, 46
        r += int(10 * v); g += int(22 * v); b += int(14 * v)
        # sun
        if (u - 0.72) ** 2 + (v - 0.28) ** 2 < 0.012:
            return (232, 197, 120)
        # far ridge
        ridge = 0.62 - 0.28 * abs(u - 0.30) - 0.10 * u
        if v > ridge:
            r, g, b = 34, 96, 68
        # near ridge
        ridge2 = 0.78 - 0.34 * abs(u - 0.68)
        if v > ridge2:
            r, g, b = 13, 46, 34
        # pine silhouette center-left
        cx = 0.36
        if abs(u - cx) < 0.012 and 0.52 < v < 0.86:
            return (8, 32, 23)
        for i, (cy, w) in enumerate(((0.40, 0.055), (0.50, 0.085), (0.61, 0.115))):
            if cy < v < cy + 0.16 and abs(u - cx) < w * (1 - (v - cy) / 0.16):
                return (10, 40, 28)
        return (r, g, b)
    raw = b""
    for y in range(size):
        raw += b"\x00" + b"".join(bytes(px(x, y)) for x in range(size))
    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def static_mtime():
    # uhttpd sends Last-Modified. Older reproducible packs used epoch 0 for
    # the HTML, so an If-Modified-Since-only reload could keep the old page.
    # Timestamp the three files reproducibly, ordered by release version.
    major, minor, patch = map(int, VERSION.split("-", 1)[0].split("."))
    if not all(0 <= v < 1000 for v in (major, minor, patch)):
        raise ValueError("Panel version outside deterministic mtime range")
    return max(EPOCH, timegm((2026, 12, 1, 0, 0, 0)) + major * 1000000 + minor * 1000 + patch)


def tune_runtime(files, src):
    replace = permanent_build.replace
    files["libs/net-tune.sh"] = (src.parent / "net-tune.sh").read_bytes()
    for helper in ("web_save.sh", "web_restore.sh"):
        files["libs/" + helper] = (src / helper).read_bytes()
    bf = files["starts/bfstart.sh"].decode()
    # Managed bundles require a rendered local profile. No legacy conversion or PAC.
    a = bf.index("set_udp_buffer_limit() {")
    b = bf.index("#执行条件任务", a)
    bf = replace(bf, bf[a:b], '# Managed startup uses the local readiness gate.\n')
    # ABI 3 has no slot IDs. direct_select boot already produced a non-empty
    # YAML. Keep preflight, shared-core check and atomic copy unconditional.
    a = bf.index('if [ -n "$direct_slot" ]; then\n')
    b = bf.index('elif echo "$crashcore"', a)
    end = bf.index('#检查下载cnip', b)
    shared = bf[bf.index('\n', a)+1:b]
    bf = replace(bf, bf[a:end], textwrap.dedent(shared))
    files["starts/bfstart.sh"] = bf.encode()
    # The bundle is managed-only. Reloads after commit have neither the old
    # direct/active file nor a pending transaction. Always gate firewall setup.
    gate = 'if [ -f "$CRASHDIR/configs/direct/active" ] || [ -s "$TMPDIR/direct.lock/pending" ]; then\n'
    fw = files["starts/fw_start.sh"].decode()
    a = fw.index(gate)
    b = fw.index('\nfi\n', a)
    files["starts/fw_start.sh"] = replace(fw, fw[a:b+4],
        textwrap.dedent(fw[a+len(gate):b+1])).encode()
    for name in ("starts/singbox_check.sh", "starts/singbox_modify.sh",
                 "starts/singbox_config_check.sh", "menus/providers_singbox.sh",
                 "starts/check_network.sh", "starts/clash_check.sh",
                 "starts/clash_config_check.sh", "starts/clash_modify.sh",
                 "singbox_providers.list"):
        del files[name]
    af = files["starts/afstart.sh"].decode()
    af = replace(af, gate + '    test=direct\nelse\n    . "$CRASHDIR"/libs/start_wait.sh\nfi\n',
                 'test=direct\n')
    # Do not report startup complete before applying the fresh selection plan.
    a = af.index('\t#还原面板配置')
    b = af.index('\t#推送日志', a)
    restore = af[a:b]
    af = replace(af, restore, '')
    af = replace(af, '\tdate +%s', restore + '\tdate +%s')
    marker = 'date +%s >"$TMPDIR"/crash_start_time'
    files["starts/afstart.sh"] = replace(af, marker,
        'sh "$CRASHDIR/libs/net-tune.sh" apply || :\n\t' + marker).encode()
    start = files["start.sh"].decode()
    files["start.sh"] = replace(start, 'stop)\n    logger',
        'stop)\n    sh "$CRASHDIR/libs/net-tune.sh" restore || :\n    logger').encode()


def lean_runtime(files, src):
    replace = permanent_build.replace
    # trial.prepare moves task_cmd.sh even when there are no user tasks.
    keep = {"menus/6_core_config.sh", "menus/task_cmd.sh",
            "lang/chs/task_cmd.lang"}
    for name in list(files):
        if name.startswith(("menus/", "lang/")) and name not in keep:
            del files[name]
    for name in ("libs/sb_endpoints.sh", "libs/sb_inbounds.sh",
                 "starts/check_core.sh", "starts/core_exchange.sh", "libs/check_cpucore.sh",
                 "libs/check_dir_avail.sh", "libs/gen_base64.sh", "libs/get_ecsip.sh",
                 "libs/meta_listeners.sh", "libs/urlencode.sh", "libs/web_get_lite.sh",
                 "dns_direct_domains.list", "servers.list"):
        del files[name]
    files["menu.sh"] = (src / "managed-menu.sh").read_bytes()
    files["libs/managed-launch.sh"] = (src / "managed-launch.sh").read_bytes()
    # Only the old config converter uses this resolver discovery. Direct
    # profiles already specify their own DNS. Keep readiness netstat intact.
    cfg = files["libs/get_config.sh"].decode()
    a = cfg.index('[ -z "$dns_nameserver" ] && {')
    b = cfg.index('[ -z "$dns_fallback" ]', a)
    files["libs/get_config.sh"] = replace(cfg, cfg[a:b], '').encode()
    start = files["start.sh"].decode()
    start = replace(start, "NF && !/start_legacy_wd.sh|运行时每/", "!/start_legacy_wd.sh|运行时每|#SC_BE6500_HEALTH_V1$/")
    anchor = '. "$CRASHDIR"/libs/get_config.sh'
    files["start.sh"] = replace(start, anchor,
        (src / "managed-command.sh").read_text() + anchor).encode()

    cron = files["libs/set_cron.sh"].decode()
    # Delay discovery until a real read/write needs the fallback directory.
    i = cron.index('[ -z "$USER" ]')
    discovery = cron[:i]
    cron = cron[i:]
    for fn in ("cronadd", "cronload"):
        pos = cron.index("\n", cron.index(fn + "() (")) + 1
        cron = cron[:pos] + '    sc_cron_dir\n' + cron[pos:]
    cron = "sc_cron_dir() {\n" + discovery + "}\n" + cron
    marker = '    cronadd "$cron_tmp/new" || exit 1'
    files["libs/set_cron.sh"] = replace(cron, marker,
        '    if [ -z "$cron_saved" ] && cmp -s "$cron_tmp/old" "$cron_tmp/new"; then exit 0; fi\n' + marker).encode()

    bf = files["starts/bfstart.sh"].decode()
    bf = replace(bf, '. "$CRASHDIR"/starts/check_core.sh\n', '')
    bf = replace(bf, '    check_core || exit 1', '    exit 1')
    bf = replace(bf, 'direct_select boot || exit 1\ncp', 'cp')
    # direct_select supplies the YAML path. Load the downloader only for CN IP sets.
    bf = replace(bf, '. "$CRASHDIR"/libs/check_target.sh\n', '')
    helpers = ('. "$CRASHDIR"/libs/web_get_bin.sh\n'
               '. "$CRASHDIR"/libs/compare.sh\n'
               '. "$CRASHDIR"/starts/check_geo.sh\n')
    bf = replace(bf, helpers, '')
    cn = '        . "$CRASHDIR"/starts/check_cnip.sh'
    bf = replace(bf, cn, ''.join('        ' + line for line in helpers.splitlines(True)) + cn)
    files["starts/bfstart.sh"] = bf.encode()
    af = files["starts/afstart.sh"].decode()
    a = af.index('\t#推送日志')
    b = af.index('\t#加载定时任务', a)
    af = replace(af, af[a:b], '\tlogger ShellCrash服务已启动！\n')
    a = af.index('\tCRON_LEGACY=')
    b = af.index('\t#加载条件任务', a)
    # Filter only our own cron line. Keep unrelated comments and blank lines.
    cron_block = replace(af[a:b], 'NF && !seen[$0]++ { print }', r'''# Managed liveness probe
        /#SC_BE6500_HEALTH_V1$/ { next }
        FILENAME=="-" { seen[$0]=1; print; next }
        NF && !seen[$0]++ { print }''')
    cron_block = replace(cron_block, 'END {', r'''END {
            if (ENVIRON["CRON_TASK"] == "health")
                print "*/3 * * * * /bin/sh /data/shellcrash-be6500/permanent.sh health >/dev/null 2>&1 #SC_BE6500_HEALTH_V1"''')
    af = af[:a] + r'''    CRON_TASK=
    if [ -f "$CRASHDIR/.permanent-managed" ] &&
        grep -q '^health_tick()' /data/shellcrash-be6500/permanent.sh; then CRON_TASK=health; fi
    if [ -n "$CRON_TASK" ] || [ "$start_old" = ON ] || [ "$#" -gt 1 ]; then
''' + cron_block + '\tfi\n' + af[b:]
    files["starts/afstart.sh"] = af.encode()
    for name in ("start.sh", "menu.sh", "starts/afstart.sh", "libs/set_cron.sh",
                 "libs/managed-launch.sh"):
        subprocess.run(["sh", "-n"], input=files[name], check=True)


def collect_panel_v2(permanent, source=None):
    src = source or Path(__file__).resolve().parent / "panel-v2"
    files = dict(permanent)
    files["be6500.version"] = (VERSION + "\n").encode()
    files["web/icon.png"] = icon_png()
    for old, new in (
        ("index.html", "web/index.html"),
        ("style.css", "web/style.css"),
        ("app.js", "web/app.js"),
        ("profile", "web/cgi-bin/profile"),
        ("dashboard.lua", "libs/dashboard.lua"),
        ("control.lua", "libs/panel-v2-control.lua"),
        ("core-check.lua", "libs/panel-v2-core-check.lua"),
    ):
        files[new] = (src / old).read_bytes()
    html = files["web/index.html"].decode()
    old = "@PANEL_VERSION@"
    if html.count(old) != 1 or files["web/app.js"].count(old.encode()) != 1:
        raise ValueError("Missing panel version marker")
    files["web/app.js"] = files["web/app.js"].replace(old.encode(), VERSION.encode())
    fingerprints = []
    for asset in ("style.css", "app.js", "icon.png"):
        token = "@" + asset + "@"
        if html.count(token) != 1:
            raise ValueError("Missing asset marker " + asset)
        digest = hashlib.sha256(files["web/" + asset]).hexdigest()[:16]
        html = html.replace(token, digest)
        fingerprints.append(["eq", "REQUEST_URI", f"/{asset}?v={digest}"])

    # SCRIPT_NAME resolves both / and /index.html. Only exact URLs emitted by
    # this build can be cached for a year, never a stale or unknown query.
    rule = ["if", ["eq", "SCRIPT_NAME", "/index.html"],
            ["add-header", "Cache-Control", "no-cache"],
            ["if", ["or", *fingerprints],
             ["add-header", "Cache-Control", "public, max-age=31536000, immutable"]]]
    files["libs/panel-cache.json"] = json.dumps({"request": [rule]}).encode()
    files["panel.sh"] = permanent_build.replace(
        files["panel.sh"], b"-c /dev/null",
        b'-c /dev/null -H "$PWD/libs/panel-cache.json"')
    files["web/index.html"] = html.replace(old, VERSION).replace("@REV@", COMMIT[:10]).encode()
    files["libs/nodes.lua"] = (src / "nodes.lua").read_bytes()
    menu = "menus/6_core_config.sh"
    old = '        groups|select|measure) direct_nodes "$1" ;;'
    new = ('''        overview) permanent_with_lock panel_overview ;;
        info) lua "$CRASHDIR/libs/dashboard.lua" info - "$CRASHDIR" "$(pidof CrashCore)" ;;
        pin|unpin) permanent_with_lock panel_pin "$1" ;;
''' + '        mode|set-mode|core-version|rules|update-rules) permanent_panel_control "$1" ;;\n'
           '        core-check) permanent_core_check ;;\n' + old)
    body = permanent_build.replace(files[menu].decode(), old, new)
    body = permanent_build.replace(body,'echo "已有更新或接管操作。"; exit 1;', 'exit 75;')
    # Controller reads never open profile data. Keep the lifecycle lock and
    # check the live bind, without walking all three slots on each page load.
    body = permanent_build.replace(body, '    permanent_slots bound "$CRASHDIR/configs/direct" || exit 1',
        '''    case "$1:${2:-}" in
        panel_overview:|permanent_panel_control_locked:mode|permanent_panel_control_locked:core-version|permanent_panel_control_locked:rules)
            [ "$CRASHDIR/configs/direct" -ef /data/userdisk/shellcrash-be6500/state/local9 ] || exit 1 ;;
        *) permanent_slots bound "$CRASHDIR/configs/direct" || exit 1 ;;
    esac''')
    # Discard legacy URL/rollback paths from the managed build only.
    body = body[:body.index('direct_select() {')] + (src / "local.sh").read_text() + "\n" + body[body.index("direct_start() {"):]
    body = body[:body.index("direct_apply() {")] + body[body.index("direct_command() ("):]
    body = body[:body.index("        rollback) direct_apply")] + """        config-info|download-config|subscription|update-subscription)
            permanent_with_lock profile_read "$1" ;;
        *) exit 2 ;;
    esac
)
set_core_config() { echo '请使用家庭网络面板管理本地配置。'; }
""" + body[body.index("direct_nodes() {"):]
    files["be6500-permanent.abi"] = b"3\n"
    files["libs/local.lua"] = (src / "local.lua").read_bytes()
    # nodes.lua emits one escaped path and one compact JSON line.
    body = permanent_build.replace(body, r"""            path=$(printf '%s\n' "$pair" | head -n 1)
            body=$(printf '%s\n' "$pair" | tail -n 1)""", """            lf='
'
            path=${pair%%"$lf"*}
            body=${pair#*"$lf"}
            [ -n "$path" ] && [ "$body" != "$pair" ] && [ -n "$body" ] || exit 1""")
    # Only the panel-v2 bundle needs the combined provider inventory.
    start = body.index("    query_nodes() {")
    end = body.index('    case "$op" in', start)
    body = permanent_build.replace(body, body[start:end], (src / "query-nodes.sh").read_text())
    start = body.index("        measure)\n", start)
    end = body.index("        *) exit 1 ;;", start)
    body = permanent_build.replace(body, body[start:end], '        measure) measure_node ;;\n')
    body = permanent_build.replace(body, "    query_nodes() {", (src / "measure.sh").read_text() + "    query_nodes() {")
    body = permanent_build.replace(body, 'direct_ready && return 0',
        'if direct_ready; then panel_restore_pins || :; return 0; else status=$?; fi')
    body = permanent_build.replace(body, '        status=$?\n        now=$(direct_now)', '        now=$(direct_now)')
    body = permanent_build.replace(body, '            pair=$(query_nodes select)', r'''            panel_pins || exit 1
            if [ "$pin_file" != - ]; then
                printf '%s\n' "$group" | panel_lua allow || exit 1
            fi
            pair=$(query_nodes select)''')
    body += "\n" + (src / "dashboard.sh").read_text()
    control = permanent_build.replace((src / "control.sh").read_text(), '            body=$(printf', '''            if [ "$desired" != rule ]; then
                panel_pins || exit 1
                [ "$pin_file" = - ] || panel_lua mode || exit 1
            fi
            body=$(printf''')
    files[menu] = (body + "\n" + control
                   + "\n" + (src / "core-check.sh").read_text()).encode()
    tune_runtime(files, src)
    lean_runtime(files, src.parent)
    bf = files["starts/bfstart.sh"].decode()
    files["starts/bfstart.sh"] = permanent_build.replace(bf,
        'direct_select boot || exit 1', 'umask 077\ndirect_select boot || exit 1\nsc_generated_config=$core_config\ntrap \'rm -f "$sc_generated_config"\' EXIT').encode()
    return files

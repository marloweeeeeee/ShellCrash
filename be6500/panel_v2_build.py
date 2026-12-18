"""Opt-in LAN panel trial. Does not change the existing runtime artifacts."""
from calendar import timegm
from pathlib import Path

import permanent_build

VERSION = "0.4.12-permanent-preview"
NAME = f"ShellCrash-BE6500Pro-v{VERSION}.tar.gz"
STATIC_WEB = frozenset(("web/index.html", "web/style.css", "web/app.js"))


def static_mtime():
    # uhttpd sends Last-Modified. Older reproducible packs used epoch 0 for
    # the HTML, so an If-Modified-Since-only reload could keep the old page.
    # Timestamp the three files reproducibly, ordered by release version.
    major, minor, patch = map(int, VERSION.split("-", 1)[0].split("."))
    if not all(0 <= v < 1000 for v in (major, minor, patch)):
        raise ValueError("Panel version outside deterministic mtime range")
    return timegm((2026, 12, 1, 0, 0, 0)) + major * 1000000 + minor * 1000 + patch


def tune_runtime(files, src):
    replace = permanent_build.replace
    files["libs/net-tune.sh"] = (src.parent / "net-tune.sh").read_bytes()
    for helper in ("web_save.sh", "web_restore.sh"):
        files["libs/" + helper] = (src / helper).read_bytes()
    bf = files["starts/bfstart.sh"].decode()
    # Managed bundles require a direct slot. No legacy conversion or PAC.
    a = bf.index("set_udp_buffer_limit() {")
    b = bf.index("#执行条件任务", a)
    bf = replace(bf, bf[a:b], '# Managed startup uses the local readiness gate.\n')
    a = bf.index('elif echo "$crashcore"')
    b = bf.index('#检查下载cnip', a)
    bf = replace(bf, bf[a:b], 'else\n    exit 1\nfi\n')
    files["starts/bfstart.sh"] = bf.encode()
    for name in ("starts/singbox_check.sh", "starts/singbox_modify.sh",
                 "starts/singbox_config_check.sh", "menus/providers_singbox.sh",
                 "starts/check_network.sh", "starts/clash_check.sh",
                 "starts/clash_config_check.sh", "starts/clash_modify.sh",
                 "singbox_providers.list"):
        del files[name]
    af = files["starts/afstart.sh"].decode()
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


def collect_panel_v2(permanent, source=None):
    src = source or Path(__file__).resolve().parent / "panel-v2"
    files = dict(permanent)
    files["be6500.version"] = (VERSION + "\n").encode()
    for old, new in (
        ("index.html", "web/index.html"),
        ("style.css", "web/style.css"),
        ("app.js", "web/app.js"),
        ("profile", "web/cgi-bin/profile"),
        ("control.lua", "libs/panel-v2-control.lua"),
        ("core-check.lua", "libs/panel-v2-core-check.lua"),
    ):
        files[new] = (src / old).read_bytes()
    html = files["web/index.html"].decode()
    old = "@PANEL_VERSION@"
    if html.count(old) != 3:
        raise ValueError("Expected the panel version marker and two versioned asset URLs")
    files["web/index.html"] = html.replace(old, VERSION).encode()
    files["libs/nodes.lua"] = (src / "nodes.lua").read_bytes()
    menu = "menus/6_core_config.sh"
    old = '        groups|select|measure) direct_nodes "$1" ;;'
    new = ('        mode|set-mode|core-version|rules|update-rules) permanent_panel_control "$1" ;;\n'
           '        core-check) permanent_core_check ;;\n' + old)
    body = permanent_build.replace(files[menu].decode(), old, new)
    # Only the panel-v2 bundle needs the combined provider inventory.
    start = body.index("    query_nodes() {")
    end = body.index('    case "$op" in', start)
    body = permanent_build.replace(body, body[start:end], (src / "query-nodes.sh").read_text())
    start = body.index("        measure)\n", start)
    end = body.index("        *) exit 1 ;;", start)
    body = permanent_build.replace(body, body[start:end], '        measure) measure_node ;;\n')
    body = permanent_build.replace(body, "    query_nodes() {", (src / "measure.sh").read_text() + "    query_nodes() {")
    # Identical, active and healthy: avoid spawning a second Mihomo to
    # revalidate bytes already in use. Any discrepancy takes the full path.
    marker = '    [ -s "$file_tmp" ] && "$core" -t'
    body = permanent_build.replace(body, marker, '''    if [ "$2" != rollback ] && [ -n "$direct_slot" ] &&
        [ -s "$TMPDIR/crash_start_time" ] && [ ! -e "$CRASHDIR/.start_error" ] &&
        cmp -s "$file_tmp" "$core_config" && cmp -s "$file_tmp" "$TMPDIR/config.yaml" &&
        [ "$(cat "$direct_root/$direct_slot/url")" = "$url" ] &&
        direct_preflight "$file_tmp" && direct_ready; then
        echo "配置未变。"
        exit 0
    fi
''' + marker)
    files[menu] = (body + "\n" + (src / "control.sh").read_text()
                   + "\n" + (src / "core-check.sh").read_text()).encode()
    tune_runtime(files, src)
    return files

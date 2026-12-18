"""Opt-in LAN panel trial. Does not change the existing runtime artifacts."""
from calendar import timegm
from pathlib import Path

import permanent_build

VERSION = "0.4.10-permanent-preview"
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
    files[menu] = (body + "\n" + (src / "control.sh").read_text()
                   + "\n" + (src / "core-check.sh").read_text()).encode()
    return files

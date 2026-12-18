"""Opt-in LAN panel trial. Does not change the existing runtime artifacts."""
from pathlib import Path

import permanent_build

VERSION = "0.4.6-permanent-preview"
NAME = f"ShellCrash-BE6500Pro-v{VERSION}.tar.gz"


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
    ):
        files[new] = (src / old).read_bytes()
    menu = "menus/6_core_config.sh"
    old = '        groups|select|measure) direct_nodes "$1" ;;'
    new = '        mode|set-mode|core-version) permanent_panel_control "$1" ;;\n' + old
    body = permanent_build.replace(files[menu].decode(), old, new)
    files[menu] = (body + "\n" + (src / "control.sh").read_text()).encode()
    return files

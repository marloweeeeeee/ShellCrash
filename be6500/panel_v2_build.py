"""Opt-in LAN panel trial. Does not change the existing runtime artifacts."""
from calendar import timegm
from pathlib import Path

import permanent_build

VERSION = "0.4.9-permanent-preview"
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


def typed_nodes(body):
    # The core's /proxies lookup includes provider members as well as groups.
    # Keep the choices wire format backwards compatible; expose only kinds,
    # never the raw proxy object or a controller credential.
    for old, new in (
        ('    for name,p in pairs(data.providers) do',
         '    if type(data.providers) ~= "table" then os.exit(1) end\n'
         '    for name,p in pairs(data.providers) do\n'
         '        if type(p) ~= "table" or type(p.vehicleType) ~= "string" then os.exit(1) end'),
        ('                    owner = name\n                    break', '                    owner = name'),
        ('    if not owner then os.exit(1) end',
         '    if not owner then print("inline"); return end'),
        ('local proxies = data.proxies', '''local proxies = data.proxies
local group_type = {selector=true, urltest=true, fallback=true, loadbalance=true, relay=true}
local action_type = {direct=true, reject=true, rejectdrop=true, compatible=true, pass=true, dns=true}
local function kind(name)
    local p = proxies[name]
    if type(p) ~= "table" or type(p.type) ~= "string" or p.type == "" then return "unknown" end
    local t = p.type:lower()
    if type(p.all) == "table" or group_type[t] then return "group" end
    if action_type[t] then return "action" end
    return "node"
end'''),
        ('local choices = {}', 'local choices, kinds = {}, {}'),
        ('                choices[#choices+1] = v', '                choices[#choices+1] = v\n                kinds[v] = kind(v)'),
        ('                    elseif op == "measure" then\n                        print(escape(v))',
         '                    elseif op == "measure" then\n                        if kinds[v] ~= "node" then os.exit(1) end\n                        print(escape(v))'),
        ('{name=name,now=p.now,choices=choices}', '{name=name,now=p.now,choices=choices,kinds=kinds}'),
    ):
        body = permanent_build.replace(body, old, new)
    return body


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
    files["libs/nodes.lua"] = typed_nodes(files["libs/nodes.lua"].decode()).encode()
    menu = "menus/6_core_config.sh"
    old = '        groups|select|measure) direct_nodes "$1" ;;'
    new = ('        mode|set-mode|core-version|rules|update-rules) permanent_panel_control "$1" ;;\n'
           '        core-check) permanent_core_check ;;\n' + old)
    body = permanent_build.replace(files[menu].decode(), old, new)
    # Prefer a uniquely identified provider member. Some cores return a
    # non-404 error on the generic delay route, so 404 fallback is too late.
    # Inline proxies still use the generic route. Malformed responses and
    # duplicate provider ownership must not turn into an inline probe.
    body = permanent_build.replace(body, """            probe "proxies/$path/delay"
            if [ "$status" = 404 ]; then
                path=$({ printf '%s\\n%s\\n' "$group" "$node"; direct_api providers/proxies; } |
                    lua "$CRASHDIR/libs/nodes.lua" provider) || exit 1
                probe "providers/proxies/$path/healthcheck"
            fi""", """            provider_path=$({ printf '%s\\n%s\\n' "$group" "$node"; direct_api providers/proxies; } |
                lua "$CRASHDIR/libs/nodes.lua" provider) || exit 1
            case "$provider_path" in
                */*) probe "providers/proxies/$provider_path/healthcheck" ;;
                inline) probe "proxies/$path/delay" ;;
                *) exit 1 ;;
            esac""")
    files[menu] = (body + "\n" + (src / "control.sh").read_text()
                   + "\n" + (src / "core-check.sh").read_text()).encode()
    return files

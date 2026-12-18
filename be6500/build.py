"""BE6500 Pro v0.1 preview. Run python3 be6500/build.py on Linux, not the router.
Produces an offline test archive in dist/. The trial installer is separate. No core or user settings.
Rebuild twice and compare checksums before promoting a release.
"""
import gzip
import os
import shlex
import hashlib
import io
from pathlib import Path
import re
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / 'scripts'
OUT = ROOT / 'dist'
NAME = 'ShellCrash-BE6500Pro-v0.4.3-preview.tar.gz'
ASSETS = ('cn_ip.txt', 'cn_ipv6.txt', 'clash_providers.list', 'singbox_providers.list')
PUBLIC = 'dns_direct_domains.list fake_ip_filter.list servers.list servers_chs.list task_chs.list'
SCRIPTS = """
init.sh
libs/check_autostart.sh
libs/check_cmd.sh
libs/check_cpucore.sh
libs/check_dir_avail.sh
libs/check_target.sh
libs/compare.sh
libs/core_tools.sh
libs/gen_base64.sh
libs/get_config.sh
libs/get_ecsip.sh
libs/i18n.sh
libs/logger.sh
libs/meta_listeners.sh
libs/sb_endpoints.sh
libs/sb_inbounds.sh
libs/set_config.sh
libs/set_cron.sh
libs/set_profile.sh
libs/set_proxy.sh
libs/start_wait.sh
libs/urlencode.sh
libs/web_get.sh
libs/web_get_bin.sh
libs/web_get_curlbar.sh
libs/web_get_lite.sh
libs/web_json.sh
libs/web_restore.sh
libs/web_save.sh
menu.sh
menus/1_start.sh
menus/2_settings.sh
menus/4_setboot.sh
menus/5_task.sh
menus/6_core_config.sh
menus/7_gateway.sh
menus/8_tools.sh
menus/9_upgrade.sh
menus/check_port.sh
menus/common.sh
menus/dns.sh
menus/fw_filter.sh
menus/override.sh
menus/providers_clash.sh
menus/providers_singbox.sh
menus/running_status.sh
menus/set_crashdir.sh
menus/task_cmd.sh
menus/tui_layout.sh
menus/tui_lite.sh
menus/uninstall.sh
menus/userguide.sh
start.sh
starts/afstart.sh
starts/bfstart.sh
starts/check_cnip.sh
starts/check_core.sh
starts/check_geo.sh
starts/check_network.sh
starts/clash_check.sh
starts/clash_config_check.sh
starts/clash_modify.sh
starts/core_exchange.sh
starts/fw_getlanip.sh
starts/fw_iptables.sh
starts/fw_ipv6_watch.sh
starts/fw_nftables.sh
starts/fw_start.sh
starts/fw_stop.sh
starts/general_init.sh
starts/singbox_check.sh
starts/singbox_config_check.sh
starts/singbox_modify.sh
starts/snapshot_init.sh
starts/start_error.sh
starts/start_legacy.sh
starts/start_legacy_wd.sh
starts/shellcrash.procd
""".split()


def replace_once(data, pattern, value):
    matches = list(re.finditer(pattern, data, re.M | re.S))
    if len(matches) != 1:
        raise ValueError('Review upstream change: ' + pattern)
    m = matches[0]
    return data[:m.start()] + value + data[m.end():]


# Keep upstream source intact. Each edit must match exactly once.
CUTS = {
    'menus/9_upgrade.sh': [
        r'^            "2\) Singbox-reF1nd".*?^            "4\) Clash"[^\n]*\n',
        r'^        2\)\n            crashcore=singboxr\n            ;;\n        3\)\n            crashcore=singbox\n            ;;\n        4\)\n            crashcore=clash\n            ;;\n',
        r'^            "3\) [^\n]*SagerNet/sing-box[^\n]*\n',
        r'^            "5\) [^\n]*DustinWin/sing-boxr[^\n]*\n',
        r'^        3\)\n            project=SagerNet/sing-box\n.*?^            ;;\n',
        r'^        5\)\n            project=DustinWin/proxy-tools\n            api_tag=sing-box\n.*?^            ;;\n',
        r'^        content_line "[^\n]*UPG_CORE_V2_PREFIX.*?^            sub_content_line "\$UPG_CORE_V4_DOC"\n        }\n',
        r'^        2\)\n            crashcore=singboxr\n            custcorelink=.*?^        4\)\n            crashcore=clash\n.*?^            ;;\n',
    ],
    'libs/set_cron.sh': [r'CRON_BOT (?=CRON_LEGACY)'],
    'init.sh': [r' menus/bot_tg\.sh(?=; do)', r' ShellDDNS\.sh(?=; do)'],
    'menu.sh': [r'^ +\[ "\$bot_tg_service"[^\n]+bot_tg_stop\n'],
    'start.sh': [r'^    #停止tg_bot\n[^\n]+bot_tg_stop\n'],
    'menus/1_start.sh': [r'^            # 启动 TG 机器人\n[^\n]+bot_tg_service[^\n]+\n[^\n]+bot_tg_start\n            fi\n'],
    'menus/7_gateway.sh': [
        r'^ +content_line "2\) \$GW_MENU_TG_BOT[^\n]*\n +content_line "3\) \$GW_MENU_DDNS"\n',
        r'^        2\)\n            set_bot_tg\n            ;;\n        3\)\n[^\n]+ddns_menu\n            ;;\n',
        r'^# tg_BOT相关\nset_bot_tg_config\(\).*?(?=^# 自定义入站\nset_vmess)',
    ],
    'menus/8_tools.sh': [
        r'^        7\)\n            line_break\n            separator_line "="\n[^\n]*ShellDDNS\.sh.*?(?=^        8\)\n)',
        r'^ +\[ -n "\$push_TG" \] && stat_TG[^\n]*\n',
        r'(?<=comp_box )"[^\n]*TOOLS_LOG_TG_PREFIX[^\n]*\n +(?="[$]\{TOOLS_LOG_DEER_PREFIX)',
        r'^        1\)\n            if \[ -n "\$push_TG" \]; then.*?^                chose_bot\n            fi\n            ;;\n',
    ],
    'libs/logger.sh': [r'^        \[ -n "\$push_TG" \] && \{\n.*?^        \}\n'],
    'starts/afstart.sh': [
        r'CRON_BOT="\$bot_tg_service" ',
        r'^\t\t\tif \(ENVIRON\["CRON_BOT"\] == "ON"\) \{\n.*?^\t\t\t\}\n',
    ],
    'starts/start_legacy_wd.sh': [
        r'^else\n    \[ -f [^\n]*start_legacy\.sh[^\n]*\n    killall bot_tg\.sh[^\n]*\n    start_legacy [^\n]+\n',
    ],
}


def adapt(path, data):
    if path == 'menus/6_core_config.sh':
        return '\n'.join((ROOT / 'be6500' / f).read_text(encoding='utf8')
                         for f in ('guard.sh', 'direct.sh'))
    if path == 'starts/afstart.sh':
        # Direct profiles use the bounded firewall gate, not two serial waits.
        data = replace_once(data, r'^\. "\$CRASHDIR"/libs/start_wait\.sh$', """if [ -f "$CRASHDIR/configs/direct/active" ] || [ -s "$TMPDIR/direct.lock/pending" ]; then
    test=direct
else
    . "$CRASHDIR"/libs/start_wait.sh
fi""")
    if path == 'starts/fw_start.sh':
        data = replace_once(data, r'^#停止旧的IPv6前缀监听', '''# Gate every firewall rebuild, including reloads outside afstart.
if [ -f "$CRASHDIR/configs/direct/active" ] || [ -s "$TMPDIR/direct.lock/pending" ]; then
    . "$CRASHDIR/menus/6_core_config.sh" || exit 1
    if ! direct_wait; then
        echo "DNS、代理端口或资源检查失败，取消防火墙接管。" >&2
        touch "$CRASHDIR/.start_error"
        exit 1
    fi
fi
#停止旧的IPv6前缀监听''')
    if path == 'menu.sh':
        data = replace_once(data, r'^# 加载执行目录，失败则初始化$', """if [ "$1" = profile ]; then
    shift
    [ -s "$CFG_PATH" ] || { echo "ShellCrash 尚未初始化" >&2; exit 1; }
    . "$CRASHDIR/libs/get_config.sh" || :
    . "$CRASHDIR/menus/6_core_config.sh" || exit 1
    direct_command "$1"
    exit $?
fi
# 加载执行目录，失败则初始化""")
        data = replace_once(data, r'^    # 检查/tmp配置文件.*?(?=^    top_box "[^\n]*MENU_WELCOME)', '')
        data = replace_once(data, r'\$MENU_MAIN_6\b', '从链接应用 Mihomo 配置')
    if path == 'menus/1_start.sh':
        data = replace_once(data, r'^    if \[ ! -s "\$core_config" .*?(?=^        "\$CRASHDIR/start.sh" start)', '''    . "$CRASHDIR/menus/6_core_config.sh" || return 1
    direct_select "" || return 1
    if [ -s "$core_config" ]; then
''')
    if path == 'menus/task_cmd.sh':
        data = replace_once(data, r'^update_config\(\) .*?(?=^case "\$1" in)', '''update_config() {
    . "$CRASHDIR/menus/6_core_config.sh" && direct_apply ""
}
# Keep the old task ID callable, without using the conversion path.
hotupdate() { update_config; }

''')
    if path == 'starts/bfstart.sh':
        data = replace_once(data, r'^#检查dashboard文件.*?^catpac +#[^\n]+$', '# Standalone panel; no dashboard or PAC writes')
        data = replace_once(data, r'^#检查内核配置文件.*?(?=^# Standalone panel)', '''. "$CRASHDIR/menus/6_core_config.sh" || exit 1
direct_select boot || exit 1
[ -s "$core_config" ] || { echo "请先从菜单 6 导入完整配置"; exit 1; }
''')
        data = replace_once(data, r'^if echo "\$crashcore" \| grep -q .singbox.; then$', '''if [ -n "$direct_slot" ]; then
    [ "$crashcore" = meta ] || exit 1
    direct_preflight "$core_config" || exit 1
    if [ -f "$CRASHDIR/.trial" ]; then
        # Never chmod or redownload a shared core.
        [ -x "$BINDIR/CrashCore.raw" ] && ln -sf "$BINDIR/CrashCore.raw" "$TMPDIR/CrashCore" || exit 1
    else
        check_core || exit 1
    fi
    direct_select boot || exit 1
    cp "$core_config" "$TMPDIR/direct.yaml.$$" &&
        mv -f "$TMPDIR/direct.yaml.$$" "$TMPDIR/config.yaml" || exit 1
elif echo "$crashcore" | grep -q 'singbox'; then''')
    for pattern in CUTS.get(path, ()):
        data = replace_once(data, pattern, '')
    if path == 'starts/start_legacy_wd.sh':
        data = '[ "$1" = shellcrash ] || exit 0\n' + data
    if re.search(r'bot_tg|push_TG|ShellDDNS|menus/ddns\.sh|CRON_BOT', data):
        raise ValueError('Unexpected optional service reference in ' + path)

    if path == 'libs/i18n.sh':
        data = replace_once(data, r'^    i18n=\$\(cat [^\n]+', '    i18n=chs')
    elif path == 'menus/userguide.sh':
        data = replace_once(data, r'^select_lang\(\) \{.*?(?=^\s*load_lang menu)',
                            'select_lang() {\n    echo chs >"$CRASHDIR"/configs/i18n.cfg\n')
    elif path == 'menus/2_settings.sh':
        data = replace_once(data, r'^ +"b\) [^\n]*SET_MENU_LANG[^\n]*\n', '')
        data = replace_once(data, r'^        b\)\n +comp_box "1\) 简体中文".*?(?=^        c\)$)', '')
    return data


def collect():
    files = {'version': (ROOT / 'version').read_bytes()}
    files['be6500.version'] = b'0.4.3-preview\n'
    files['libs/nodes.lua'] = (ROOT / 'be6500/nodes.lua').read_bytes()
    files['libs/provider_check.lua'] = (ROOT / 'be6500/provider_check.lua').read_bytes()
    for name in ('panel.sh', 'web/cgi-bin/profile', 'web/index.html', 'web/style.css', 'web/app.js'):
        files[name] = (ROOT / 'be6500' / name).read_bytes()
        if name in ('panel.sh','web/cgi-bin/profile'):
            subprocess.run(shlex.split(os.getenv("TEST_SHELL", "sh")) + ["-n"], input=files[name], check=True)
    for path in SCRIPTS:
        data = adapt(path, (SRC / path).read_text(encoding='utf8')).encode()
        subprocess.run(shlex.split(os.getenv("TEST_SHELL", "sh")) + ["-n"], input=data, check=True)
        files[path] = data
    for path in sorted((SRC / 'lang/chs').glob('*.lang')):
        if path.stem in ("bot_tg", "ddns"):
            continue
        files[path.relative_to(SRC).as_posix()] = path.read_bytes()
    for path in PUBLIC.split():
        files[path] = (ROOT / 'public' / path).read_bytes()
        if path == 'task_chs.list':
            tasks = files[path].decode()
            tasks = replace_once(tasks, r'^104#[^\n]*', '104#$CRASHDIR/task/task.sh update_config#更新云端完整配置')
            files[path] = replace_once(tasks, r'^105#[^\n]*\n', '').encode()
    # Only four data files are imported. Never extract or run bundled scripts.
    with tarfile.open(ROOT / 'ShellCrash.tar.gz', 'r:gz') as archive:
        for path in ASSETS:
            member = archive.getmember(path)
            if not member.isfile() or member.size > 2**20:
                raise ValueError(path)
            files[path] = archive.extractfile(member).read()
    if 'lang/chs/menu.lang' not in files or not all(files.values()):
        raise ValueError('Missing resources')
    return files


def build(permanent=False, panel_v2=False):
    files = collect()
    name = NAME
    if permanent or panel_v2:
        import permanent_build
        files = permanent_build.collect_permanent(files)
        name = permanent_build.NAME
        if panel_v2:
            import panel_v2_build
            files = panel_v2_build.collect_panel_v2(files)
            name = panel_v2_build.NAME
        for path in ('menus/6_core_config.sh', 'web/cgi-bin/profile'):
            subprocess.run(shlex.split(os.getenv("TEST_SHELL", "sh")) + ["-n"],
                           input=files[path], check=True)
    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode='wb', mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode='w') as archive:
            for path, data in sorted(files.items()):
                item = tarfile.TarInfo(path)
                item.size = len(data)
                item.mode = 0o755 if path in SCRIPTS or path in ("panel.sh","web/cgi-bin/profile") else 0o644
                if panel_v2 and path in panel_v2_build.STATIC_WEB:
                    item.mtime = panel_v2_build.static_mtime()
                archive.addfile(item, io.BytesIO(data))
    payload = buf.getvalue()
    with tarfile.open(fileobj=io.BytesIO(payload), mode='r:gz') as check:
        if sorted(files) != check.getnames() or any(
                check.extractfile(p).read() != data for p, data in files.items()):
            raise ValueError('Archive verification failed')
    OUT.mkdir(exist_ok=True)
    (OUT / name).write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()
    (OUT / (name + '.sha256')).write_text(digest + '  ' + name + '\n')
    if not permanent and not panel_v2:
        installer = (ROOT / 'be6500/trial.sh').read_text().replace('@ARCHIVE_SHA256@', digest)
        subprocess.run(shlex.split(os.getenv("TEST_SHELL", "sh")) + ["-n"], input=installer.encode(), check=True)
        (OUT / 'trial.sh').write_text(installer)
    print(name, len(files), 'files,', len(payload), 'bytes', digest)


if __name__ == '__main__':
    from argparse import ArgumentParser
    parser = ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--permanent', action='store_true',
                      help='build the existing permanent runtime')
    mode.add_argument('--panel-v2', action='store_true',
                      help='build the opt-in permanent runtime with the new LAN panel')
    args = parser.parse_args()
    build(permanent=args.permanent, panel_v2=args.panel_v2)

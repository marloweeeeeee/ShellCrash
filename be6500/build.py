"""BE6500 Pro v0.1 preview. Run python3 be6500/build.py on Linux, not the router.
Produces an offline test archive in dist/. No installer, core or user settings.
Rebuild twice and compare checksums before promoting a release.
"""
import gzip
import hashlib
import io
from pathlib import Path
import re
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / 'scripts'
OUT = ROOT / 'dist'
NAME = 'ShellCrash-BE6500Pro-v0.1-preview.tar.gz'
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
menus/bot_tg.sh
menus/bot_tg_bind.sh
menus/bot_tg_service.sh
menus/check_port.sh
menus/common.sh
menus/ddns.sh
menus/dns.sh
menus/fw_filter.sh
menus/override.sh
menus/providers.sh
menus/providers_clash.sh
menus/providers_singbox.sh
menus/running_status.sh
menus/set_crashdir.sh
menus/subconverter.sh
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
starts/core_config.sh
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


def adapt(path, data):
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
    for path in SCRIPTS:
        data = adapt(path, (SRC / path).read_text(encoding='utf8')).encode()
        subprocess.run(['sh', '-n'], input=data, check=True)
        files[path] = data
    for path in sorted((SRC / 'lang/chs').glob('*.lang')):
        files[path.relative_to(SRC).as_posix()] = path.read_bytes()
    for path in PUBLIC.split():
        files[path] = (ROOT / 'public' / path).read_bytes()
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


def build():
    files = collect()
    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode='wb', mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode='w') as archive:
            for path, data in sorted(files.items()):
                item = tarfile.TarInfo(path)
                item.size = len(data)
                item.mode = 0o755 if path in SCRIPTS else 0o644
                archive.addfile(item, io.BytesIO(data))
    payload = buf.getvalue()
    with tarfile.open(fileobj=io.BytesIO(payload), mode='r:gz') as check:
        if sorted(files) != check.getnames() or any(
                check.extractfile(p).read() != data for p, data in files.items()):
            raise ValueError('Archive verification failed')
    OUT.mkdir(exist_ok=True)
    (OUT / NAME).write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()
    (OUT / (NAME + '.sha256')).write_text(digest + '  ' + NAME + '\n')
    print(NAME, len(files), 'files,', len(payload), 'bytes', digest)


if __name__ == '__main__':
    build()

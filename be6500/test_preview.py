"""Run python3 be6500/test_preview.py from a checkout. No network or root required."""
import subprocess
import tempfile
import unittest
from pathlib import Path

import build


class Preview(unittest.TestCase):
    def test_direct_boot(self):
        boot = self.files['starts/bfstart.sh'].decode()
        block = boot[boot.index('if [ -n "$direct_slot" ]; then'):].split('elif echo')[0]
        self.assertIn('direct_apply ""', self.files['menus/task_cmd.sh'].decode())
        self.assertNotIn('menus/subconverter.sh', self.files)
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            slot = root/'configs/direct/a'
            slot.mkdir(parents=True)
            (slot.parent/'active').write_text('a\n')
            (slot/'config.yaml').write_text('# unchanged\nport: 1234\n')
            (root/'direct.sh').write_bytes(self.files['menus/6_core_config.sh'])
            script = '''CRASHDIR=$PWD TMPDIR=$PWD crashcore=meta
. ./direct.sh
check_core() { core_config=legacy; }
direct_select || exit 1
''' + block + 'else exit 1; fi'
            subprocess.run(['sh', '-c', script], cwd=d, check=True)
            self.assertEqual((root/'config.yaml').read_bytes(), (slot/'config.yaml').read_bytes())

    def test_direct(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / 'configs').mkdir()
            (root / 'direct.sh').write_bytes(self.files['menus/6_core_config.sh'])
            for name, body in {
                'CrashCore.raw': 'test "$1" = -t && grep -q "^port:" "$5"',
                'start.sh': 'echo "$1" >> events; [ "$1" = start ] || exit 0; '
                            'if [ -f fail ]; then rm fail; exit 1; fi; echo ok >crash_start_time'
            }.items():
                (root / name).write_text('#!/bin/sh\n' + body + '\n')
                (root / name).chmod(0o700)
            script = r'''
CRASHDIR=$PWD TMPDIR=$PWD BINDIR=$PWD crashcore=meta
pidof() { return 0; }
curl() {
    cat > request
    while [ "$1" != -o ]; do shift; done
    command cp candidate "$2"
}
cp() { [ ! -e full ] && command cp "$@"; }
. ./direct.sh
set_core_config
'''
            def run(url='', success=True):
                r = subprocess.run(['sh', '-c', script], cwd=d, text=True,
                                   input=url+'\n', capture_output=True, timeout=4)
                self.assertEqual(r.returncode == 0, success, r.stdout+r.stderr)
                self.assertNotIn('token=private', r.stdout+r.stderr)
                self.assertFalse((root/'direct.lock').exists())

            url = 'https://example.org/a?token=private&b=1'
            active = root/'configs/direct/active'
            candidate = root/'candidate'
            run('http://example.org', False)
            run(url, False)
            candidate.write_text('port: 1234\n# preserve this\n')
            run(url)
            self.assertEqual((active.parent/'a/config.yaml').read_bytes(), candidate.read_bytes())
            self.assertEqual((active.parent/'a/url').stat().st_mode & 0o777, 0o600)
            run()
            self.assertIn(url, (root/'request').read_text())
            for invalid in ('', 'broken'):
                candidate.write_text(invalid)
                run('', False)
            candidate.write_text('port: 4321\n')
            (root/'full').touch()
            run('', False)
            (root/'full').unlink()
            self.assertEqual((root/'events').read_text(), 'start\n')
            (root/'fail').touch()
            run('', False)
            self.assertEqual(active.read_text(), 'a\n')
            self.assertEqual((root/'events').read_text(), 'start\nstart\nstop\nstart\n')
            run()
            self.assertEqual(active.read_text(), 'b\n')
            self.assertEqual((active.parent/'b/config.yaml').read_bytes(), candidate.read_bytes())

    @classmethod
    def setUpClass(cls):
        cls.files = build.collect()

    def test_profile(self):
        for path in ('menus/bot_tg.sh', 'menus/ddns.sh', 'lang/en/menu.lang'):
            self.assertNotIn(path, self.files)
        self.assertNotIn(b'crashcore=singbox', self.files['menus/9_upgrade.sh'])
        for path in ('starts/snapshot_init.sh', 'starts/fw_iptables.sh',
                     'starts/shellcrash.procd', 'starts/clash_modify.sh'):
            self.assertEqual(self.files[path], (build.SRC / path).read_bytes())
        self.assertIn(b'CRON_LEGACY', self.files['starts/afstart.sh'])
        self.assertIn(b'set_vmess()', self.files['menus/7_gateway.sh'])

    def test_upstream_task(self):
        for case in ('new', 'same', 'first', 'download', 'empty', 'copy', 'backup', 'rename'):
            with self.subTest(case=case), tempfile.TemporaryDirectory() as d:
                root = Path(d)
                for sub in ('libs', 'starts', 'configs', 'yamls'):
                    (root / sub).mkdir()
                for lib in ('get_config', 'check_cmd', 'set_config', 'web_get_bin',
                            'logger', 'i18n', 'urlencode'):
                    (root / 'libs' / (lib + '.sh')).touch()
                for name in ('libs/check_target.sh', 'libs/compare.sh', 'starts/core_config.sh',
                             'starts/clash_config_check.sh'):
                    (root / name).write_bytes((build.SRC / name).read_bytes())
                (root / 'configs/servers_chs.list').touch()
                (root / 'start.sh').write_text('#!/bin/sh\necho "$1" >> restarted\n')
                (root / 'start.sh').chmod(0o700)
                old = 'proxy-providers:\n  old: {}\n'
                new = 'proxy-providers:\n  new: {}\n'
                live = root / 'yamls/config.yaml'
                if case != 'first':
                    live.write_text(old)
                (root / 'candidate').write_text(old if case == 'same' else new)
                (root / 'task.sh').write_bytes((build.SRC / 'menus/task_cmd.sh').read_bytes())
                script = r'''
CRASHDIR=$PWD TMPDIR=$PWD Https=mock i18n=chs crashcore=meta
load_lang() { :; }
gen_ua() { :; }
logger() { :; }
ckcmd() { command -v "$1" >/dev/null; }
webget() {
    echo called >> downloads
    [ "$mode" != download ] || return 1
    if [ "$mode" = empty ]; then : > "$1"; else command cp candidate "$1"; fi
}
cp() {
    [ "$mode" != copy ] || return 1
    if [ "$mode" = backup ] && [ "$1" = "$core_config" ]; then return 1; fi
    command cp "$@"
}
mv() {
    if [ "$mode" = rename ] && [ "$3" = "$core_config" ]; then return 1; fi
    command mv "$@"
}
mode=$1
set -- update_config
. ./task.sh
'''
                result = subprocess.run(['sh', '-c', script, 'mock', case], cwd=d,
                                        capture_output=True, timeout=8)
                ok = case in ('first', 'new', 'same')
                self.assertEqual(result.returncode == 0, ok, result.stderr)
                self.assertEqual((root / 'downloads').read_text(), 'called\n')
                self.assertEqual((root / 'restarted').exists(), ok)
                self.assertEqual(live.read_text(), new if case in ('new', 'first') else old)
                self.assertFalse(list(live.parent.glob('*.stage.*')))
                if case in ('new', 'rename'):
                    self.assertEqual(Path(str(live) + '.bak').read_text(), old)


if __name__ == '__main__':
    unittest.main()

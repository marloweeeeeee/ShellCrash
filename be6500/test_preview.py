"""Run python3 be6500/test_preview.py from a checkout. No network or root required."""
import subprocess
import tempfile
import unittest
from pathlib import Path

import build


class Preview(unittest.TestCase):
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

    def test_task(self):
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
                    (root / name).write_bytes(self.files[name])
                (root / 'configs/servers_chs.list').touch()
                (root / 'start.sh').write_text('#!/bin/sh\necho "$1" >> restarted\n')
                (root / 'start.sh').chmod(0o700)
                old = 'proxy-providers:\n  old: {}\n'
                new = 'proxy-providers:\n  new: {}\n'
                live = root / 'yamls/config.yaml'
                if case != 'first':
                    live.write_text(old)
                (root / 'candidate').write_text(old if case == 'same' else new)
                (root / 'task.sh').write_bytes(self.files['menus/task_cmd.sh'])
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

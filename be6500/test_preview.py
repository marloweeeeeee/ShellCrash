"""Run python3 be6500/test_preview.py from a checkout. No network or root required."""
import json
import subprocess
import os
import shutil
import shlex

SHELL = shlex.split(os.getenv("TEST_SHELL", "sh"))
import tempfile
import unittest
from pathlib import Path

import build


PROFILE = (build.ROOT / 'be6500/router.example.yaml').read_text()
ENV = """redir_mod=Mix firewall_area=1 firewall_mod=iptables mix_port=7890 redir_port=7892
dns_redir_port=1053 db_port=9999 routing_mark=7894 crashcore=meta
"""

class Preview(unittest.TestCase):
    def test_node_api(self):
        exe=shutil.which('lua') or shutil.which('texlua')
        if not exe:
            self.skipTest('Lua interpreter unavailable')
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            (root/'libs').mkdir()
            (root/'libs/nodes.lua').write_bytes(self.files['libs/nodes.lua'])
            (root/'direct.sh').write_bytes(self.files['menus/6_core_config.sh'])
            (root/'run.lua').write_text(r'''
local file=arg[1]
arg[1]=arg[2]
package.loaded.cjson={
  decode=function(s)
    if s:match('^timing%s*$') then return {delay=63} end
    if arg[1]=='provider' then
      local source={vehicleType='HTTP',proxies={{name='东京 & 1'}}}
      local providers={virtual={vehicleType='Compatible',proxies=source.proxies}}
      if s~='missing' then providers['源 +']=source end
      if s=='duplicate' then providers.other=source end
      return {providers=providers}
    end
    local p={type='Selector',now=s,all={'A','东京 & 1'},secret='private'}
    return {proxies={['自选 +']=p,auto={type='URLTest',all={'A'}}}}
  end,
  encode=function(t)
    if t.groups then
      assert(#t.groups==1 and t.groups[1].name=='自选 +' and not t.groups[1].secret)
      return '{"groups":[]}'
    end
    if t.name then return '{"name":"'..t.name..'"}' end
    return '{"delay":'..t.delay..'}'
  end}
dofile(file)
''')
            script=r'''
CRASHDIR=$PWD TMPDIR=$PWD db_port=9999
. ./direct.sh
lua() { "$EXE" run.lua "$@"; }
curl() {
    cat >/dev/null
    for v in "$@"; do last=$v; done
    case "$last" in
        */providers/proxies) echo lookup >> probes; cat sources ;;
        */providers/proxies/%E6%BA%90%20%2B/%E4%B8%9C%E4%BA%AC%20%26%201/healthcheck\?*)
            echo health >> probes
            printf 'timing\n200' ;;
        */proxies) cat current ;;
        */proxies/%E8%87%AA%E9%80%89%20%2B)
            echo put >> requests
            [ -e frozen ] || printf '东京 & 1' > current ;;
        */proxies/%E4%B8%9C%E4%BA%AC%20%26%201/delay\?*)
            if [ -e code ]; then printf 'error\n'; cat code
            else printf 'timing\n200'; fi ;;
        *) return 1 ;;
    esac
}
direct_command "$1"
'''
            def run(op,ok=True,body='自选 +\n东京 & 1\n'):
                r=subprocess.run(SHELL+['-c',script,'mock',op],input=body,text=True,
                                 capture_output=True,env=dict(os.environ,EXE=exe),cwd=d,timeout=5)
                self.assertEqual(r.returncode==0,ok,r.stderr+r.stdout)
                if ok:
                    return json.loads(r.stdout)
            (root/'current').write_text('A')
            run('groups')
            run('select',False,'auto\nA\n')
            run('select',False,'自选 +\nunknown\n')
            self.assertFalse((root/'requests').exists())
            (root/'frozen').touch()
            run('select',False)
            (root/'frozen').unlink()
            self.assertEqual(run('select')['result'],'selected')
            self.assertEqual(run('measure')['delay'],63)

            (root/'sources').write_text('unique')
            for code in ('401','500','000'):
                (root/'code').write_text(code)
                run('measure',False)
            (root/'code').write_text('404')
            run('measure',False,'自选 +\nunknown\n')
            self.assertFalse((root/'probes').exists())
            self.assertEqual(run('measure')['delay'],63)
            for case in ('missing','duplicate'):
                (root/'sources').write_text(case)
                run('measure',False)
            self.assertEqual((root/'probes').read_text().splitlines(),
                             ['lookup','health','lookup','lookup'])
            self.assertEqual((root/'requests').read_text().splitlines(),['put','put'])

    def test_panel(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            (root/'web/cgi-bin').mkdir(parents=True)
            cgi = root/'web/cgi-bin/profile'
            (root/'be6500.version').write_text('test')
            cgi.write_bytes(self.files['web/cgi-bin/profile'])
            (root/'menu.sh').write_text(r'''
[ "$1" = profile ] || exit 1
echo "$2" >> calls
case "$2" in
    groups) echo '{"groups":[]}' ;;
    select) echo '{"result":"selected"}' ;;
    measure) echo '{"delay":37}' ;;
    status) echo '{"slot":"a","running":true,"applied_at":123,"can_rollback":true}' ;;
    apply) IFS= read -r input; echo "$input"; echo "$input" > received ;;
    refresh) echo "配置未变。" ;;
    rollback) echo "原服务未能恢复"; exit 1 ;;
esac
''')
            def request(op, payload='',code=200,**extra):
                env=dict(REMOTE_ADDR='127.0.0.1',HTTP_HOST='127.0.0.1:9998',
                         HTTP_ORIGIN='http://127.0.0.1:9998',REQUEST_METHOD='POST',
                         CONTENT_TYPE='application/x-shellcrash',DOCUMENT_ROOT=str(root/'web'),
                         QUERY_STRING=op,CONTENT_LENGTH=str(len(payload.encode())))
                env.update(extra)
                r=subprocess.run(SHELL+[str(cgi)],env=env,cwd=d,input=payload.encode(),
                                 capture_output=True,timeout=5,check=True)
                headers,body=r.stdout.split(b'\r\n\r\n')
                self.assertIn(('Status: '+str(code)).encode(),headers)
                self.assertNotIn(b'private', r.stdout+r.stderr)
                return json.loads(body)
            for opts in [dict(HTTP_ORIGIN='https://example.org'),dict(HTTP_HOST='evil'),
                         dict(REQUEST_METHOD='GET'),dict(CONTENT_TYPE='text/plain'),
                         dict(REMOTE_ADDR='192.168.32.4')]:
                request('refresh',code=403,**opts)
            request('select','g\nx\nz\n',400)
            request('measure','g\n\n',400)
            request('other',code=400)
            request('apply','https://example.org\nextra\n',400)
            request('apply','https://example.org/'+'a'*4096+'\n',400)
            request('refresh',code=403,DOCUMENT_ROOT='')
            request('refresh',code=403,DOCUMENT_ROOT='',SCRIPT_FILENAME='web/cgi-bin/profile')
            request('refresh',code=403,DOCUMENT_ROOT=str(root),SCRIPT_FILENAME='/other/web/cgi-bin/profile')
            self.assertFalse((root/'calls').exists())
            for doc in ('', str(root/'web'), str(root/'wrong')):
                self.assertTrue(request('status',DOCUMENT_ROOT=doc,SCRIPT_FILENAME=str(cgi))['running'])
            self.assertTrue(request('status')['running'])
            self.assertTrue(request('status', REMOTE_ADDR='192.168.31.4',
                                    HTTP_HOST='192.168.31.1:9998',
                                    HTTP_ORIGIN='http://192.168.31.1:9998')['running'])
            self.assertEqual(request('groups')['groups'],[])
            self.assertEqual(request('select','策略\n节点\n')['result'],'selected')
            self.assertEqual(request('measure','策略\n节点\n')['delay'],37)
            url='https://example.org/配置?token=private&v=1\n'
            self.assertEqual(request('apply',url)['result'],'applied')
            self.assertEqual((root/'received').read_text(),url)
            self.assertEqual(request('refresh')['result'],'unchanged')
            self.assertEqual(request('rollback',code=409)['error'],'restore')

    def test_provider_lua(self):
        exe = shutil.which('lua') or shutil.which('texlua')
        if not exe:
            self.skipTest('Lua interpreter unavailable')
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root/'check.lua').write_bytes(self.files['libs/provider_check.lua'])
            (root/'runner.lua').write_text("""
local mode = arg[2]
package.loaded.cjson = {decode=function()
    if mode == "empty" then return {providers={}} end
    local ok = mode == "ok"
    return {providers={x={ruleCount=ok and "32" or "0",
        vehicleType=mode=="skip" and "Compatible" or "HTTP",
        proxies=(ok or mode=="skip") and {{}} or {}}}}
end}
dofile("check.lua")
""")
            for kind in ('rules','proxies'):
                for mode in ('ok','empty','zero','skip'):
                    result = subprocess.run([exe,'runner.lua',kind,mode], cwd=d, input=b'{}')
                    self.assertEqual(result.returncode, 0 if mode=='ok' else 1)

    def test_trial(self):
        import hashlib
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            old = root/'old'
            (old/'configs').mkdir(parents=True)
            for name in ('configs/authorized_keys','configs/ShellCrash.cfg','CrashCore.raw'):
                (old/name).write_text('fixture')
            (old/'CrashCore.raw').chmod(0o700)
            (old/'ruleset').mkdir()
            (old/'ruleset/example').write_text('fixture')
            previous = build.OUT
            try:
                build.OUT = root
                build.build()
            finally:
                build.OUT = previous
            archive = root/build.NAME
            expected = hashlib.sha256(archive.read_bytes()).hexdigest()
            installer = (root/'trial.sh').read_text().split('\nmain "$@"')[0]
            self.assertIn(expected, installer)
            self.assertNotIn('cp -a "$live/CrashCore.raw"', installer)
            self.assertNotIn('/data/other/', installer.replace('/data/other/shellcrash-data/', ''))
            (root/'trial-functions').write_text(installer.replace('/tmp/ShellCrash/crash_start_time', 'restore-marker'))
            shutil.copyfile(build.ROOT/'be6500/direct.sh', root/'direct-functions')
            if not shutil.which('unshare') or subprocess.run(
                    ['unshare','-Urnm','true'],capture_output=True).returncode:
                self.skipTest('Requires unprivileged user and mount namespace')
            result = subprocess.run(['unshare','-Urnm']+SHELL+
                [str(build.ROOT/'be6500/test_mount.sh'),d,str(archive)],
                capture_output=True, timeout=20)
            print(result.stdout.decode())
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((old/'configs/authorized_keys').read_text(), 'fixture')
            self.assertFalse((old/'start.sh').exists())

    def test_firewall_gate(self):
        # Run only the generated guard. Never invoke real networking commands.
        gate, sep, _ = self.files['starts/fw_start.sh'].decode().partition('#停止旧的IPv6')
        self.assertTrue(sep)
        self.assertNotIn('getlanip', gate)
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root/'configs/direct').mkdir(parents=True)
            (root/'configs/direct/active').write_text('a\n')
            (root/'menus').mkdir()
            (root/'menus/6_core_config.sh').write_bytes(self.files['menus/6_core_config.sh'])
            script = ENV + r'''
CRASHDIR=$PWD TMPDIR=$PWD
echo 0 > clock
sleep() { echo "$(( $(cat clock) + $1 ))" > clock; }
ip() { [ "$1" = link ] && [ "$mode" != tun ]; }
netstat() { cat listeners; }
curl() { cat >/dev/null; [ "$mode" != api ] && echo '{"version":"mock"}'; }
lua() {
    cat >/dev/null
    [ "$mode" != empty ] || return 1
    [ "$mode" != slow ] || [ "$(cat clock)" -ge 32 ]
}
mode=$1
''' + gate.replace('if ! direct_wait;', 'direct_now() { cat clock; }\n    if ! direct_wait;') + '\necho reached > marker\n'
            sockets = ('tcp 0 0 0.0.0.0:7890 x LISTEN 1/CrashCore\n'
                       'tcp 0 0 :::7892 x LISTEN 1/CrashCore\n'
                       'tcp 0 0 :::1053 x LISTEN 1/CrashCore\n'
                       'udp 0 0 :::1053 x 1/CrashCore\n')
            for mode in ('ok', 'udp', 'tcp', 'tun', 'api', 'empty', 'provider', 'slow'):
                with self.subTest(mode=mode):
                    for f in ('marker', '.start_error'):
                        (root/f).unlink(missing_ok=True)
                    rows = sockets.splitlines()
                    if mode in ('udp', 'tcp'):
                        index = -1 if mode == 'udp' else -2
                        rows[index] = rows[index].replace('CrashCore', 'other')
                    (root/'listeners').write_text('\n'.join(rows)+'\n')
                    (root/'config.yaml').write_text(PROFILE + (
                        'rule-providers:\n' if mode in ('empty', 'provider', 'slow') else ''))
                    result = subprocess.run(SHELL + ['-c',script,'mock',mode], cwd=d,
                                            capture_output=True, timeout=3)
                    ok = mode in ('ok', 'provider', 'slow')
                    if mode == 'slow':
                        self.assertEqual((root/'clock').read_text().strip(), '32')
                    if mode == 'empty':
                        self.assertEqual((root/'clock').read_text().strip(), '60')
                    self.assertEqual(result.returncode == 0, ok, result.stderr)
                    self.assertEqual((root/'marker').exists(), ok)
                    self.assertEqual((root/'.start_error').exists(), not ok)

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
            (slot/'config.yaml').write_text(PROFILE)
            (root/'direct.sh').write_bytes(self.files['menus/6_core_config.sh'])
            script = ENV + '''CRASHDIR=$PWD TMPDIR=$PWD crashcore=meta
. ./direct.sh
check_core() { core_config=legacy; }
direct_select || exit 1
''' + block + 'else exit 1; fi'
            subprocess.run(SHELL + [ '-c', script], cwd=d, check=True)
            self.assertEqual((root/'config.yaml').read_bytes(), (slot/'config.yaml').read_bytes())

    def test_direct(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / 'configs').mkdir()
            (root / 'direct.sh').write_bytes(self.files['menus/6_core_config.sh'])
            for name, body in {
                'CrashCore.raw': 'test "$1" = -t && grep -q "^mixed-port:" "$5"',
                'start.sh': 'echo "$1" >> events; [ "$1" = start ] || exit 0; '
                            'CRASHDIR=$PWD TMPDIR=$PWD; . ./direct.sh; direct_select boot || exit 1; '
                            'echo "$direct_slot" >> selected; '
                            'if [ -f fail ]; then rm fail; exit 1; fi; echo ok >crash_start_time'
            }.items():
                (root / name).write_text('#!/bin/sh\n' + body + '\n')
                (root / name).chmod(0o700)
            script = ENV + r'''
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
                r = subprocess.run(SHELL + [ '-c', script], cwd=d, text=True,
                                   input=url+'\n', capture_output=True, timeout=4)
                self.assertEqual(r.returncode == 0, success, r.stdout+r.stderr)
                self.assertNotIn('token=private', r.stdout+r.stderr)
                self.assertFalse((root/'direct.lock').exists())

            url = 'https://example.org/a?token=private&b=1'
            active = root/'configs/direct/active'
            candidate = root/'candidate'
            lock = root/'direct.lock'
            lock.mkdir()
            (lock/'owner').write_text('999999999\n')
            run('http://example.org', False)
            run(url, False)
            candidate.write_text(PROFILE)
            run(url)
            self.assertEqual((active.parent/'a/config.yaml').read_bytes(), candidate.read_bytes())
            self.assertEqual((active.parent/'a/url').stat().st_mode & 0o777, 0o600)
            run()
            self.assertIn(url, (root/'request').read_text())
            for invalid in ('', 'broken', 'mixed-port: 7890\n', PROFILE.replace(':1053', ':53'),
                            PROFILE.replace('device: utun', 'device: wrong'),
                            PROFILE.replace('enable: true', 'enable: false'),
                            PROFILE.replace('9999', '9090'), PROFILE + 'redir-port: 7892\n'):
                candidate.write_text(invalid)
                run('', False)
            candidate.write_text(PROFILE + '# revised\n')
            (root/'full').touch()
            run('', False)
            (root/'full').unlink()
            self.assertEqual((root/'events').read_text(), 'start\n')
            (root/'fail').touch()
            run('', False)
            self.assertEqual(active.read_text().splitlines()[:2], ['a', ''])
            self.assertEqual((root/'events').read_text(), 'start\nstart\nstop\nstart\n')
            run()
            self.assertEqual(active.read_text().splitlines()[:2], ['b', 'a'])
            self.assertEqual((active.parent/'b/config.yaml').read_bytes(), candidate.read_bytes())
            self.assertEqual((root/'selected').read_text().splitlines(), ['a','b','a','b'])
            # A failed third profile must leave both committed versions intact.
            committed = active.read_bytes()
            candidate.write_text(PROFILE + '# rejected\n')
            (root/'fail').touch()
            run('https://example.org/other', False)
            self.assertEqual(active.read_bytes(), committed)
            self.assertEqual((active.parent/'a/config.yaml').read_text(), PROFILE)
            self.assertEqual((root/'selected').read_text().splitlines()[-2:], ['c','b'])
            candidate.unlink()
            (root/'request').unlink()
            (root/'fail').touch()
            run('r', False)
            self.assertEqual(active.read_bytes(), committed)
            run('r')
            self.assertEqual(active.read_text().splitlines()[:2], ['a','b'])
            self.assertFalse((root/'request').exists())
            self.assertEqual((root/'selected').read_text().splitlines()[-1], 'a')
            candidate.write_text(PROFILE + '# final\n')
            run('https://example.org/other')
            self.assertEqual(active.read_text().splitlines()[:2], ['c','a'])
            run('r')
            run()
            self.assertIn(url, (root/'request').read_text())

    def test_reclaim_only_validated_candidate(self):
        for mode in ('stale', 'bad_config', 'unchanged', 'rollback',
                     'symlink_root', 'symlink_slot', 'symlink_old', 'symlink_new',
                     'hardlink_new', 'special_new', 'unknown_entry',
                     'unsafe_confirmed', 'ambiguous_index', 'legacy', 'unexplained_slot'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as d:
                root = Path(d)
                base = root/'configs/direct'
                current, previous, spare = (base/s for s in ('a', 'b', 'c'))
                for slot in (current, previous, spare):
                    slot.mkdir(parents=True)
                    (slot/'config.yaml').write_text(PROFILE + '# '+slot.name+'\n')
                    (slot/'url').write_text('https://example.org/'+slot.name+'\n')
                active = base/'active'
                active.write_text('a\nb\n123\n')
                (spare/'config.yaml.new').write_text('interrupted\n')
                (spare/'url.new').write_text('interrupted\n')
                candidate = root/'candidate'
                candidate.write_text(PROFILE+'# replacement\n')
                (root/'direct.sh').write_bytes(self.files['menus/6_core_config.sh'])
                for name, body in {
                    'CrashCore.raw': 'grep -q "^mixed-port:" "$5"',
                    'start.sh': 'printf "%s\\n" "$1" >> events; [ "$1" = start ] || exit 0; '
                                'CRASHDIR=$PWD TMPDIR=$PWD; . ./direct.sh; direct_select boot || exit 1; '
                                'printf "%s\\n" "$direct_slot" >> started; '
                                'if [ -f fail ]; then rm fail; exit 1; fi; echo ok > crash_start_time'
                }.items():
                    (root/name).write_text('#!/bin/sh\n'+body+'\n')
                    (root/name).chmod(0o700)
                if mode == 'bad_config':
                    candidate.write_text('bad\n')
                if mode == 'unchanged':
                    candidate.write_bytes((current/'config.yaml').read_bytes())
                if mode == 'rollback':
                    (root/'fail').touch()
                if mode == 'symlink_root':
                    base.rename(root/'true-direct')
                    base.symlink_to(root/'true-direct', target_is_directory=True)
                if mode == 'symlink_slot':
                    spare.rename(root/'true-c')
                    spare.symlink_to(root/'true-c', target_is_directory=True)
                if mode in ('symlink_old', 'symlink_new', 'hardlink_new', 'special_new'):
                    bad = spare/('config.yaml' if mode == 'symlink_old' else 'config.yaml.new')
                    bad.unlink()
                    if mode == 'hardlink_new':
                        os.link(current/'config.yaml', bad)
                    elif mode == 'special_new':
                        os.mkfifo(bad)
                    else:
                        bad.symlink_to(current/'config.yaml')
                if mode == 'unknown_entry':
                    (spare/'.unknown').write_text('leave me')
                if mode == 'unsafe_confirmed':
                    (previous/'config.yaml.new').write_text('leave me')
                if mode == 'ambiguous_index':
                    active.write_text('a\nb')
                if mode in ('legacy', 'unexplained_slot'):
                    active.write_text('a\n')
                    if mode == 'legacy':
                        shutil.rmtree(spare)
                protected = {f: f.read_bytes() for slot in (current, previous) for f in
                             (slot/'config.yaml', slot/'url')}
                original_index = active.read_bytes()
                script = ENV + r'''
CRASHDIR=$PWD TMPDIR=$PWD BINDIR=$PWD crashcore=meta
pidof() { return 0; }
curl() {
    cat >/dev/null
    while [ "$1" != -o ]; do shift; done
    command cp candidate "$2"
}
cp() {
    target=${2%.new}
    # Interrupted/new and old artifacts must be gone BEFORE the new copy.
    [ ! -e "$target" ] && [ ! -e "$2" ] && [ ! -L "$2" ] || return 1
    echo copied >> copy_events
    command cp "$@"
}
. ./direct.sh
direct_apply "$1"
'''
                url = 'https://example.org/a' if mode == 'unchanged' else 'https://example.org/new'
                r = subprocess.run(SHELL+['-c', script, 'mock', url], cwd=d, text=True,
                                   capture_output=True, timeout=5)
                self.assertEqual(r.returncode == 0, mode in ('stale', 'unchanged', 'legacy'),
                                 r.stdout+r.stderr)
                self.assertFalse((root/'direct.lock').exists())
                if mode == 'legacy':
                    self.assertEqual(active.read_text().splitlines()[:2], ['b','a'])
                    self.assertEqual((previous/'config.yaml').read_bytes(), candidate.read_bytes())
                elif mode == 'stale':
                    self.assertEqual(active.read_text().splitlines()[:2], ['c','a'])
                    self.assertEqual((spare/'config.yaml').read_bytes(), candidate.read_bytes())
                    self.assertFalse(list(spare.glob('*.new')))
                    self.assertEqual((root/'copy_events').read_text(), 'copied\n')
                else:
                    self.assertEqual(active.read_bytes(), original_index)
                    if mode == 'rollback':
                        self.assertEqual((root/'started').read_text().splitlines(), ['c', 'a'])
                    else:
                        self.assertFalse((root/'events').exists())
                        self.assertFalse((root/'copy_events').exists())
                        self.assertEqual((spare/'url.new').read_text(), 'interrupted\n')
                for f, data in protected.items():
                    if mode != 'legacy' or f.parent != previous:
                        self.assertEqual(f.read_bytes(), data)

    def test_status(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            for sub in ('libs','menus','configs/direct/a','configs/direct/b'):
                (root/sub).mkdir(parents=True)
            for path in ('menu.sh','menus/6_core_config.sh'):
                (root/path).write_bytes(self.files[path])
            (root/'libs/get_config.sh').write_text('TMPDIR=$PWD BINDIR=$PWD COMMAND=mock\npidof() { return 0; }\n')
            (root/'configs/ShellCrash.cfg').write_text('crashcore=meta')
            def status(ok=True):
                result=subprocess.run(SHELL+['./menu.sh','profile','status'],cwd=d,
                                      capture_output=True, text=True, timeout=3)
                self.assertEqual(result.returncode==0,ok,result.stderr)
                self.assertNotIn('private',result.stdout+result.stderr)
                return json.loads(result.stdout)
            base=root/'configs/direct'
            self.assertEqual(status()['slot'],'')
            for slot in ('a','b'):
                (base/slot/'config.yaml').write_text('private')
                (base/slot/'url').write_text('https://example.org/private')
            (base/'active').write_text('a\n')
            self.assertFalse(status()['can_rollback'])
            (base/'active').write_text('b\na\n123\n')
            self.assertEqual(status(),dict(slot='b',applied_at=123,running=True,can_rollback=True))
            (base/'active').write_text('../bad\n')
            self.assertIn('error',status(False))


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
                result = subprocess.run(SHELL + [ '-c', script, 'mock', case], cwd=d,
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

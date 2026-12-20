"""Exercise the packaged profile code using a synthetic installation. No network."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import build
import permanent_build
import panel_v2_build

HERE = Path(__file__).resolve().parent
FEED = "https://feed.invalid/path?key=NEVER_EXPORT"
BASE = (HERE/"router.example.yaml").read_text().split("rules:")[0] + f"""secret: 'private-demo-key'
proxy-providers:
  fleet:
    type: http
    url: "{FEED}"
    interval: 86400
    path: ./providers/fleet.yaml
proxy-groups:
  - name: AI
    type: select
    use: [fleet]
rules:
  - SRC-IP-CIDR,192.168.31.208/32,DIRECT
  - MATCH,AI
"""
TEMPLATE = BASE.replace(FEED, "__FLEET_URL__").replace("private-demo-key","__CONTROLLER_SECRET__")
NEXT = TEMPLATE.replace("MATCH,AI", "DOMAIN,example.org,AI\n  - MATCH,AI")


class Profiles(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = panel_v2_build.collect_panel_v2(permanent_build.collect_permanent(build.collect()))

    def setUp(self):
        d=tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.root=r=Path(d.name)
        for name in ("state/direct/c","app/configs","app/libs","app/menus","run","base","shared"):
            (r/name).mkdir(parents=True)
        (r/"state/local9").mkdir(mode=0o700)
        (r/"state/profiles").mkdir(mode=0o700)
        for name,value in [("active","a\n"),("a.yaml",TEMPLATE),("a.url",FEED+"\n")]:
            path=r/"state/profiles"/name
            path.write_text(value)
            path.chmod(0o600)
        (r/"app/configs/direct").symlink_to(r/"state/local9")
        (r/"state/direct/active").write_text("c\nb\n100\n")
        (r/"state/direct/c/config.yaml").write_text(BASE)
        (r/"state/pins.v1").write_text('{"AI":"LA 1"}')
        (r/"state/pins.v1").chmod(0o600)
        for path in ("menu.sh","libs/local.lua","libs/dashboard.lua","menus/6_core_config.sh"):
            data=self.files[path].decode().replace("/data/userdisk/shellcrash-be6500/state",str(r/"state"))
            for mode in ("600:1","700"):
                data=data.replace("0:"+mode,str(os.getuid())+":"+mode)
            (r/"app"/path).write_text(data)
        (r/"app/configs/directories.env").write_text(f'TMPDIR={r}/run\nBINDIR={r}/app\n')
        (r/"app/configs/command.env").touch()
        (r/"app/configs/ShellCrash.cfg").write_text("redir_mod=Mix\nfirewall_area=1\nfirewall_mod=iptables\ncrashcore=meta\nfwmark=7892\n")
        (r/"app/libs/get_config.sh").write_bytes(self.files['libs/get_config.sh'])
        # Exercise the packaged boot path through the core link and YAML copy.
        # Stop at the platform-only CN-IP/user/module work, never touch host /etc.
        (r/"app/starts").mkdir()
        (r/"app/.trial").touch()
        (r/"app/configs/command.env").write_text("COMMAND=fixture\n")
        for lib in ("logger.sh","check_cmd.sh"):
            (r/"app/libs"/lib).touch()
        bf=self.files["starts/bfstart.sh"].decode()
        prefix,cut,_=bf.partition("#检查下载cnip")
        self.assertTrue(cut and "direct_select boot" in prefix and "direct.yaml" in prefix)
        (r/"app/starts/bfstart.sh").write_text(prefix+"exit 0\n")
        (r/"app/start.sh").write_text(r"""#!/bin/sh
export CRASHDIR=$PWD/app
busybox ash "$CRASHDIR/starts/bfstart.sh" || exit 1
[ "$PWD/run/CrashCore" -ef "$CRASHDIR/CrashCore.raw" ] || exit 1
echo start >>events
touch running
[ ! -f reject_all ] && { [ ! -f reject ] || [ ! -e run/direct.lock/pending ]; } || exit 1
echo 123 >run/crash_start_time
""")
        (r/"app/start.sh").chmod(0o700)
        (r/"app/CrashCore.raw").write_text("#!/bin/sh\necho test >>checks\n[ ! -e invalid ]\n")
        (r/"app/CrashCore.raw").chmod(0o700)
        manager=(HERE/"permanent.sh").read_text().rsplit('run "$@"',1)[0]
        menu=r/"app/menus/6_core_config.sh"
        with menu.open("a") as f:
            f.write(r"""
permanent_slots() { [ ! -f no_volume ]; }
direct_ready() { [ ! -e offline ]; }
pidof() { [ "$1" = CrashCore ] && [ -f running ]; }
profile_verify() { [ ! -f fail_verify ] || [ ! -f "$TMPDIR/direct.lock/pending" ]; }
curl() { echo unexpected >>unwanted-download; return 1; }
sync() { :; }
""")
        (r/"run.sh").write_text(manager+r"""
live=$PWD/app state=$PWD/state runtime=$PWD/run shared=$PWD/shared base=$PWD/base
[ ! -f allow-recovery ] || rescue=$PWD/recovery
profile_lock=$runtime/direct.lock profile_ours=no lifecycle_lock=$PWD/unused life_inode= trial_code=
trap release_locks EXIT
owned_direct() { :; }
read_release() { chosen=yes; }
active_digest() { echo yes; }
storage() { :; }
owns_core() { [ -f running ]; }
core_stopped() { [ ! -f running ]; }
stop_live() { rm -f running; }
write_marker() { :; }
clear_marker() { :; }
apply_tv_bypass() { echo tv >>events; }
health_probe() { echo ok; }
return_stock_if_needed() { echo stock >>events; }
home=$PWD
case "$1" in
    init) acquire_profile && with_env profile_init && with_env managed_start || exit 1
        if [ -f "$profile_lock/pending" ]; then with_env profile_commit; fi ;;
    export) CRASHDIR=$live TMPDIR=$runtime; . ./app/menus/6_core_config.sh; profile_read download-config ;;
    *) managed_profile "$1" "$2" ;;
esac
""")
        self.call("init")
        self.assertEqual((r/"run/config.yaml").read_text(),BASE)

    def call(self,op,body="",rc=0,n=None):
        args=['busybox','ash','run.sh',op,str(len(body.encode()) if n is None else n)]
        p=subprocess.run(args,input=body,cwd=self.root,text=True,capture_output=True,timeout=10)
        self.assertEqual(p.returncode,rc,(op,p.stdout,p.stderr))
        self.assertNotIn(FEED,p.stdout+p.stderr)
        self.assertFalse((self.root/"run/direct.lock").exists())
        return p.stdout

    def test_retry_partial_migration(self):
        r=self.root
        local=r/"state/local9"
        for name in ("config.yaml","subscription.url","private.json"):
            (local/name).unlink()
            (local/(name+".new")).write_text("stale")
        (r/"reject").touch()
        self.call("init",rc=1)
        self.assertEqual(sorted(p.name for p in local.iterdir()),
                         ["config.yaml.new","private.json.new","subscription.url.new"])
        (r/"reject").unlink()
        self.call("init")
        self.assertEqual((r/"run/config.yaml").read_text(),BASE)
        self.assertEqual((local/"config.yaml").read_text(),TEMPLATE)
        self.assertEqual(sorted(p.name for p in local.iterdir()),
                         ["config.yaml","private.json","subscription.url"])
        self.assertFalse(list((r/"run").glob("local.*")))

    def test_post_commit_firewall_gate(self):
        # No v0.8 active index or pending file on a normal restart / reload.
        r=self.root
        fw=self.files["starts/fw_start.sh"].decode().split("#停止旧的IPv6")[0]
        self.assertIn("direct_wait",fw)
        with (r/"app/menus/6_core_config.sh").open("a") as f:
            f.write('\ndirect_wait() { echo gate >>events; return 1; }\n')
        proc=subprocess.run(["busybox","ash","-c","CRASHDIR=$PWD/app TMPDIR=$PWD/run\n"+fw],
                            cwd=r,capture_output=True)
        self.assertNotEqual(proc.returncode,0)
        self.assertTrue((r/"app/.start_error").exists())
        self.assertTrue((r/"events").read_text().endswith("gate\n"))
        for stage in ("afstart","fw_start"):
            self.assertNotIn(b"configs/direct/active",self.files["starts/"+stage+".sh"])

    def test_replace_and_reboot(self):
        r=self.root
        self.assertEqual(json.loads(self.call('export'))['template'],TEMPLATE)
        self.call('upload-config',TEMPLATE,20)
        self.assertFalse((r/"checks").exists())
        (r/'offline').touch()
        self.call('upload-config',TEMPLATE,23)
        (r/'offline').unlink()
        self.call('upload-config',NEXT)
        self.assertEqual((r/"state/local9/config.yaml").read_text(),NEXT)
        self.call('init')
        self.assertEqual(json.loads(self.call('export'))['template'],NEXT)
        self.assertEqual((r/"state/direct/c/config.yaml").read_text(),BASE)
        self.assertEqual((r/"state/profiles/a.yaml").read_text(),TEMPLATE)
        self.assertIn('tv',(r/'events').read_text())

    def test_no_legacy(self):
        r=self.root
        for name in ("direct","profiles"):
            (r/"state"/name).rename(r/name)
        (r/"state/local9/config.yaml.new").write_text('truncated')
        self.call('init')
        self.assertFalse((r/'state/local9/config.yaml.new').exists())
        self.assertEqual((r/'run/config.yaml').read_text(),BASE)
        self.call('upload-config',NEXT)
        self.call('set-subscription','https://demo.invalid/next\n')
        self.call('init')
        self.assertEqual(json.loads(self.call('export'))['template'],NEXT)
        self.assertIn('https://demo.invalid/next',(r/'run/config.yaml').read_text())
        self.assertEqual(len(list((r/"state/local9").iterdir())),3)

    def test_recovery_upload(self):
        r=self.root
        local=r/'state/local9'
        rescue=r/'recovery'
        cgi=rescue/'web/cgi-bin/profile'
        cgi.parent.mkdir(parents=True)
        (local/'config.yaml').rename(rescue/'guard')
        (local/'deleted').write_text('1\n')
        self.call('init',rc=1)
        self.assertFalse((local/'config.yaml').exists())
        (rescue/'local.lua').write_bytes(self.files['libs/local.lua'])
        body=self.files['web/cgi-bin/profile'].decode().replace('/tmp/sc-upload.??????',str(rescue))
        body=body.replace('/data/userdisk/shellcrash-be6500/state/local9',str(local))
        cgi.write_text(body.replace('PATH=/usr/sbin:/usr/bin:/sbin:/bin','PATH='+os.environ['PATH']))
        def upload(yaml,origin='http://192.168.31.1:9998'):
            env=dict(os.environ,HTTP_ORIGIN=origin,HTTP_HOST='192.168.31.1:9998',REMOTE_ADDR='192.168.31.2',
                     CONTENT_TYPE='application/x-shellcrash',REQUEST_METHOD='POST',CONTENT_LENGTH=str(len(yaml.encode())),
                     QUERY_STRING='upload-config',DOCUMENT_ROOT=str(rescue/'web'))
            out=subprocess.run(['busybox','ash',str(cgi)],env=env,input=yaml.encode(),capture_output=True,check=True)
            return int(out.stdout.split()[1])
        self.assertEqual(upload(NEXT,'https://invalid.example'),403)
        self.assertEqual(upload(NEXT+'external-ui: /tmp\n'),400)
        self.assertEqual(upload(NEXT),202)
        self.assertEqual(upload(TEMPLATE),403)
        (r/'allow-recovery').touch()
        self.call('init')
        self.assertEqual((local/'config.yaml').read_text(),NEXT)
        self.assertFalse((local/'deleted').exists())

    def test_retire_requires_stock(self):
        r=self.root
        (r/'app/be6500-permanent.abi').write_text('3\n')
        (r/'app/web/cgi-bin').mkdir(parents=True)
        (r/'app/web/cgi-bin/profile').write_bytes(self.files['web/cgi-bin/profile'])
        (r/'base/.service-stopped').mkdir(mode=0o700)
        (r/'running').unlink()
        (r/'retire.sh').write_text((r/'run.sh').read_text().split('case "$1" in\n    init)')[0]+r"""
private_dir() { [ -d "$1" ]; }
sleep() { command sleep 0.015; }
sync() { :; }
mount_guard() { :; }
read_release() { chosen=yes older=no; }
rollback_or_uninstall() { echo rollback >>events; acquire_profile; }
verify_stock() { [ -e verified ]; }
uhttpd() { cp "$rescue/guard" "$rescue/accepted"; exec sleep 5; }
transition_from_stock() {
    [ ! -e "$state/local9/config.yaml" ] && [ -f "$state/local9/deleted" ] &&
    acquire_profile && with_env profile_init && with_env managed_start && with_env profile_commit
}
edit_hook() { echo "$1" >>events; }
retire delete
""")
        def run():
            return subprocess.run(['busybox','ash','retire.sh'],cwd=r,timeout=10,capture_output=True)
        self.assertNotEqual(run().returncode,0)
        self.assertEqual((r/'state/local9/config.yaml').read_text(),TEMPLATE)
        (r/'verified').touch()
        result=run()
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertTrue((r/'events').read_text().endswith('start\nadd\n'))
        self.assertEqual((r/'state/local9/config.yaml').read_text(),TEMPLATE)

    def test_rules(self):
        extra="rule-providers:\n  custom:\n    type: http\n    behavior: domain\n    path: ./ruleset/custom.yaml\n    url: https://example.org/file\n"
        self.call("upload-config",NEXT+extra.replace('ruleset/','ruleset/../'),21)
        self.call("upload-config",NEXT+extra)
        self.call("init")
        self.assertIn('custom.yaml',json.loads(self.call('export'))['template'])

    def test_invalid(self):
        for body in (NEXT.replace('208/32,DIRECT','208/32,AI'),NEXT.replace('7890','9990'),NEXT.replace('fleet:','fleet: {}'),
                     NEXT+'external-ui: /tmp\n',NEXT.replace('__FLEET_URL__',FEED),
                     NEXT+'\x00',NEXT+'secret: bad\n',NEXT.replace(':1053',':1001')):
            self.call("upload-config",body,21)
        self.call("upload-config",NEXT,21,9999)

        (self.root/"invalid").touch()
        self.call("upload-config",NEXT,21)
        self.assertEqual((self.root/"events").read_text(),"start\n")

    def test_recovery(self):
        r=self.root
        for flag in ('reject','fail_verify'):
            (r/flag).touch()
            self.call('upload-config',NEXT,28)
            self.assertEqual((r/"run/config.yaml").read_text(),BASE)
            self.assertEqual((r/"state/local9/config.yaml").read_text(),TEMPLATE)
            (r/flag).unlink()
        (r/'reject_all').touch()
        self.call('upload-config',NEXT,29)
        self.assertIn('stock',(r/'events').read_text())

    def test_change_url(self):
        r=self.root
        url='https://example.invalid/other?foo=bar&x=1\n'
        self.call('set-subscription','http://invalid.test/feed\n',21)

        self.assertFalse((r/'state/local9/config.yaml.new').exists())

        self.call('set-subscription',url)
        self.assertFalse((r/'unwanted-download').exists())
        active=(r/'run/config.yaml').read_text()
        self.assertIn(url.strip(),active)
        self.assertIn('providers/fleet-',active)
        self.assertEqual(json.loads(self.call('export'))['template'],TEMPLATE)

if __name__=='__main__':
    unittest.main()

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
        (r/"app/configs/direct").symlink_to(r/"state/direct")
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
        (r/"app/start.sh").touch()
        (r/"app/CrashCore.raw").write_text("#!/bin/sh\necho test >>checks\n[ ! -e invalid ]\n")
        (r/"app/CrashCore.raw").chmod(0o700)
        manager=(HERE/"permanent.sh").read_text().rsplit('run "$@"',1)[0]
        menu=r/"app/menus/6_core_config.sh"
        with menu.open("a") as f:
            f.write(r"""
permanent_slots() { [ ! -f no_volume ]; }
direct_ready() { [ ! -e offline ]; }
direct_start() {
    direct_select boot && cp "$core_config" "$TMPDIR/config.yaml" || return 1
    echo start >>events
    touch running
    [ ! -f reject_all ] && { [ ! -f reject ] || [ ! -e "$p_lock/pending" ]; }
}
profile_verify() { [ ! -f fail_verify ] || [ ! -f "$TMPDIR/direct.lock/pending" ]; }
curl() { cat >/dev/null; cp mock-provider "$p_lock/provider"; }
sync() { :; }
""")
        (r/"run.sh").write_text(manager+r"""
live=$PWD/app state=$PWD/state runtime=$PWD/run shared=$PWD/shared base=$PWD/base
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

    def test_replace_and_reboot(self):
        r=self.root
        self.assertEqual(json.loads(self.call('export'))['template'],TEMPLATE)
        self.call('upload-config',TEMPLATE,20)
        self.assertFalse((r/"checks").exists())
        (r/'offline').touch()
        self.call('upload-config',TEMPLATE,23)
        (r/'offline').unlink()
        self.call('upload-config',NEXT)
        self.assertEqual((r/"state/profiles/active").read_text(),'b\n')
        self.call('init')
        self.assertEqual(json.loads(self.call('export'))['template'],NEXT)
        self.assertEqual((r/"state/direct/c/config.yaml").read_text(),BASE)
        self.assertEqual((r/"state/profiles/a.yaml").read_text(),TEMPLATE)
        self.assertIn('tv',(r/'events').read_text())

    def test_invalid(self):
        for body in (NEXT.replace('208/32,DIRECT','208/32,AI'),NEXT.replace('7890','9990'),NEXT.replace('fleet:','fleet: {}'),
                     NEXT+'external-ui: /tmp\n',NEXT.replace('__FLEET_URL__',FEED),
                     NEXT+'\x00',NEXT+'secret: bad\n',NEXT.replace(':1053',':1001')):
            self.call("upload-config",body,21)
        self.call("upload-config",NEXT,21,9999)
        self.call("upload-config",NEXT.replace("name: AI","name: Other"),24)
        (self.root/"invalid").touch()
        self.call("upload-config",NEXT,21)
        self.assertEqual((self.root/"events").read_text(),"start\n")

    def test_recovery(self):
        r=self.root
        for flag in ('reject','fail_verify'):
            (r/flag).touch()
            self.call('upload-config',NEXT,28)
            self.assertEqual((r/"run/config.yaml").read_text(),BASE)
            self.assertEqual((r/"state/profiles/active").read_text(),'a\n')
            (r/flag).unlink()
        (r/'reject_all').touch()
        self.call('upload-config',NEXT,29)
        self.assertIn('stock',(r/'events').read_text())

    def test_change_url(self):
        r=self.root
        url='https://example.invalid/other?foo=bar&x=1\n'
        self.call('set-subscription','http://invalid.test/feed\n',21)
        (r/'mock-provider').write_text('proxies:\n  - name: other\n')
        self.call('set-subscription',url,25)
        (r/'mock-provider').write_text('proxies:\n  - {name: "LA 1", type: ss}\n')
        self.call('set-subscription',url)
        active=(r/'run/config.yaml').read_text()
        self.assertIn(url.strip(),active)
        self.assertIn('providers/fleet-',active)
        self.assertEqual(json.loads(self.call('export'))['template'],TEMPLATE)

if __name__=='__main__':
    unittest.main()

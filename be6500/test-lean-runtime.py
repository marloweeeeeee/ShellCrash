"""Run packaged startup fragments against local fixtures only."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import build
import permanent_build
import panel_v2_build


class Lean(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = panel_v2_build.collect_panel_v2(permanent_build.collect_permanent(build.collect()))

    def test_command_scope_and_exec(self):
        with tempfile.TemporaryDirectory() as work:
            app = Path(work) / "app"
            (app / "configs").mkdir(parents=True)
            (app / "libs").mkdir()
            (app / ".trial").touch()
            live = Path(work) / "live"
            live.symlink_to(app)
            core = Path(work) / "CrashCore"
            core.write_text('#!/bin/sh\necho "$$ $GOMEMLIMIT $*"\n')
            core.chmod(0o700)
            def localize(script):
                return (script.replace("/tmp/ShellCrash-be6500-permanent/app", str(app))
                        .replace("/data/other_vol/ShellCrash", str(live))
                        .replace("/tmp/ShellCrash", work))
            launch = app / "libs/managed-launch.sh"
            launch.write_text(localize(self.files["libs/managed-launch.sh"].decode()))
            start = self.files["start.sh"].decode()
            command = localize(start[start.index("managed_command()"):start.index('. "$CRASHDIR"/libs/get_config.sh')])
            cfg = app / "configs/command.env"
            original = 'COMMAND="$TMPDIR/CrashCore -d $BINDIR -f $TMPDIR/config.yaml"\n'
            cfg.write_text(original)
            def run():
                subprocess.run(["sh","-c",command,"test","start"],check=True,
                               env=dict(os.environ, CRASHDIR=str(live)),capture_output=True)
            run()
            self.assertEqual(cfg.read_text(), original)
            (app / ".permanent-managed").touch()
            run()
            self.assertIn("managed-launch.sh", cfg.read_text())
            first = cfg.stat().st_ino
            run()
            self.assertEqual(first, cfg.stat().st_ino)
            for limit in ("", "112MiB"):
                proc = subprocess.Popen(["sh","-c",'. "$1"; exec $COMMAND',"mock",str(cfg)],
                                        env=dict(os.environ,GOMEMLIMIT=limit),stdout=subprocess.PIPE,text=True)
                output = proc.communicate(timeout=3)[0].strip()
                self.assertEqual(output, f"{proc.pid} {limit or '96MiB'} -d {live} -f {work}/config.yaml")
            cfg.write_text("CUSTOM=1\n")
            run()
            self.assertEqual(cfg.read_text(),"CUSTOM=1\n")

    def test_cron_no_reinstall(self):
        with tempfile.TemporaryDirectory() as work:
            cron = self.files["libs/set_cron.sh"].decode().replace('/tmp/ShellCrash-cron.', './mock-cron.')
            script = 'set -e\ncrond() { touch discovery; }\n' + cron + '''
croncheck() { return 0; }
cronload() { echo keep; }
cronadd() { cp "$1" installed; }
cronupdate cat
[ ! -e installed ] && [ ! -e discovery ] || exit 1
cronupdate awk '{print} END{print "new"}'
'''
            subprocess.run(["sh","-c",script],cwd=work,check=True)
            self.assertEqual(Path(work,"installed").read_text(),"keep\nnew\n")

    def test_managed_cli(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            for directory in ("configs","libs","menus"):
                (root/directory).mkdir()
            (root/"menu.sh").write_bytes(self.files["menu.sh"])
            (root/"configs/ShellCrash.cfg").write_text("mock=1\n")
            (root/"libs/get_config.sh").write_text(":\n")
            (root/"menus/6_core_config.sh").write_text('set_core_config() { echo direct; }\ndirect_command() { echo "$1"; }\n')
            (root/"start.sh").write_text('#!/bin/sh\necho "$1"\n')
            (root/"start.sh").chmod(0o700)
            for args,expected in [([], "direct"),(["6"],"direct"),(["profile","status"],"status"),
                                  (["-s","restart"],"restart"),(["profile"],None),(["-u"],None)]:
                r = subprocess.run(["sh","menu.sh",*args],cwd=work,capture_output=True,text=True)
                self.assertEqual(r.returncode, 2 if expected is None else 0)
                self.assertEqual(r.stdout.strip(),expected or "")

    def test_startup_contract(self):
        for path in ("menus/task_cmd.sh","task_chs.list","fake_ip_filter.list","servers_chs.list",
                     "clash_providers.list","lang/chs/task_cmd.lang","starts/start_legacy_wd.sh"):
            self.assertIn(path,self.files)
        self.assertNotIn(b"netstat",self.files["libs/get_config.sh"])
        self.assertIn(b"netstat",self.files["menus/6_core_config.sh"])
        self.assertNotIn(b"sleep 5",self.files["starts/afstart.sh"])
        self.assertEqual(self.files["starts/bfstart.sh"].count(b"direct_select boot"),1)


if __name__ == "__main__":
    unittest.main()

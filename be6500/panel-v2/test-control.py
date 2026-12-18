#!/usr/bin/env python3
"""Synthetic panel CGI and managed controller tests; stub curl opens no sockets."""
import json
import os
import shlex
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SRC = Path(__file__).resolve().parent
SHELL = shlex.split(os.environ.get("TEST_SHELL", "sh"))
SECRET = "not-a-real-controller-credential"

CURL = r'''
import json, os, sys
from pathlib import Path
d = Path(os.environ["SC_TEST_DIR"])
argv = sys.argv[1:]
assert all(os.environ["SC_SECRET"] not in v for v in argv)
assert sys.stdin.read() == "Authorization: Bearer " + os.environ["SC_SECRET"] + "\n"
assert argv[0] == "-q" and argv[argv.index("--noproxy")+1] == "*"
assert argv[argv.index("--proto")+1] == "=http" and "-L" not in argv
assert argv[argv.index("-H")+1] == "@-"
method = argv[argv.index("-X")+1]
url = argv[-1]
assert url in ["http://127.0.0.1:9999/configs", "http://127.0.0.1:9999/version"]
with (d/"calls").open("a") as f: f.write(method+" "+url.rsplit("/",1)[-1]+"\n")
state = d/"current"
scenario = os.environ.get("SC_SCENARIO")
if method == "PATCH":
    assert url.endswith("/configs")
    body = json.loads(argv[argv.index("--data-binary")+1])
    if scenario == "patch_reject":
        print(os.environ["SC_SECRET"])
        sys.exit(22)
    if scenario != "readback_mismatch":
        state.write_text(body["mode"])
    sys.exit(0)
assert method == "GET"
if url.endswith("/configs"):
    if scenario == "bad_config_json":
        print('{"mode":')
        sys.exit(0)
    print(json.dumps({"mode":state.read_text(), "secret":os.environ["SC_SECRET"]}))
else:
    print(json.dumps({"version": "v1.19.17" if scenario != "bad_version" else '"<unsafe>"', "meta":True,
                      "should_never_echo":os.environ["SC_SECRET"]}))
'''

class Control(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        (self.dir/"libs").mkdir()
        shutil.copyfile(SRC/"control.lua", self.dir/"libs/panel-v2-control.lua")
        curl = self.dir/"curl"
        curl.write_text("#!/usr/bin/env python3\n"+CURL)
        curl.chmod(0o700)
        self.current = self.dir/"current"
        self.current.write_text("rule")
        self.env = dict(os.environ, PATH=str(self.dir)+":"+os.environ["PATH"], SC_TEST_DIR=str(self.dir),
                        SC_SECRET=SECRET, SC_LOCK="yes", SC_PORT="9999")

    def run_control(self, op, payload=""):
        script = '''
set -eu
CRASHDIR=$SC_TEST_DIR
db_port=$SC_PORT
secret=$SC_SECRET
permanent_with_lock() {
    printf 'lock\\n' >> "$SC_TEST_DIR/lock"
    [ "$SC_LOCK" = yes ] || return 1
    "$@"
}
. "$1"
permanent_panel_control "$2"
'''
        r = subprocess.run(SHELL+["-c",script,"control-test",str(SRC/"control.sh"),op],
                           input=payload,capture_output=True,text=True,env=self.env)
        self.assertNotIn(SECRET,r.stdout+r.stderr)
        return r

    def calls(self):
        f = self.dir/"calls"
        return f.read_text().splitlines() if f.is_file() else []

    def test_mode_and_version_strip_raw_fields(self):
        mode=self.run_control("mode")
        version=self.run_control("core-version")
        self.assertEqual((mode.returncode,mode.stdout.strip()),(0,'{"mode":"rule"}'))
        self.assertEqual((version.returncode,version.stdout.strip()),(0,'{"version":"v1.19.17"}'))
        self.assertEqual(self.calls(),["GET configs","GET version"])
        self.assertEqual((self.dir/"lock").read_text(),"lock\nlock\n")

    def test_patch_only_mode_and_verifies_readback(self):
        switched=self.run_control("set-mode","global\n")
        self.assertEqual((switched.returncode,switched.stdout.strip()),(0,'{"mode":"global"}'))
        self.assertEqual(self.calls(),["PATCH configs","GET configs"])
        self.assertEqual(self.current.read_text(),"global")

    def test_rejected_patch_never_reports_success(self):
        self.env["SC_SCENARIO"]="patch_reject"
        switched=self.run_control("set-mode","direct\n")
        self.assertNotEqual(switched.returncode,0)
        self.assertEqual(switched.stdout,"")
        self.assertEqual(self.calls(),["PATCH configs"])

    def test_mismatched_or_invalid_readback_fails(self):
        self.env["SC_SCENARIO"]="readback_mismatch"
        self.assertNotEqual(self.run_control("set-mode","direct\n").returncode,0)
        self.assertEqual(self.calls(),["PATCH configs","GET configs"])
        self.env["SC_SCENARIO"]="bad_config_json"
        self.assertNotEqual(self.run_control("mode").returncode,0)
        self.env["SC_SCENARIO"]="bad_version"
        self.assertNotEqual(self.run_control("core-version").returncode,0)

    def test_lock_failure_and_invalid_input_make_no_request(self):
        for payload in ("DIRECT\n","direct","direct\nrule\n","direct\n\n"):
            self.assertNotEqual(self.run_control("set-mode",payload).returncode,0)
        self.env["SC_LOCK"]="no"
        for op in ("mode","core-version","set-mode"):
            self.assertNotEqual(self.run_control(op,"direct\n").returncode,0)
        self.env["SC_LOCK"]="yes"
        self.env["SC_PORT"]="99999"
        self.assertNotEqual(self.run_control("mode").returncode,0)
        self.assertEqual(self.calls(),[])

class CGI(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root=Path(tmp.name)
        web=root/"web"
        (web/"cgi-bin").mkdir(parents=True)
        self.cgi=web/"cgi-bin/profile"
        shutil.copyfile(SRC/"profile", self.cgi)
        (root/"be6500.version").write_text("synthetic")
        (root/"menu.sh").write_text("""#!/bin/sh
[ "$1" = profile ] || exit 2
case "$2" in
    set-mode) IFS= read -r m || exit 2; printf '{"mode":"%s"}\\n' "$m" ;;
    mode) echo '{"mode":"rule"}' ;;
    core-version) echo '{"version":"v1.19.17"}' ;;
    select) echo '{"result":"selected_not_saved"}' ;;
    *) exit 2 ;;
esac
""")
        self.env=dict(os.environ, REMOTE_ADDR="192.168.31.22", HTTP_HOST="192.168.31.1:9998",
                      HTTP_ORIGIN="http://192.168.31.1:9998", REQUEST_METHOD="POST",
                      CONTENT_TYPE="application/x-shellcrash", DOCUMENT_ROOT=str(web))

    def call(self, command, body="", **env):
        rr=subprocess.run(SHELL+[str(self.cgi)],input=body.encode(),check=True,capture_output=True,
                          env=dict(self.env, QUERY_STRING=command, CONTENT_LENGTH=str(len(body.encode())), **env))
        headers, value=rr.stdout.split(b"\r\n\r\n",1)
        return int(headers.split(b" ",2)[1]),json.loads(value)

    def test_post_contract_and_legacy_response(self):
        self.assertEqual(self.call("mode"),(200,{"mode":"rule"}))
        self.assertEqual(self.call("core-version"),(200,{"version":"v1.19.17"}))
        self.assertEqual(self.call("set-mode","global\n"),(200,{"mode":"global"}))
        self.assertEqual(self.call("select","a\nb\n"),(200,{"result":"selected_not_saved"}))

    def test_wrong_body_and_origin_guard(self):
        for payload in ("","global","Global\n","global\n\n","global\nextra","global\0\n"):
            self.assertEqual(self.call("set-mode",payload)[0],400)
        self.assertEqual(self.call("mode","x\n")[0],400)
        self.assertEqual(self.call("core-version","x\n")[0],400)
        self.assertEqual(self.call("set-mode","rule\n",HTTP_ORIGIN="https://foreign.invalid")[0],403)
        self.assertEqual(self.call("set-mode","rule\n",REMOTE_ADDR="10.0.0.1")[0],403)
        self.assertEqual(self.call("mode",HTTP_HOST="foreign.invalid")[0],403)
        self.assertEqual(self.call("core-version",REQUEST_METHOD="GET")[0],403)
        self.assertEqual(self.call("mode",CONTENT_TYPE="application/json")[0],403)

if __name__ == "__main__":
    if not shutil.which("lua"):
        raise SystemExit("Lua with cjson is required")
    unittest.main()

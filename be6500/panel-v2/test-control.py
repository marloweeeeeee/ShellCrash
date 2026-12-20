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
from urllib.parse import unquote, urlsplit
d = Path(os.environ["SC_TEST_DIR"])
argv = sys.argv[1:]
assert all(os.environ["SC_SECRET"] not in v for v in argv)
assert sys.stdin.read() == "Authorization: Bearer " + os.environ["SC_SECRET"] + "\n"
assert argv[0] == "-q" and argv[argv.index("--noproxy")+1] == "*"
assert argv[argv.index("--proto")+1] == "=http" and "-L" not in argv
assert argv[argv.index("-H")+1] == "@-"
method = argv[argv.index("-X")+1]
url = argv[-1]
parts = urlsplit(url)
assert parts.scheme == "http" and parts.netloc == "127.0.0.1:9999" and not parts.query and not parts.fragment
resource = parts.path[1:]
if resource.startswith("providers/rules"):
    with (d/"calls").open("a") as f: f.write(method+" "+resource+"\n")
    providers = json.loads((d/"providers").read_text())
    if method == "GET":
        assert resource == "providers/rules"
        print(json.dumps({"providers":providers}))
        sys.exit(0)
    assert method == "PUT" and "--data-binary" not in argv and "-f" not in argv
    assert argv[argv.index("--output")+1] == "/dev/null"
    assert argv[argv.index("--write-out")+1] == "%{http_code}"
    assert argv[argv.index("--max-time")+1] == "25"
    assert resource.startswith("providers/rules/")
    tail = resource[len("providers/rules/"):]
    assert "/" not in tail
    provider = providers[unquote(tail)]
    assert provider["vehicleType"] == "HTTP"
    if provider.get("mock_status") == "timeout":
        sys.exit(28)
    print(provider.get("mock_status", 204), end="")
    sys.exit(0)
assert resource in ("configs", "version")
with (d/"calls").open("a") as f: f.write(method+" "+resource+"\n")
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
        (self.dir/"configs").mkdir()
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
direct_now() {
    if [ "${SC_BUDGET:-}" = partial ] && grep -qs '^PUT ' "$SC_TEST_DIR/calls"; then
        echo 151
    elif [ "${SC_BUDGET:-}" = low ] && [ -f "$SC_TEST_DIR/clock" ]; then
        echo 151
    else
        : > "$SC_TEST_DIR/clock"
        echo 100
    fi
}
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

    def fixture_providers(self, providers):
        fields = {"ruleCount":123,"updatedAt":"2026-01-02T03:04:05.123+08:00",
                  "type":"Rule","vehicleType":"HTTP","format":"MrsRule",
                  "url":"https://fixture.invalid/not-for-output", "payload":[SECRET]}
        (self.dir/"providers").write_text(json.dumps(dict(
            (name, dict(fields, name=name, **override))
            for name,override in providers.items())))

    def test_rules_inventory_exact_fields_and_update_eligibility(self):
        self.fixture_providers({"HTTP mrs":{}, "file":{"vehicleType":"File"},
                                "yaml":{"format":"YamlRule"}, "inline":{"vehicleType":"Inline"}})
        result=self.run_control("rules")
        self.assertEqual(result.returncode,0,result.stderr)
        out=json.loads(result.stdout)["rules"]
        self.assertEqual({v["name"] for v in out if v["updatable"]},{"HTTP mrs","yaml"})
        for item in out:
            self.assertEqual(set(item),{"name","ruleCount","updatedAt","updatable"})
        self.assertNotIn("fixture.invalid",result.stdout)
        self.assertEqual(self.calls(),["GET providers/rules"])

    def test_batch_keeps_503_failed_continues_and_stops_on_timeout(self):
        self.fixture_providers({"01组 /?%":{}, "02 failure":{"mock_status":503},
                                "03 ok":{}, "04 timeout":{"mock_status":"timeout"},
                                "05 not tried":{}, "06 file":{"vehicleType":"File"},
                                "07 text":{"format":"TextRule"}})
        result=self.run_control("update-rules")
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertEqual(json.loads(result.stdout),{"updated":["01组 /?%","03 ok"],
            "failed":["02 failure"],"uncertain":["04 timeout"],
            "skipped":["05 not tried","06 file","07 text"],"skipReasons":["blocked","unsupported","blocked"]})
        self.assertEqual(self.calls(),["GET providers/rules",
            "PUT providers/rules/01%E7%BB%84%20%2F%3F%25", "PUT providers/rules/02%20failure",
            "PUT providers/rules/03%20ok", "PUT providers/rules/04%20timeout"])

    def test_unexpected_200_not_a_success_and_no_retry(self):
        self.fixture_providers({"A":{"mock_status":200}, "B":{}})
        r=self.run_control("update-rules")
        self.assertEqual(json.loads(r.stdout),{"updated":[],"failed":[],"uncertain":["A"],"skipped":["B"],"skipReasons":["blocked"]})
        self.assertEqual(self.calls(),["GET providers/rules","PUT providers/rules/A"])

    def test_rule_budget_limit_does_not_start_unbounded_requests(self):
        names=[f"{n:02}" for n in range(32)]
        self.fixture_providers({name:{"format":["MrsRule","YamlRule","TextRule"][i%3]} for i,name in enumerate(names)})
        r=self.run_control("update-rules")
        self.assertEqual(json.loads(r.stdout)["updated"],names)
        self.assertEqual(json.loads(r.stdout)["skipped"],[])
        self.assertEqual(self.calls(),["GET providers/rules"]+["PUT providers/rules/"+n for n in names])
        (self.dir/"calls").unlink()
        self.env["SC_BUDGET"]="low"
        (self.dir/"clock").unlink()
        r=self.run_control("update-rules")
        self.assertEqual(json.loads(r.stdout)["skipReasons"],["budget"]*32)
        self.assertEqual(self.calls(),["GET providers/rules"])

    def test_resume_after_budget(self):
        self.fixture_providers({name:{} for name in "ABCD"})
        self.env["SC_BUDGET"]="partial"
        r=json.loads(self.run_control("update-rules").stdout)
        self.assertEqual(r["updated"],["A"])
        self.assertEqual(r["skipReasons"],["budget"]*3)
        del self.env["SC_BUDGET"]
        self.assertEqual(json.loads(self.run_control("update-rules").stdout)["updated"],list("BCDA"))

    def test_resume_after_uncertain_request(self):
        self.fixture_providers({"A":{},"B":{"mock_status":"timeout"},"C":{},"D":{}})
        self.assertEqual(json.loads(self.run_control("update-rules").stdout)["skipped"],["C","D"])
        self.fixture_providers({name:{} for name in "ABCD"})
        self.assertEqual(json.loads(self.run_control("update-rules").stdout)["updated"],list("CDAB"))
        self.assertFalse((self.dir/"configs/.rules-next").exists())

    def test_unsafe_provider_name_or_lock_rejected_without_put(self):
        self.fixture_providers({"..":{}})
        self.assertNotEqual(self.run_control("update-rules").returncode,0)
        self.assertEqual(self.calls(),["GET providers/rules"])
        self.env["SC_LOCK"]="no"
        self.assertNotEqual(self.run_control("update-rules").returncode,0)
        self.assertEqual(self.calls(),["GET providers/rules"])

    def test_empty_batch_has_json_arrays(self):
        self.fixture_providers({})
        result=self.run_control("update-rules")
        self.assertEqual((result.returncode,json.loads(result.stdout)),
                         (0,{"updated":[],"failed":[],"uncertain":[],"skipped":[]}))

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
    pin|unpin) printf '{"result":"%s"}' "$2" ;;
    overview) echo '{"status":{"running":true},"groups":[],"pins":{},"delays":{}}' ;;
    info) echo '{"rss":41000}' ;;
    set-mode) IFS= read -r m || exit 2; printf '{"mode":"%s"}\\n' "$m" ;;
    mode) echo '{"mode":"rule"}' ;;
    core-version) echo '{"version":"v1.19.17"}' ;;
    core-check) echo '{"current":"v1.19.17","channel":"stable","official":"v1.19.18","status":"update_available"}' ;;
    rules) echo '{"rules":[]}' ;;
    update-rules) echo '{"updated":["one"],"failed":[],"skipped":["two"],"skipReasons":["budget"],"uncertain":[]}' ;;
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

    def test_local_contract(self):
        manager=self.cgi.parent/"mock"
        manager.write_text('test "$2" = "$(wc -c)" || exit 21')
        self.cgi.write_text(self.cgi.read_text().replace("/data/shellcrash-be6500/permanent.sh",str(manager)))
        for op,body in (("upload-config","测"*2000),("set-subscription","https://demo.invalid/private")):
            self.assertEqual(self.call(op,body),(200,{"result":"applied"}))
            self.assertEqual(self.call(op,body,HTTP_ORIGIN="https://foreign.invalid")[0],403)
            self.assertEqual(self.call(op,body,REQUEST_METHOD="GET")[0],403)
        self.assertEqual(self.call("upload-config","a"*262145)[0],400)
        for op in ("refresh","apply","rollback"):
            self.assertEqual(self.call(op)[0],400)

    def test_dashboard_contract(self):
        self.assertEqual(self.call("info"),(200,{"rss":41000}))
        self.assertTrue(self.call("overview")[1]["status"]["running"])
        for op in ("pin","unpin"):
            data="AI 专线\nLA 1\n"
            self.assertEqual(self.call(op,data),(200,{"result":op}))
            self.assertEqual(self.call(op,data+"extra")[0],400)
            self.assertEqual(self.call(op,data,HTTP_ORIGIN="https://foreign.invalid")[0],403)
            self.assertEqual(self.call(op,data,REQUEST_METHOD="GET")[0],403)
        self.assertEqual(self.call("overview","x")[0],400)

    def test_post_contract_and_legacy_response(self):
        self.assertEqual(self.call("mode"),(200,{"mode":"rule"}))
        self.assertEqual(self.call("core-version"),(200,{"version":"v1.19.17"}))
        self.assertEqual(self.call("core-check"),
                         (200,{"current":"v1.19.17","channel":"stable","official":"v1.19.18","status":"update_available"}))
        self.assertEqual(self.call("set-mode","global\n"),(200,{"mode":"global"}))
        self.assertEqual(self.call("select","a\nb\n"),(200,{"result":"selected_not_saved"}))
        self.assertEqual(self.call("rules"),(200,{"rules":[]}))
        self.assertEqual(self.call("update-rules"),(200,{"updated":["one"],"failed":[],"skipped":["two"],"skipReasons":["budget"],"uncertain":[]}))

    def test_wrong_body_and_origin_guard(self):
        for payload in ("","global","Global\n","global\n\n","global\nextra","global\0\n"):
            self.assertEqual(self.call("set-mode",payload)[0],400)
        self.assertEqual(self.call("mode","x\n")[0],400)
        self.assertEqual(self.call("rules","x\n")[0],400)
        self.assertEqual(self.call("update-rules","example\n")[0],400)
        self.assertEqual(self.call("update-rules",HTTP_ORIGIN="https://foreign.invalid")[0],403)
        self.assertEqual(self.call("core-version","x\n")[0],400)
        self.assertEqual(self.call("core-check","https://external.invalid\n")[0],400)
        self.assertEqual(self.call("set-mode","rule\n",HTTP_ORIGIN="https://foreign.invalid")[0],403)
        self.assertEqual(self.call("set-mode","rule\n",REMOTE_ADDR="10.0.0.1")[0],403)
        self.assertEqual(self.call("mode",HTTP_HOST="foreign.invalid")[0],403)
        self.assertEqual(self.call("core-version",REQUEST_METHOD="GET")[0],403)
        self.assertEqual(self.call("core-check",HTTP_ORIGIN="https://foreign.invalid")[0],403)
        self.assertEqual(self.call("mode",CONTENT_TYPE="application/json")[0],403)

if __name__ == "__main__":
    if not shutil.which("lua"):
        raise SystemExit("Lua with cjson is required")
    unittest.main()

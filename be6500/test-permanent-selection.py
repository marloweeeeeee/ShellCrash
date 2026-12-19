#!/usr/bin/env python3
"""Synthetic controller contract; curl is stubbed and opens no sockets."""
import json
import os
import shlex
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

HELPER = Path(__file__).resolve().parent / "permanent-selection.sh"
SECRET = "synthetic-auth-not-for-argv"
GROUP = "组 / 100%?"
NODE = "节点 <B>"

CURL = r'''
import json, os, sys
from pathlib import Path
from urllib.parse import unquote, urlsplit
d = Path(os.environ["SC_SELECTOR_FIXTURE"])
argv = sys.argv[1:]
secret = os.environ["SC_SELECTOR_SECRET"]
assert all(secret not in x for x in argv)
assert sys.stdin.read() == "Authorization: Bearer " + secret + "\n"
assert argv[0] == "-q" and argv[argv.index("--noproxy")+1] == "*"
assert not any(x in argv for x in ["-L", "--location"])
parts = urlsplit(argv[-1])
assert parts.netloc == "127.0.0.1:9876" and not parts.query and not parts.fragment
path = parts.path
calls = d / "calls"
with calls.open("a") as f: f.write(argv[argv.index("-X")+1]+" "+path+"\n")
p = d / "proxies"
proxies = json.loads(p.read_text())
if path == "/proxies" and "GET" in argv:
    print(json.dumps({"proxies": proxies}))
    sys.exit(0)
assert path.startswith("/proxies/") and "/" not in path[len("/proxies/"):]
g = unquote(path[len("/proxies/"):])
if g not in proxies:
    sys.exit(22)
if "GET" in argv:
    print(json.dumps(proxies[g]))
elif "PUT" in argv:
    n = json.loads(argv[argv.index("--data-binary")+1])["name"]
    assert n in proxies[g]["all"]
    if g != "not_applied":
        proxies[g]["now"] = n
        p.write_text(json.dumps(proxies))
else: sys.exit(2)
'''

class Selector(unittest.TestCase):
    def setUp(self):
        self.test = tempfile.TemporaryDirectory(prefix="sc-selection-test.", dir="/tmp")
        self.addCleanup(self.test.cleanup)
        self.state = Path(self.test.name)
        self.fixture = self.state / "fixture"
        self.fixture.mkdir()
        self.bin = self.state / "bin"
        self.bin.mkdir()
        path = self.bin / "curl"
        path.write_text("#!/usr/bin/env python3\n" + CURL)
        path.chmod(0o700)
        self.env = dict(os.environ, SC_SELECTOR_FIXTURE=str(self.fixture),
                        SC_SELECTOR_SECRET=SECRET, PATH=str(self.bin)+":"+os.environ["PATH"])
        self.out = self.state / "groups.v1"

    def setup_proxies(self, **kwargs):
        self.proxies = self.fixture / "proxies"
        self.proxies.write_text(json.dumps(kwargs))

    def selection(self, op, group=None, node=None, ok=True):
        cmd = shlex.split(os.environ.get("TEST_SHELL", "sh")) + [str(HELPER),op,"9876",str(self.state)]
        lines = [SECRET] if group is None else [SECRET,group,node]
        result = subprocess.run(cmd, input="\n".join(lines)+"\n", text=True,
                                env=self.env, capture_output=True)
        self.assertEqual(result.returncode, 0 if ok else 1, result.stdout+result.stderr)
        self.assertNotIn(SECRET, result.stdout+result.stderr)
        return result.stdout

    def set_state(self, value, mode=0o600):
        self.out.write_text(value)
        self.out.chmod(mode)

    def test_capture_allowlist_and_once(self):
        s={"type":"Selector","all":[NODE,"fallback"],"now":NODE,"token":"never-store-token"}
        self.setup_proxies(**{GROUP:s,"hide":dict(s,hidden=True),"invalid-current":dict(s,now="oops"),
                              "other":dict(s,type="URLTest"),"a\tb":s})
        self.assertIn("selection=captured",self.selection("capture"))
        self.assertEqual(self.out.read_text(),"SC1\n"+GROUP+"\t"+NODE+"\n")
        self.assertEqual((self.out.stat().st_mode & 0o777),0o600)
        self.setup_proxies(**{GROUP:dict(s,now="fallback")})
        self.assertIn("already_present",self.selection("capture"))
        self.assertIn(NODE,self.out.read_text())

    def test_restore_match_and_verify(self):
        self.set_state("SC1\n"+GROUP+"\t"+NODE+"\nmissing\tx\nnot_applied\tx\nhidden\tx\nkeep\tx\n")
        a={"type":"Selector","all":["x","y"],"now":"y"}
        self.setup_proxies(**{GROUP:dict(a,all=[NODE,"y"]),"not_applied":a,
                              "keep":dict(a,now="x"),"hidden":dict(a,hidden=True)})
        out=self.selection("restore")
        self.assertIn("confirmed=2",out)
        self.assertIn("skipped=3",out)
        self.assertNotIn(GROUP,out)
        calls=(self.fixture/"calls").read_text()
        self.assertIn("PUT /proxies/%E7%BB%84%20%2F%20100%25%3F",calls)
        self.assertNotIn("PUT /proxies/missing",calls)
        self.assertNotIn("PUT /proxies/keep",calls)

    def test_restore_prefers_pinned_choice_after_downgrade(self):
        self.set_state("SC1\n"+GROUP+"\tfallback\n")
        (self.state/"pins.v1").write_text(json.dumps({GROUP:NODE}))
        self.setup_proxies(**{GROUP:{"type":"Selector","all":[NODE,"fallback"],"now":NODE}})
        self.assertIn("confirmed=1",self.selection("restore"))
        self.assertNotIn("PUT ",(self.fixture/"calls").read_text())

    def test_record_keeps_others_and_failed_verification_keeps_bytes(self):
        self.set_state("SC1\nother\tanother\n")
        self.setup_proxies(**{GROUP:{"type":"Selector","all":[NODE,"fallback"],"now":NODE}})
        self.assertIn("recorded", self.selection("record",GROUP,NODE))
        previous=self.out.read_bytes()
        self.assertIn("other\tanother\n",previous.decode())
        self.assertIn("selection_not_confirmed", self.selection("record",GROUP,"fallback",ok=False))
        self.assertEqual(self.out.read_bytes(),previous)
        self.assertFalse((self.state/".groups.v1.next").exists())

    def test_publish_failure_preserves_bytes_and_cleans(self):
        self.set_state("SC1\nother\tanother\n")
        previous=self.out.read_bytes()
        self.setup_proxies(**{GROUP:{"type":"Selector","all":[NODE],"now":NODE}})
        self.env["SC_SELECTION_TEST_RENAME_REFUSE"]="yes"
        self.assertIn("selection_publish_failed", self.selection("record",GROUP,NODE,ok=False))
        self.assertEqual(self.out.read_bytes(),previous)
        self.assertFalse((self.state/".groups.v1.next").exists())

    def test_invalid_state_not_read_as_choices(self):
        self.set_state("SC1\nname\tchoice\nname\tchoice\n")
        self.assertIn("invalid_selection_state",self.selection("restore",ok=False))
        self.assertFalse((self.fixture/"calls").exists())
        self.setup_proxies(**{GROUP:{"type":"Selector","all":[NODE],"now":NODE}})
        self.assertIn("recorded",self.selection("record",GROUP,NODE))
        self.assertEqual(self.out.read_text(),"SC1\n"+GROUP+"\t"+NODE+"\n")

    def test_refuse_symlink_or_unsafe_mode(self):
        target = self.state / "target"
        target.write_text("not touched")
        self.out.symlink_to(target)
        self.assertIn("unsafe_selection_file",self.selection("restore",ok=False))
        self.assertEqual(target.read_text(),"not touched")
        self.out.unlink()
        self.set_state("SC1\n",0o644)
        self.assertIn("unsafe_selection_file",self.selection("restore",ok=False))

if __name__ == "__main__":
    if not shutil.which("lua"):
        raise SystemExit("Lua with cjson is required")
    unittest.main()

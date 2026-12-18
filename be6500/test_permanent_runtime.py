"""Test the managed archive's real profile update integration with fixtures."""
import hashlib
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest

import build
import permanent_build

SHELL = shlex.split(os.getenv("TEST_SHELL", "sh"))
# Rebuilt from the deployed LAN baseline (7be6e9e), not the earlier
# loopback-only trial archive. Keep both build paths reproducible.
BASELINE = "0feb75c1a9b960c811e0c26e1506b98a6e65d3bfa5b1e96c032ab5aa0213c02b"
LAN_PERMANENT_BASELINE = "82173bed1a92542b484e796961aa4255f34b7dd8bea216663843ae5c39046701"
PROFILE = (build.ROOT / "be6500/router.example.yaml").read_text()


class PermanentRuntime(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.preview = build.collect()
        cls.managed = permanent_build.collect_permanent(cls.preview)

    def test_archive_boundary(self):
        self.assertEqual(set(self.preview) | {"be6500-permanent.abi"}, set(self.managed))
        self.assertEqual(self.managed["be6500-permanent.abi"], b"1\n")
        self.assertEqual({path for path in self.preview if self.preview[path] != self.managed[path]}, {
            "be6500.version", "menus/6_core_config.sh", "web/cgi-bin/profile", "web/app.js",
        })
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            original = build.OUT
            try:
                build.OUT = out
                build.build()
                build.build(permanent=True)
                first = (out / permanent_build.NAME).read_bytes()
                self.assertEqual(hashlib.sha256(first).hexdigest(), LAN_PERMANENT_BASELINE)
                build.build(permanent=True)
                self.assertEqual((out / permanent_build.NAME).read_bytes(), first)
                self.assertEqual(hashlib.sha256((out / build.NAME).read_bytes()).hexdigest(), BASELINE)
                self.assertIn(BASELINE, (out / "trial.sh").read_text())
            finally:
                build.OUT = original

    def test_guards_and_index_rollback(self):
        # Path mapping is confined to this test fixture. The distributable code
        # still hard-codes its actual paths and has no test override switch.
        payload = self.managed["menus/6_core_config.sh"].decode()
        for mode in ("unmanaged", "lifecycle_busy", "wrong_bind", "low_space",
                     "low_space_after_reclaim", "low_space_before_start",
                     "low_space_before_publish", "ok"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                live, runtime, mu = root/"live", root/"runtime", root/"lifecycle-lock"
                runtime.mkdir()
                mapped = (payload.replace("/data/other_vol/ShellCrash", str(live))
                          .replace("/tmp/ShellCrash", str(runtime))
                          .replace("/tmp/sc-trial.lock", str(mu)))
                lib = root/"managed.sh"
                lib.write_text(mapped)
                base = live/"configs/direct"
                for name in ("a", "b", "c"):
                    slot = base/name
                    slot.mkdir(parents=True)
                    (slot/"config.yaml").write_text(PROFILE + f"# {name}\n")
                    (slot/"url").write_text("https://fixture.invalid/initial\n")
                (root/"candidate").write_text(PROFILE + "# candidate\n")
                active = base/"active"
                active.write_text("a\nb\n100\n")
                if mode != "unmanaged":
                    (live/".permanent-managed").touch()
                if mode == "lifecycle_busy":
                    mu.mkdir()
                core = live/"CrashCore.raw"
                core.write_text("#!/bin/sh\n[ \"$1\" = -t ]\n")
                core.chmod(0o700)
                (live/"start.sh").write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "$EVENTS"\n')
                (live/"start.sh").chmod(0o700)
                initial = {(s, f): (base/s/f).read_bytes()
                           for s in ("a", "b") for f in ("config.yaml", "url")}
                script = r'''
CRASHDIR=$1 TMPDIR=$2 BINDIR=$1 mode=$3
export EVENTS="$PWD/events"
crashcore=meta
pidof() { return 0; }
curl() {
    cat >/dev/null
    while [ "$1" != -o ]; do shift; done
    command cp candidate "$2"
}
. ./managed.sh
direct_preflight() { return 0; }
direct_start() {
    [ -d "$PWD/lifecycle-lock" ] && [ -d "$TMPDIR/direct.lock" ] || return 1
    printf '%s\n' start >> "$EVENTS"
}
permanent_slots() {
    [ -d "$PWD/lifecycle-lock" ] || return 1
    [ "$2" = "$CRASHDIR/configs/direct" ] || return 1
    printf '%s\n' "$1" >> guards
    case "$mode:$1" in
        wrong_bind:bound|low_space:before-write|low_space_before_start:before-index) return 1 ;;
        low_space_after_reclaim:before-write)
            [ "$(grep -c '^before-write$' guards)" -lt 2 ] ;;
        low_space_before_publish:before-index)
            [ "$(grep -c '^before-index$' guards)" -lt 2 ] ;;
        *) return 0 ;;
    esac
}
direct_apply 'https://fixture.invalid/?SYNTH_TOKEN=does-not-leak'
'''
                result = subprocess.run(SHELL + ["-c", script, "test", str(live), str(runtime), mode],
                                        cwd=root, capture_output=True, text=True, timeout=8)
                self.assertEqual(result.returncode == 0, mode == "ok", result.stdout + result.stderr)
                self.assertNotIn("SYNTH_TOKEN", result.stdout + result.stderr)
                self.assertEqual(mu.exists(), mode == "lifecycle_busy")
                self.assertFalse((runtime/"direct.lock").exists())
                self.assertEqual(active.read_text().splitlines()[:2],
                                 ["c", "a"] if mode == "ok" else ["a", "b"])
                for (name, f), data in initial.items():
                    self.assertEqual((base/name/f).read_bytes(), data)
                if mode in ("unmanaged", "lifecycle_busy", "wrong_bind", "low_space"):
                    self.assertTrue((base/"c/config.yaml").read_text().endswith("# c\n"))
                if mode == "low_space_before_publish":
                    self.assertEqual((root/"events").read_text().splitlines(), ["start", "stop", "start"])
                elif mode == "ok":
                    self.assertEqual((root/"guards").read_text().splitlines(),
                                     ["bound", "before-write", "before-write", "before-index", "before-index"])
                else:
                    self.assertFalse((root/"events").exists())


    def test_selection_runtime_and_persistence_are_reported_separately(self):
        payload = self.managed["menus/6_core_config.sh"].decode()
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            live, runtime, mu = root/"live", root/"runtime", root/"lifecycle-lock"
            live.mkdir()
            runtime.mkdir()
            (live/".permanent-managed").touch()
            (root/"managed.sh").write_text(
                payload.replace("/data/other_vol/ShellCrash", str(live))
                .replace("/tmp/ShellCrash", str(runtime)).replace("/tmp/sc-trial.lock", str(mu)))
            script = r'''
CRASHDIR=$1 TMPDIR=$2 mode=$3 db_port=9999 secret=fixture-only
. ./managed.sh
permanent_slots() { [ -d "$PWD/lifecycle-lock" ] && [ "$1" = bound ]; }
direct_api() { printf '{}'; }
lua() {
    cat >/dev/null
    case "$2" in
        select) printf '%s\n' fake-group '{"name":"fake-node"}' ;;
        verify) [ "$mode" != unverified ] && printf '%s\n' ok ;;
    esac
}
curl() { cat >/dev/null; [ -d "$PWD/lifecycle-lock" ]; }
permanent_record_selection() {
    [ -d "$PWD/lifecycle-lock" ] && [ "$group:$node" = 'fake-group:fake-node' ] || exit 1
    printf '%s\n' called >> record
    [ "$mode" = saved ]
}
direct_nodes select
'''
            for mode in ("saved", "unsaved", "unverified"):
                result = subprocess.run(SHELL+["-c", script, "mock", str(live), str(runtime), mode],
                                        input="fake-group\nfake-node\n", cwd=root, capture_output=True,
                                        text=True, timeout=5)
                self.assertFalse(mu.exists())
                if mode == "unverified":
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual((root/"record").read_text().splitlines(), ["called", "called"])
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn("selected_not_saved" if mode == "unsaved" else '"selected"', result.stdout)


if __name__ == "__main__":
    unittest.main()

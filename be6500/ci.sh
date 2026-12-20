#!/bin/sh
set -eu
cd "$(dirname "$0")"
lua -e 'require("cjson")'
busybox ash -c 'PATH=/nonexistent; for t in od jq python python3 nohup hostname unshare; do
    if command -v "$t"; then echo "Use non-standalone BusyBox for restricted PATH tests" >&2; exit 1; fi
done'
for test in test-dashboard.py test-local.py test-permanent-selection.py panel-v2/test-control.py \
    test_panel_v2_build.py test-lean-runtime.py test_permanent_runtime.py test-profile-optimizer.py
do
    python3 -B "$test"
done
for test in test-compressed-core.sh test-health.sh test-service.sh test-hot-selection.sh test-permanent-slots.sh
do
    busybox ash "$test"
done
sh test-net-tune.sh
sh test-permanent.sh
python3 -B release.py ../dist/release
(cd ../dist/release && sha256sum -c SHA256SUMS)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tar -xzf ../dist/release/runtime.tar.gz -C "$tmp" web/app.js
PANEL_TEST_APP="$tmp/web/app.js" node panel-v2/test-app.js
python3 -B - <<'PY'
import re, tarfile
legacy = re.compile(rb'tv[-_ ]?bypass|192\.168\.31\.20[89]\b|e0[:-]?3e[:-]?cb[:-]?67[:-]?89[:-]?80', re.I)
for package in ('manager', 'runtime'):
    with tarfile.open('../dist/release/' + package + '.tar.gz') as archive:
        for member in archive:
            if legacy.search(member.name.encode()) or (member.isfile() and legacy.search(archive.extractfile(member).read())):
                raise SystemExit('legacy device bypass: ' + member.name)
PY

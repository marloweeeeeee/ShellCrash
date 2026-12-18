#!/bin/sh
# Only run in an isolated user + mount namespace via the Python harness.
set -eu
cd "$1"
. ./trial-functions
live=$PWD/old
base=$PWD/memory
trial=$base/app
shared=$base/shared
# Do not use the machine's actual service or router paths.
stop_live() { echo stop >> events; }
service() { echo "$1" >> events; echo started > restore-marker; }
pidof() { return 0; }

memory_ok() { return 0; }
# No fixture UI. A large sparse binary must never be copied.
truncate -s 56557692 "$live/CrashCore.raw"
archive=$2
expect_clean() {
    [ ! -e "$base" ] && ! is_mount "$base" && ! mounted
}
if (memory_ok() { return 1; }; prepare "$archive"); then exit 1; fi
expect_clean
if (cp() { return 1; }; prepare "$archive"); then exit 1; fi
expect_clean
if (stage_space() { return 1; }; prepare "$archive"); then exit 1; fi
expect_clean
dd if=/dev/zero of="$live/ruleset/big" bs=1M count=10 2>/dev/null
if prepare "$archive"; then exit 1; fi
expect_clean
rm "$live/ruleset/big"
prepare "$archive"
[ ! -e "$trial/ui" ] && [ -L "$trial/CrashCore.raw" ] || exit 1
if (readonly_bind() { return 1; }; activate); then exit 1; fi
[ ! -e events ] || exit 1
share_assets
echo 'crashcore=meta; TMPDIR=/tmp/ShellCrash; BINDIR=$live; false' > "$trial/libs/get_config.sh"
echo 'direct_apply() { [ "$BINDIR" = "$trial" ] && [ "$1" = test ] && [ -x "$BINDIR/CrashCore.raw" ]; }' > "$trial/menus/6_core_config.sh"
echo test | seed
seed() { return 0; }
[ "$live/CrashCore.raw" -ef "$trial/CrashCore.raw" ] || exit 1
if (echo forbidden >> "$trial/CrashCore.raw") 2>/dev/null; then exit 1; fi
[ "$(wc -c < "$live/CrashCore.raw")" -eq 56557692 ] || exit 1
mount -o bind "$trial" "$live"
ours || exit 1
[ -x "$live/CrashCore.raw" ] && [ -s "$live/configs/authorized_keys" ] || exit 1
restore
[ ! -e "$live/.trial" ] && ! is_mount "$shared/CrashCore.raw" || exit 1
# Exercise the EXIT trap on a failed service launch.
echo 'TMPDIR=/tmp/ShellCrash; BINDIR=$live' > "$trial/libs/get_config.sh"
echo 'direct_start() { echo failed >> invoked; return 1; }' > "$trial/menus/6_core_config.sh"
if activate; then exit 1; fi
[ "$(cat events)" = "$(printf 'stop\nstart\nstop\nstop\nstart')" ] || exit 1
[ "$(cat invoked)" = failed ] || exit 1
# Let the real direct_start reach its readiness deadline with a fake clock.
# The trial start command succeeds but may never mark the core ready.
(
    rm -f events
    mkdir "$PWD/fake-runtime"
    cp direct-functions "$trial/menus/6_core_config.sh"
    cat >> "$trial/menus/6_core_config.sh" <<'EOF'
TMPDIR=$PWD/fake-runtime
start_delay=0
sleep() { [ "$1" = 1 ] && printf '%s\n' tick >> "$PWD/timeout-ticks"; }
EOF
    printf '%s\n' '#!/bin/sh' 'printf "%s\n" "trial-$1" >> events' > "$trial/start.sh"
    chmod 755 "$trial/start.sh"
    if activate; then exit 1; fi
    [ "$(wc -l < timeout-ticks)" -eq 120 ] || exit 1
    [ "$(cat events)" = "$(printf 'stop\ntrial-start\nstop\nstart')" ] || exit 1
    [ -s restore-marker ] && ! mounted && ! is_mount "$shared/CrashCore.raw" || exit 1
)
echo 'direct_start() { echo ok >> invoked; }' > "$trial/menus/6_core_config.sh"
activate
ours && [ "$(tail -1 invoked)" = ok ] || exit 1
restore
if mounted || is_mount "$shared/CrashCore.raw"; then exit 1; fi
umount "$base"
rmdir "$base"
expect_clean

#!/bin/sh
# Tests exercise real slot I/O/budget and mock kernel mount records only.
set -eu
umask 077
LC_ALL=C
export LC_ALL
[ "$#" -le 2 ] || exit 2
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
helper=${1:-$here/permanent-slots.sh}
verifier=${2:-$here/trial-profile-verify.sh}
runner=${TEST_SHELL:-sh}
work=$(mktemp -d /tmp/sc-slots-test.XXXXXX)
trap 'rm -rf "$work"' EXIT
export SLOT_FIXTURE=$work SLOT_VERIFIER=$verifier
{
    sed '/^script=\$(readlink/,$d' "$helper"
    cat <<'RUN'
volume=$SLOT_FIXTURE/userdisk
state=$volume/shellcrash-be6500/state
slots=$state/direct
# Simulate the same-inode bind. Mount table still requires unique exact rw.
live=${TEST_LIVE:-$slots}
download=$SLOT_FIXTURE/run/direct.lock/download
mounts=$SLOT_FIXTURE/mounts
lifecycle_lock=$SLOT_FIXTURE/lifecycle.lock
selection_lock=$SLOT_FIXTURE/selection.lock
verifier=$SLOT_VERIFIER
id() { command id "$@"; }
uname() { printf '%s\n' aarch64; }
volume_guard() { [ -s "$SLOT_FIXTURE/volume-ok" ]; }
available() { cat "$SLOT_FIXTURE/free"; }
# Keep exact live UID check in production; fixtures use their real owner.
# The function body is copied after editing one architecture/UID predicate
# only; all other safety/verification paths are shared.
sync() { :; }
cp() {
    if [ -f "$SLOT_FIXTURE/copy-fails" ]; then printf 'partial' >"$2"; return 1; fi
    command cp "$@"
}
main "$@"
RUN
} | sed 's/\[ "\$uid" = 0 \] \&\& \[ "\$(uname -m)" = aarch64 \]/[ "$uid" = "$(id -u)" ] \&\& [ "$(uname -m)" = aarch64 ]/' >"$work/driver"
v=$work/userdisk
parent=$v/shellcrash-be6500
state=$parent/state
direct=$state/direct
seed=$work/sealed
new=$work/run/direct.lock/download
mkdir -m 700 "$v" "$seed"
mkdir -p "${new%/*}"
printf '%s\n' synthetic-current >"$work/orig-a"
printf '%s\n' synthetic-previous >"$work/orig-b"
printf 'a\nb\n1760000000\n' >"$seed/active"
for slot in a b; do
    mkdir -m 700 "$seed/$slot"
    cp "$work/orig-$slot" "$seed/$slot/config.yaml"
    printf 'https://example.invalid/%s?SYNTHETIC_URL_NOT_FOR_LOGS=1\n' "$slot" >"$seed/$slot/url"
done
seal=$(/bin/sh "$verifier" --seal-input "$seed")
printf '%s\n' "$seal" >"$seed/INTEGRITY"
printf '%s\n' synthetic-new >"$new"
printf 'ok\n' >"$work/volume-ok"
printf '999\n' >"$work/free"
: >"$work/mounts"
count=0
expect() {
    result=$1 pattern=$2
    shift 2
    actual=0
    out=$($runner "$work/driver" "$@" 2>&1) || actual=$?
    [ "$actual" -eq "$result" ] || { printf '%s\n' "$out"; exit 1; }
    printf '%s\n' "$out" | grep -Fx "$pattern" >/dev/null || { printf '%s\n' "$out"; exit 1; }
    if printf '%s\n' "$out" | grep -F SYNTHETIC_URL_NOT_FOR_LOGS >/dev/null; then exit 1; fi
    count=$((count+1))
}
expect 1 reason=state_not_private check
printf '530\n' >"$work/free"
expect 1 reason=insufficient_persistent_headroom import "$seed"
[ ! -e "$direct" ]
printf '999\n' >"$work/free"
: >"$work/copy-fails"
expect 1 reason=import_copy_failed import "$seed"
rm -f "$work/copy-fails"
[ ! -e "$direct" ]
set -- "$state"/.direct-import.*
[ ! -e "$1" ]
printf 'tampered\n' >"$seed/a/config.yaml"
expect 1 reason=import_snapshot_not_sealed import "$seed"
cp "$work/orig-a" "$seed/a/config.yaml"
expect 0 persistent_slots=imported import "$seed"
[ ! -e "$direct/INTEGRITY" ] && [ -e "$seed/INTEGRITY" ]
cmp -s "$seed/a/config.yaml" "$direct/a/config.yaml"
cmp -s "$seed/b/url" "$direct/b/url"
expect 1 reason=existing_slots_never_overwritten import "$seed"
expect 0 persistent_slots=verified check
expect 1 reason=persistent_bind_not_verified bound "$direct"
printf 'unexpected %s ubifs rw 0 0\n' "$direct" >"$work/mounts"
expect 1 reason=persistent_bind_not_verified bound "$direct"
printf 'ubi24:plugin %s ubifs ro 0 0\n' "$direct" >"$work/mounts"
expect 1 reason=persistent_bind_not_verified bound "$direct"
printf 'ubi24:plugin %s ubifs rw 0 0\n' "$direct" >"$work/mounts"
cat "$work/mounts" >"$work/mount-copy"
cat "$work/mount-copy" >>"$work/mounts"
expect 1 reason=persistent_bind_not_verified bound "$direct"
mv "$work/mount-copy" "$work/mounts"
expect 0 persistent_slots=verified bound "$direct"
expect 1 reason=writes_to_protected_slot_refused before-write "$direct" "$new" 64 a
expect 1 reason=writes_to_protected_slot_refused before-write "$direct" "$new" 64 b
expect 1 reason=invalid_candidate_url_size before-write "$direct" "$new" 4097 c
expect 1 reason=candidate_not_in_update_tmpfs before-write "$direct" "$seed/a/config.yaml" 64 c
printf '549\n' >"$work/free"
expect 1 reason=insufficient_persistent_headroom before-write "$direct" "$new" 64 c
printf '550\n' >"$work/free"
expect 0 required_kib=550 before-write "$direct" "$new" 64 c
# Exercise actual payload arithmetic, not the nominal 2 MiB per-file cap.
dd if=/dev/zero of="$new" bs=1024 count=11 2>/dev/null
printf '569\n' >"$work/free"
expect 1 reason=insufficient_persistent_headroom before-write "$direct" "$new" 64 c
printf '570\n' >"$work/free"
expect 0 required_kib=570 before-write "$direct" "$new" 64 c
printf '%s\n' synthetic-new >"$new"
printf '545\n' >"$work/free"
expect 1 reason=insufficient_persistent_headroom before-index "$direct"
printf '546\n' >"$work/free"
expect 0 persistent_slots=verified before-index "$direct"
printf '999\n' >"$work/free"
mkdir -m 700 "$direct/c"
: >"$direct/c/url.new"
expect 0 persistent_slots=verified before-write "$direct" "$new" 64 c
rm -f "$direct/c/url.new"
ln -s "$direct/a/url" "$direct/c/url.new"
expect 1 reason=invalid_candidate_file before-write "$direct" "$new" 64 c
rm -f "$direct/c/url.new"
mv "$direct/a/config.yaml" "$direct/a/keep"
ln "$direct/a/keep" "$direct/a/config.yaml"
expect 1 reason=invalid_protected_yaml check
rm "$direct/a/config.yaml"
mv "$direct/a/keep" "$direct/a/config.yaml"
printf 'b\nb\n1760000000\n' >"$direct/active"
expect 1 reason=invalid_active_index check
cp "$seed/active" "$direct/active"
rm "$work/volume-ok"
expect 1 reason=unexpected_userdisk_mount before-index "$direct"
printf 'ok\n' >"$work/volume-ok"
# Adopt an existing on-volume seal without duplicating its payload.
: >"$work/mounts"
mv "$direct" "$state/direct-from-earlier"
cp -a "$seed" "$state/snapshot"
source_id=$(stat -c '%d:%i' "$state/snapshot")
expect 0 persistent_slots=imported import "$state/snapshot"
[ ! -e "$state/snapshot" ] && [ ! -e "$direct/INTEGRITY" ] &&
    [ "$(stat -c '%d:%i' "$direct")" = "$source_id" ]
cmp "$direct/a/config.yaml" "$work/orig-a"
cmp "$direct/b/config.yaml" "$work/orig-b"
expect 0 required_kib=546 local-init
newdir=$state/local9
printf 'yaml\n' >"$newdir/config.yaml"
printf 'url\n' >"$newdir/subscription.url"
printf '{}\n' >"$newdir/private.json"
mv "$direct" "$state/archived"
printf 'ubi24:plugin %s ubifs rw 0 0\n' "$newdir" >"$work/mounts"
export TEST_LIVE=$newdir
expect 0 required_kib=546 bound "$newdir"
expect 0 required_kib=546 before-index "$newdir"
chmod 644 "$newdir/private.json"
expect 1 reason=invalid_local_state bound "$newdir"
chmod 600 "$newdir/private.json"
unset TEST_LIVE
: >"$work/mounts"
mv "$state/archived" "$direct"
# Purge must be explicitly invoked under the lifecycle lock with no live bind.
expect 1 reason=purge_requires_lifecycle_lock_and_no_live_bind purge
mkdir -m 700 "$work/lifecycle.lock"
printf 'ubi24:plugin %s ubifs rw 0 0\n' "$direct" >"$work/mounts"
expect 1 reason=purge_requires_lifecycle_lock_and_no_live_bind purge
: >"$work/mounts"
mkdir -m 700 "$work/selection.lock"
expect 1 reason=purge_requires_lifecycle_lock_and_no_live_bind purge
rmdir "$work/selection.lock"

mkdir -m 700 "$state/snapshot"
printf '%s\n' retained >"$state/snapshot/keep"
printf '%s\n' retained >"$state/unrelated"
printf '%s\n' SC1 >"$state/groups.v1"
printf '%s\n' SC1 >"$state/.groups.v1.next"
printf '%s\n' skipped >"$state/interrupted"
printf '%s\n' pending >"$state/.interrupt.Ab42X9"
printf '%s\n' 'there may be new owners unknown to the installer' >"$direct/a/unknown"
expect 1 reason=unknown_slot_entry_purge_refused purge
[ -e "$direct/a/config.yaml" ] && [ -e "$direct/active" ] && [ -e "$state/groups.v1" ]
rm "$direct/a/unknown"
ln -s "$work/orig-a" "$state/.interrupt.Zxxxx2"
expect 1 reason=unsafe_state_metadata_purge_path purge
[ -e "$direct/a/config.yaml" ] && [ -e "$state/groups.v1" ]
rm "$state/.interrupt.Zxxxx2"
mkdir "$state/profiles"
echo a >"$state/profiles/active"
echo fixture >"$state/profiles/a.yaml"
echo fixture >"$state/profiles/a.url"
ln -s "$work/orig-a" "$state/profiles/b.url"
expect 1 reason=unsafe_profile_member purge
[ -e "$direct/a/config.yaml" ]
rm "$state/profiles/b.url"
# An interrupted prior purge/failing boot need not have a valid active index.
rm "$direct/active"
: >"$direct/index.ABCDEF"
: >"$direct/b/url.new"
expect 0 persistent_slots=purged purge
[ ! -e "$newdir" ] && [ ! -e "$state/profiles" ] && [ ! -e "$direct" ] && [ ! -e "$state/interrupted" ] && [ ! -e "$state/groups.v1" ] &&
    [ ! -e "$state/.groups.v1.next" ] && [ ! -e "$state/.interrupt.Ab42X9" ]
grep -Fx retained "$state/snapshot/keep"
grep -Fx retained "$state/unrelated"
cmp "$seed/a/config.yaml" "$work/orig-a"
expect 0 persistent_slots=purged purge
printf '%s\n' "$count persistent-slot checks passed"

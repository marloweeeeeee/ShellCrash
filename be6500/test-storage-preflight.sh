#!/bin/sh
set -eu
script=${1:-./storage-preflight.sh}
shell=${TEST_SHELL:-sh}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
target="$work/mount"
mkdir -p "$target/shellcrash-be6500/state" "$target/shellcrash-be6500/packages"
printf 'TEST_SECRET_NEVER_PRINT\n' >"$target/shellcrash-be6500/state/url"
ln -s "$work/outside" "$target/shellcrash-be6500/runtime-cache"
mounts="$work/mounts"
expect() {
    expected=$1; pattern=$2
    set +e
    out=$($shell "$script" --fixture "$mounts" "$FIXTURE_FREE" "$target")
    actual=$?
    set -e
    [ "$actual" = "$expected" ] || { printf '%s\n' "$out"; exit 1; }
    printf '%s\n' "$out" | grep -F "$pattern" >/dev/null
    printf '%s\n' "$out" | grep -Fx 'boot_mount_timing=not_observed' >/dev/null
    if printf '%s\n' "$out" | grep -F 'TEST_SECRET_NEVER_PRINT' >/dev/null; then exit 1; fi
}
export FIXTURE_FREE=8396
printf 'fixture %s ubifs rw,relatime 0 0\n' "$target" >"$mounts"
expect 0 'storage_result=inventory_only_pending_mount_timing_and_storage_validation'
printf '%s\n' "$out" | grep -Fx 'headroom_before_overhead_kib=2252' >/dev/null
printf '%s\n' "$out" | grep -Fx 'existing_candidate_cache_tree_allocated_kib=not_counted_symlink' >/dev/null
export FIXTURE_FREE=6144
expect 3 'headroom_before_overhead_kib=0'
export FIXTURE_FREE=6000
expect 3 'headroom_before_overhead_kib=-144'
printf 'fixture %s ubifs ro 0 0\n' "$target" >"$mounts"
expect 2 'reason=mount_reports_read_only'
printf 'fixture %s tmpfs rw 0 0\n' "$target" >"$mounts"
expect 2 'reason=unverified_persistent_filesystem_type'
printf 'fixture %s ubifs rw 0 0\n' "$work" >"$mounts"
expect 2 'reason=no_unique_exact_mount_record'
printf 'fixture %s ubifs rw 0 0\nfixture %s/shellcrash-be6500/state ext4 rw 0 0\n' "$target" "$target" >"$mounts"
expect 2 'reason=unexpected_nested_mount_below_state_root'
set +e
out=$($shell "$script" "$target")
actual=$?
set -e
[ "$actual" = 2 ]
printf '%s\n' "$out" | grep -Fx 'reason=excluded_project_storage' >/dev/null
printf '%s\n' '8 checks passed'

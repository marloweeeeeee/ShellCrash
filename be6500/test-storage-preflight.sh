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

guard_expect() {
    expected=$1; pattern=$2; probe=${3:-$target}
    set +e
    out=$($shell "$script" --guard-fixture "$mounts" "$probe")
    actual=$?
    set -e
    [ "$actual" = "$expected" ] || { printf '%s\n' "$out"; exit 1; }
    printf '%s\n' "$out" | grep -Fx "$pattern" >/dev/null
    printf '%s\n' "$out" | grep -Fx 'mode=fixture' >/dev/null
    printf '%s\n' "$out" | grep -Fx 'boot_mount_timing=not_observed' >/dev/null
    if printf '%s\n' "$out" | grep -E 'TEST_SECRET_NEVER_PRINT|^df_available|^existing_|current_mount_identity_matches' >/dev/null; then exit 1; fi
}
valid_mount() {
    printf 'ubi24:plugin %s ubifs rw,relatime 0 0\n' "$target" >"$mounts"
}
valid_mount
# An unrelated child of the main volume, or a similarly prefixed sibling,
# does not overlap our dedicated state tree.
printf 'different %s/data squashfs ro 0 0\nother %s/shellcrash-be6500-other ext4 rw 0 0\n' "$target" "$target" >>"$mounts"
guard_expect 0 'mount_guard=fixture_mount_identity_matches'
printf '%s\n' "$out" | grep -Fx 'installation_approval=not_assessed' >/dev/null
printf 'ubi24:plugin %s ubifs rw 0 0\n' "$work" >"$mounts"
guard_expect 2 'reason=no_unique_exact_mount_record'
printf 'ubi24:other %s ubifs rw 0 0\n' "$target" >"$mounts"
guard_expect 2 'reason=unexpected_mount_source'
printf 'abcubi24:plugin %s ubifs rw 0 0\n' "$target" >"$mounts"
guard_expect 2 'reason=unexpected_mount_source'
printf 'ubi24:plugin %s ext4 rw 0 0\n' "$target" >"$mounts"
guard_expect 2 'reason=unexpected_mount_filesystem'
printf 'ubi24:plugin %s ubifs ro,relatime 0 0\n' "$target" >"$mounts"
guard_expect 2 'reason=mount_reports_read_only'
printf 'ubi24:plugin %s ubifs ro,rw 0 0\n' "$target" >"$mounts"
guard_expect 2 'reason=no_unique_exact_mount_record'
printf 'ubi24:plugin %s ubifs rwx 0 0\n' "$target" >"$mounts"
guard_expect 2 'reason=no_unique_exact_mount_record'
valid_mount
printf 'other %s ubifs rw 0 0\n' "$target" >>"$mounts"
guard_expect 2 'reason=no_unique_exact_mount_record'
for suffix in shellcrash-be6500 shellcrash-be6500/state/deep; do
    valid_mount
    printf 'other %s/%s ubifs rw 0 0\n' "$target" "$suffix" >>"$mounts"
    guard_expect 2 'reason=unexpected_nested_mount_below_state_root'
done
valid_mount
ln -s "$target" "$work/alias"
guard_expect 2 'reason=provide_canonical_mount_path_not_an_alias' "$work/alias"
state="$target/shellcrash-be6500/state"
mv "$state" "$work/real-state"
ln -s "$work/real-state" "$state"
guard_expect 2 'reason=state_directory_is_symlink'
rm "$state"
: >"$state"
guard_expect 2 'reason=state_directory_is_not_directory'
rm "$state"
mv "$target/shellcrash-be6500" "$work/real-base"
ln -s "$work/real-base" "$target/shellcrash-be6500"
guard_expect 2 'reason=state_root_is_symlink'
rm "$target/shellcrash-be6500"
guard_expect 0 'mount_guard=fixture_mount_identity_matches'
[ ! -e "$target/shellcrash-be6500" ]  # Read-only even on the successful path.
set +e
out=$($shell "$script" --guard "$target" 2>&1)
actual=$?
set -e
[ "$actual" = 2 ]
printf '%s\n' "$out" | grep -F 'Usage:' >/dev/null
printf '%s\n' '17 guard checks passed'

# Use real local directory identity (-ef); the fixture uses the same visible
# directory for success, never a bind mount on the host or router.
trial="$work/trial"
visible="$trial/app"
digest=$(printf '%064d' 1)
expected=$digest
reserve=1024
available=8396
mkdir -p "$visible"
chmod 700 "$trial"
printf '%s\n' "$digest" >"$visible/.trial"
candidate_mounts() {
    valid_mount
    printf 'sc-trial %s tmpfs rw 0 0\nsc-trial %s tmpfs rw 0 0\n' "$trial" "$visible" >>"$mounts"
}
candidate_expect() {
    expected_status=$1; pattern=$2; app=${3:-$visible}
    set +e
    out=$($shell "$script" --state-candidate-fixture "$mounts" "$expected" "$reserve" "$trial" "$app" "$available" "$target")
    status=$?
    set -e
    [ "$status" = "$expected_status" ] || { printf '%s\n' "$out"; exit 1; }
    printf '%s\n' "$out" | grep -Fx "$pattern" >/dev/null
    printf '%s\n' "$out" | grep -Fx 'mode=fixture' >/dev/null
    if printf '%s\n' "$out" | grep -E 'checks_match_at_time_of_probe|TEST_SECRET_NEVER_PRINT' >/dev/null; then exit 1; fi
}
candidate_mounts
candidate_expect 2 'reason=state_directory_not_precreated'
[ ! -e "$target/shellcrash-be6500" ]
mkdir -p "$target/shellcrash-be6500/state"
chmod 755 "$target/shellcrash-be6500"
chmod 700 "$target/shellcrash-be6500/state"
candidate_expect 2 'reason=state_parent_not_private'
chmod 700 "$target/shellcrash-be6500"
chmod 755 "$trial"
candidate_expect 2 'reason=trial_root_not_private'
chmod 700 "$trial"
candidate_expect 0 'state_candidate=fixture_checks_match'
printf '%s\n' "$out" | grep -Fx 'trial_service_health=not_verified' >/dev/null
printf '%s\n' "$out" | grep -Fx 'installation_approval=not_assessed' >/dev/null
chmod 755 "$target/shellcrash-be6500/state"
candidate_expect 2 'reason=state_directory_not_private'
chmod 700 "$target/shellcrash-be6500/state"
touch "$target/shellcrash-be6500/state/.existing"
candidate_expect 2 'reason=state_directory_not_empty'
test -f "$target/shellcrash-be6500/state/.existing"
rm "$target/shellcrash-be6500/state/.existing"
available=7167
candidate_expect 2 'reason=insufficient_reported_headroom_for_reserve'
available=7168
candidate_expect 0 'state_candidate=fixture_checks_match'
reserve=0
candidate_expect 2 'reason=invalid_explicit_reserve'
reserve=1024
expected=$(printf '%064d' 2)
candidate_expect 2 'reason=trial_digest_marker_mismatch'
expected='wrong digest'
candidate_expect 2 'reason=invalid_archive_digest'
expected=$digest
mv "$visible/.trial" "$work/trial-marker"
ln -s "$work/trial-marker" "$visible/.trial"
candidate_expect 2 'reason=trial_digest_marker_mismatch'
rm "$visible/.trial"
mv "$work/trial-marker" "$visible/.trial"
mkdir "$work/unrelated"
printf 'sc-trial %s tmpfs rw 0 0\n' "$work/unrelated" >>"$mounts"
candidate_expect 2 'reason=active_trial_identity_mismatch' "$work/unrelated"
# Simulated rollback removes the trial bind data but not the state directory.
valid_mount
candidate_expect 2 'reason=active_trial_mounts_not_confirmed'
[ -d "$target/shellcrash-be6500/state" ]
printf '%s\n' '14 state-candidate checks passed'

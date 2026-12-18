#!/bin/sh
# Explicit after-start snapshot. Not an installer, loader, or boot command.
set -eu
umask 077
LC_ALL=C
export LC_ALL
die() { printf 'snapshot_result=refused\nreason=%s\n' "$1"; exit 1; }
usage() {
    printf '%s\n' "Usage: $0 --snapshot ARCHIVE_SHA256 EXTRA_RESERVE_KIB" >&2
    exit 2
}
case "${1:-}" in
    --snapshot)
        [ "$#" -eq 3 ] || usage
        mode=live
        digest=$2 reserve=$3
        [ "$(id -u)" = 0 ] && [ "$(uname -m)" = aarch64 ] || die router_only
        target=/data/userdisk
        trial=/tmp/ShellCrash-be6500-trial
        visible=/data/other_vol/ShellCrash
        runtime=/tmp/ShellCrash
        trial_lock=/tmp/sc-trial.lock ;;
    --fixture)
        [ "$#" -eq 4 ] || usage
        mode=fixture
        fixture=$2 digest=$3 reserve=$4
        case "$fixture" in /tmp/*) ;; *) die fixture_must_use_private_tmp ;; esac
        [ -d "$fixture" ] && [ "$(readlink -f "$fixture")" = "$fixture" ] &&
            [ "$(stat -c %u:%a "$fixture")" = "$(id -u):700" ] || die fixture_must_use_private_tmp
        target=$fixture/userdisk
        trial=$fixture/trial
        visible=$trial/app
        runtime=$fixture/runtime
        trial_lock=$fixture/sc-trial.lock
        IFS= read -r free_kib < "$fixture/free-kib" || die fixture_input_missing ;;
    *) usage ;;
esac
printf 'mode=%s\n' "$mode"
script=$(readlink -f "$0") || die helper_not_found
helper=${script%/*}/storage-preflight.sh
[ -f "$helper" ] && [ ! -L "$helper" ] || die helper_not_found
verifier=${script%/*}/trial-profile-verify.sh
[ -f "$verifier" ] && [ ! -L "$verifier" ] || die verifier_not_found
state=$target/shellcrash-be6500/state
[ -d "$runtime" ] && [ "$(readlink -f "$runtime")" = "$runtime" ] || die runtime_path_unverified
profile_lock=$runtime/direct.lock
own_trial=no own_profile=no stage= stage_id= state_id=
file_id() { stat -c %d:%i "$1" 2>/dev/null; }
clean() {
    # Only remove our own staging inode and its known children.
    # If mount/paths were replaced, leave the staging tree alone.
    if [ -n "$stage_id" ] && [ -n "$stage" ] &&
       [ ! -L "$state" ] && [ "$(readlink -f "$state" 2>/dev/null)" = "$state" ] &&
       [ "$(file_id "$state")" = "$state_id" ] &&
       [ ! -L "$stage" ] && [ "$(file_id "$stage")" = "$stage_id" ]; then
        for dir in "$stage/a" "$stage/b" "$stage/c"; do
            if [ -d "$dir" ] && [ ! -L "$dir" ]; then
                rm -f "$dir/config.yaml" "$dir/url"
                rmdir "$dir" 2>/dev/null || :
            fi
        done
        rm -f "$stage/active" "$stage/INTEGRITY"
        rmdir "$stage" 2>/dev/null || :
    fi
    if [ "$own_profile" = yes ] && [ ! -L "$profile_lock" ] &&
       [ "$(file_id "$profile_lock")" = "$profile_id" ]; then
        rm -f "$profile_lock/owner"
        rmdir "$profile_lock" 2>/dev/null || :
    fi
    if [ "$own_trial" = yes ] && [ ! -L "$trial_lock" ] &&
       [ "$(file_id "$trial_lock")" = "$trial_id" ]; then
        rmdir "$trial_lock" 2>/dev/null || :
    fi
}
check_candidate() {
    if [ "$mode" = live ]; then
        sh "$helper" --state-candidate "$digest" "$reserve"
    else
        sh "$helper" --state-candidate-fixture "$fixture/mounts" "$digest" "$reserve" "$trial" "$visible" "$free_kib" "$target"
    fi
}
safe_final_mount() {
    if [ "$mode" = live ]; then
        sh "$helper" --guard
    else
        sh "$helper" --guard-fixture "$fixture/mounts" "$target"
    fi
}
alone() {
    for entry in "$state"/* "$state"/.[!.]* "$state"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        [ "$entry" = "$stage" ] || return 1
    done
}
regular() {
    [ ! -L "$1" ] && [ -f "$1" ] && [ -s "$1" ] && [ "$(stat -c %h "$1")" = 1 ]
}
within() {
    bytes=$(stat -c %s "$1") || return 1
    [ "$bytes" -ge 1 ] && [ "$bytes" -le "$2" ]
}
real_health() (
    # This uses the current reviewed trial's existing health implementation.
    # Source only the exact complete bundle, avoiding get_config's init fallback.
    CRASHDIR=$visible
    for config in configs/ShellCrash.cfg configs/directories.env configs/command.env libs/get_config.sh menus/6_core_config.sh; do
        regular "$visible/$config" || exit 1
    done
    set +u
    . "$visible/libs/get_config.sh" || :
    [ "$TMPDIR" = "$runtime" ] && [ "$BINDIR" = "$visible" ] || exit 1
    . "$visible/menus/6_core_config.sh" || exit 1
    [ "$crashcore" = meta ] && direct_ready
)
health() {
    regular "$runtime/crash_start_time" && within "$runtime/crash_start_time" 32 &&
        [ ! -e "$visible/.start_error" ] && [ ! -L "$visible/.start_error" ] &&
        regular "$runtime/config.yaml" && cmp -s "$source/$current/config.yaml" "$runtime/config.yaml" || return 1
    real_health >/dev/null 2>&1
}
copy_verified() {
    from=$1 to=$2 max=$3
    regular "$from" && within "$from" "$max" || return 1
    before=$(file_id "$from") || return 1
    [ ! -e "$to" ] && [ ! -L "$to" ] || return 1
    if [ "$mode" = fixture ] && [ -f "$fixture/fail-copy" ]; then
        case "$from" in */b/url) printf 'partial synthetic write\n' >"$to"; return 1 ;; esac
    fi
    cp "$from" "$to" && chmod 600 "$to" &&
        regular "$to" && [ ! "$from" -ef "$to" ] &&
        [ "$(stat -c %d "$to")" = "${state_id%%:*}" ] &&
        [ "$(file_id "$from")" = "$before" ] && cmp -s "$from" "$to"
}

# No stock/UCI/boot touch. Locks are the existing tmpfs directory protocol;
# never try to reap a lock that was not acquired here.
check_candidate >/dev/null 2>&1 || die candidate_checks_failed
trap clean EXIT
trap 'exit 1' HUP INT TERM
mkdir "$trial_lock" 2>/dev/null || die trial_busy
trial_id=$(file_id "$trial_lock") || die trial_lock_unverified
own_trial=yes
mkdir "$profile_lock" 2>/dev/null || die profile_busy
profile_id=$(file_id "$profile_lock") || die profile_lock_unverified
own_profile=yes
read -r pid rest < /proc/self/stat && printf '%s\n' "$pid" >"$profile_lock/owner" || die profile_lock_unverified
check_candidate >/dev/null 2>&1 || die candidate_checks_changed
state_id=$(file_id "$state") || die state_identity_unverified
source=$visible/configs/direct
[ -d "$source" ] && [ "$(readlink -f "$source")" = "$source" ] || die committed_state_path_unverified
index=$source/active
regular "$index" && within "$index" 32 || die invalid_committed_index
{
    IFS= read -r current && IFS= read -r previous && IFS= read -r stamp || die invalid_committed_index
    extra=
    if IFS= read -r extra || [ -n "$extra" ]; then die invalid_committed_index; fi
} < "$index"
case "$current" in a|b|c) ;; *) die invalid_committed_index ;; esac
case "$previous" in a|b|c|'') ;; *) die invalid_committed_index ;; esac
case "$stamp" in ''|*[!0-9]*) die invalid_committed_index ;; esac
[ "$current" != "$previous" ] || die invalid_committed_index
for slot in "$current" "$previous"; do
    [ -n "$slot" ] || continue
    dir=$source/$slot
    [ -d "$dir" ] && [ ! -L "$dir" ] || die invalid_committed_slot
    regular "$dir/config.yaml" && within "$dir/config.yaml" 2097152 &&
        regular "$dir/url" && within "$dir/url" 4096 || die invalid_committed_slot
done
health || die active_trial_health_unverified
alone || die destination_conflict
stage=$(mktemp -d "$state/.snapshot.XXXXXX") || die cannot_create_private_stage
stage_id=$(file_id "$stage") || die staging_identity_unverified
[ "${stage_id%%:*}" = "${state_id%%:*}" ] || die staging_not_same_volume
for slot in "$current" "$previous"; do
    [ -n "$slot" ] || continue
    mkdir "$stage/$slot" || die cannot_create_slot
    copy_verified "$source/$slot/config.yaml" "$stage/$slot/config.yaml" 2097152 &&
        copy_verified "$source/$slot/url" "$stage/$slot/url" 4096 || die slot_copy_unverified
done
copy_verified "$index" "$stage/active" 32 || die index_copy_unverified
seal=$(sh "$verifier" --seal-input "$stage" 2>/dev/null) || die integrity_seal_failed
printf '%s\n' "$seal" >"$stage/INTEGRITY" || die integrity_seal_failed

# The finalized index is included in the directory published by one rename.
# Use -T (no directory nesting) and -n (no clobber). Some implementations
# return zero for a skipped rename: the verified inode must have moved.
if [ "$mode" = fixture ]; then
    if [ -f "$fixture/inject-seal-corruption" ]; then
        printf '%s\n' 'corrupt synthetic seal' >"$stage/INTEGRITY"
    fi
    if [ -f "$fixture/inject-collision" ]; then
        mkdir "$state/snapshot"
        printf '%s\n' unrelated >"$state/snapshot/untouched"
    fi
    if [ -f "$fixture/inject-mount-change" ]; then
        printf 'wrong %s ubifs rw 0 0\n' "$target" >"$fixture/mounts"
    fi
fi
safe_final_mount >/dev/null 2>&1 && [ "$(file_id "$state")" = "$state_id" ] && alone &&
    [ "$visible" -ef "$trial/app" ] && health || die state_or_health_changed
for slot in "$current" "$previous"; do
    [ -n "$slot" ] || continue
    cmp -s "$source/$slot/config.yaml" "$stage/$slot/config.yaml" &&
        cmp -s "$source/$slot/url" "$stage/$slot/url" || die committed_slot_changed
done
cmp -s "$index" "$stage/active" || die committed_index_changed
sh "$verifier" --verify "$stage" >/dev/null 2>&1 || die staged_integrity_mismatch
out=$state/snapshot
[ ! -e "$out" ] && [ ! -L "$out" ] || die destination_conflict
safe_final_mount >/dev/null 2>&1 &&
    [ "$(file_id "$state")" = "$state_id" ] && [ "$(file_id "$stage")" = "$stage_id" ] ||
    die state_identity_changed
mv -T -n "$stage" "$out" >/dev/null 2>&1 &&
    [ ! -e "$stage" ] && [ ! -L "$out" ] &&
    [ "$(file_id "$out")" = "$stage_id" ] || die snapshot_not_published
stage=
printf 'snapshot_result=published_%s\n' "$mode"
printf '%s\n' 'automatic_restore=disabled' 'power_loss_durability=not_verified'

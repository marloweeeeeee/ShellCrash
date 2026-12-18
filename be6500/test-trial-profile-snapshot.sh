#!/bin/sh
set -eu
script=$(readlink -f "${1:-./trial-profile-snapshot.sh}")
shell=${TEST_SHELL:-sh}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
digest=$(printf '%064d' 1)
for mode in success single failed_health runtime_diff start_error bad_runtime_env loader_missing conflicted_dir state_symlink             collision failed_write seal_corrupted mount_changed index_partial index_extra same_slot wrong_slot source_symlink             source_hardlink profile_too_large trial_busy profile_busy wrong_mount missing_bind; do
    d=$work/$mode
    target=$d/userdisk
    base=$target/shellcrash-be6500
    state=$base/state
    trial=$d/trial
    live=$trial/app
    source=$live/configs/direct
    runtime=$d/runtime
    mkdir -p "$state" "$source/a" "$source/b" "$source/c" "$runtime" "$d/stock"
    chmod 700 "$d" "$trial" "$base" "$state"
    printf 'ubi24:plugin %s ubifs rw 0 0\nsc-trial %s tmpfs rw 0 0\nsc-trial %s tmpfs rw 0 0\n' "$target" "$trial" "$live" >"$d/mounts"
    printf '%s\n' "$digest" >"$live/.trial"
    printf '8396\n' >"$d/free-kib"
    printf 'a\nb\n100\n' >"$source/active"
    printf 'keep stock\n' >"$d/stock/settings"
    for slot in a b c; do
        printf 'SYNTHETIC_SECRET_NEVER_PRINT-%s\n' "$slot" >"$source/$slot/config.yaml"
        printf 'https://example.org/?SYNTHETIC_SECRET_NEVER_PRINT=%s\n' "$slot" >"$source/$slot/url"
    done
    cp "$source/a/config.yaml" "$runtime/config.yaml"
    printf '100\n' >"$runtime/crash_start_time"
    touch "$d/healthy"
    mkdir "$live/libs" "$live/menus"
    for file in ShellCrash.cfg directories.env command.env; do
        printf '# synthetic config\n' >"$live/configs/$file"
    done
    cat >"$live/libs/get_config.sh" <<'LOADER'
crashcore=meta
BINDIR=$CRASHDIR
TMPDIR=${CRASHDIR%/trial/app}/runtime
LOADER
    cat >"$live/menus/6_core_config.sh" <<'READY'
direct_ready() { [ -f "${BINDIR%/trial/app}/healthy" ]; }
READY
    case "$mode" in
        single) printf 'a\n\n100\n' >"$source/active" ;;
        failed_health) rm "$d/healthy" ;;
        runtime_diff) printf 'different\n' >"$runtime/config.yaml" ;;
        start_error) touch "$live/.start_error" ;;
        bad_runtime_env) printf 'BINDIR=/wrong\n' >>"$live/libs/get_config.sh" ;;
        loader_missing) rm "$live/configs/ShellCrash.cfg" ;;
        conflicted_dir) mkdir "$state/snapshot"; printf 'unrelated\n' >"$state/snapshot/untouched" ;;
        state_symlink) rmdir "$state"; ln -s "$d/stock" "$state" ;;
        collision) touch "$d/inject-collision" ;;
        failed_write) touch "$d/fail-copy" ;;
        seal_corrupted) touch "$d/inject-seal-corruption" ;;
        mount_changed) touch "$d/inject-mount-change" ;;
        index_partial) printf 'a\nb' >"$source/active" ;;
        index_extra) printf 'a\nb\n100\nanything' >"$source/active" ;;
        same_slot) printf 'a\na\n100\n' >"$source/active" ;;
        wrong_slot) printf 'd\na\n100\n' >"$source/active" ;;
        source_symlink) rm "$source/b/url"; ln -s "$source/a/url" "$source/b/url" ;;
        source_hardlink) rm "$source/b/url"; ln "$source/a/url" "$source/b/url" ;;
        profile_too_large) dd if=/dev/zero of="$source/b/config.yaml" bs=2097153 count=1 2>/dev/null ;;
        trial_busy) mkdir "$d/sc-trial.lock" ;;
        profile_busy) mkdir "$runtime/direct.lock"; printf 'do not reap\n' >"$runtime/direct.lock/owner" ;;
        wrong_mount) sed 's/ubi24:plugin/other/' "$d/mounts" >"$d/mounts.new"; mv "$d/mounts.new" "$d/mounts" ;;
        missing_bind) sed '$d' "$d/mounts" >"$d/mounts.new"; mv "$d/mounts.new" "$d/mounts" ;;
    esac
    before=$(sha256sum "$source/active" "$source/a/config.yaml" "$source/a/url" "$source/b/config.yaml" "$source/b/url")
    set +e
    out=$($shell "$script" --fixture "$d" "$digest" 1024)
    result=$?
    set -e
    case "$mode" in
        success|single)
            [ "$result" = 0 ] || { printf '%s %s\n' "$mode" "$out"; exit 1; }
            printf '%s\n' "$out" | grep -Fx 'snapshot_result=published_fixture' >/dev/null
            printf '%s\n' "$out" | grep -Fx 'automatic_restore=disabled' >/dev/null
            cmp -s "$source/active" "$state/snapshot/active"
            sh "${script%/*}/trial-profile-verify.sh" --verify "$state/snapshot" |
                grep -Fx 'snapshot_integrity=matches_local_seal' >/dev/null
            [ "$(stat -c %a "$state/snapshot/INTEGRITY")" = 600 ]
            cmp -s "$source/a/config.yaml" "$state/snapshot/a/config.yaml"
            cmp -s "$source/a/url" "$state/snapshot/a/url"
            [ "$(stat -c %a "$state/snapshot/a/url")" = 600 ]
            [ "$(stat -c %a "$state/snapshot")" = 700 ]
            [ ! -e "$state/snapshot/c" ]
            if [ "$mode" = success ]; then cmp -s "$source/b/url" "$state/snapshot/b/url"
            else [ ! -e "$state/snapshot/b" ]; fi ;;
        *)
            [ "$result" = 1 ] || { printf '%s %s\n' "$mode" "$out"; exit 1; }
            [ ! -e "$state/snapshot/active" ]
            if [ "$mode" = seal_corrupted ]; then
                printf '%s\n' "$out" | grep -Fx 'reason=staged_integrity_mismatch' >/dev/null
                [ ! -e "$state/snapshot" ] && [ ! -e "$state/INTEGRITY" ]
            fi
            if [ "$mode" = collision ] || [ "$mode" = conflicted_dir ]; then
                grep -Fx unrelated "$state/snapshot/untouched" >/dev/null
            fi ;;
    esac
    if printf '%s\n' "$out" | grep -F SYNTHETIC_SECRET_NEVER_PRINT >/dev/null; then exit 1; fi
    after=$(sha256sum "$source/active" "$source/a/config.yaml" "$source/a/url" "$source/b/config.yaml" "$source/b/url")
    [ "$before" = "$after" ]
    if [ "$mode" = trial_busy ]; then [ -d "$d/sc-trial.lock" ]; else [ ! -e "$d/sc-trial.lock" ]; fi
    if [ "$mode" = profile_busy ]; then grep -Fx 'do not reap' "$runtime/direct.lock/owner" >/dev/null
    else [ ! -e "$runtime/direct.lock" ]; fi
    for leftovers in "$state"/.snapshot.*; do [ ! -e "$leftovers" ]; done
    grep -Fx 'keep stock' "$d/stock/settings" >/dev/null
    test -z "$(find "$d/stock" -mindepth 1 ! -name settings -print)"
done
set +e
out=$($shell "$script" 2>&1)
status=$?
set -e
[ "$status" = 2 ]
printf '%s\n' '23 snapshot checks passed; default only shows usage'

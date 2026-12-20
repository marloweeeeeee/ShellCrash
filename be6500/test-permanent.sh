#!/bin/sh
# Disposable uid+mount namespace; mounted paths MUST stay under fixture /tmp.
set -eu
script=$(readlink -f "${1:-./permanent.sh}")
trial_src=$(readlink -f "${2:-./trial.sh}")
shell=${TEST_SHELL:-sh}
case "${3:-}" in
    child) old_user=$4; old_mount=$5 ;;
    *)
        old_user=$(readlink /proc/self/ns/user)
        old_mount=$(readlink /proc/self/ns/mnt)
        exec /usr/bin/unshare -Urnm $shell "$0" "$script" "$trial_src" child "$old_user" "$old_mount" ;;
esac
[ "$(readlink /proc/self/ns/user)" != "$old_user" ] &&
    [ "$(readlink /proc/self/ns/mnt)" != "$old_mount" ] || exit 1
work=$(mktemp -d /tmp/sc-permanent-fixture.XXXXXX)
trap 'rm -rf "$work"' EXIT
cd "$work"
sed '$d' "$trial_src" > trial-functions
. ./trial-functions
# Redirect even a regressed absolute hook into the private mount namespace.
mkdir "$work/other"
sed -e '$d' -e "s|/data/other/|$work/other/|g" "$script" > permanent-functions
. ./permanent-functions
home=$work/home
state=$work/userdisk/state
direct=$state/direct
live=$work/live
runtime=$work/runtime
base=$work/app-memory
trial=$base/app
shared=$base/shared
profile_lock=$runtime/direct.lock
choice=$home/selected-release
marker=$state/interrupted
hook=$work/auto_start.sh
# Xiaomi's BusyBox image has no od applet. Any accidental use fails the test.
od() { printf '%s\n' unexpected-od >>"$work/od.called"; return 127; }
hook_line='/bin/sh /data/shellcrash-be6500/permanent.sh boot >/dev/null 2>&1 & # SC_BE6500_PERMANENT_V1'
mkdir -p "$home/releases" "$direct" "$live/configs" "$runtime" "$work/files/menus"
printf 'fixture-original\n' >"$live/configs/authorized_keys"
printf 'fixture-settings\n' >"$live/configs/ShellCrash.cfg"
printf 'fixture-core\n' >"$live/CrashCore.raw"; chmod 700 "$live/CrashCore.raw"
printf 'fixture-state\n' >"$direct/active"
printf 'ORIGINAL_FIRST=1\nORIGINAL_OTHER=2\n' >"$hook"; chmod 750 "$hook"
printf 'stock\n' > core
printf '1\n' >"$runtime/crash_start_time"
mount_guard() { return 0; }
sync_volume() { [ ! -e "$work/no-sync" ]; }
storage() {
    [ ! -e obstruct_state ] || return 1
    case "$1" in
        bound) [ "$2" = "$live/configs/direct" ] && owned_direct ;;
        purge) verify_stock && ! grep -Fq SC_BE6500_PERMANENT_V1 "$hook" &&
            rm "$direct/active" && printf 'purge-after-stock\n' >"$work/purged" ;;
    esac
}
# Simulate only firmware/service operations. bind mounts, identity, stock
# retirement ordering, archive validation, and rollback functions are real.
one_mount() {
    case "$3" in ubifs) dev=fixture-userdisk; fs=tmpfs ;; *) dev=$2; fs=$3 ;; esac
    awk -v p="$1" -v d="$dev" -v fs="$fs" '$2==p {n++; if($1==d && $3==fs) ok++}
        END {exit !(n==1&&ok==1)}' /proc/mounts
}
mount() {
    [ "$*" != "-o bind $trial $live" ] || echo bind-app >>events
    [ "$*" != "-o bind $direct $live/configs/direct" ] || echo bind-direct >>events
    /usr/bin/mount "$@"
}
umount() {
    [ "$*" != "$live" ] || echo unbind-app >>events
    [ "$*" != "$live/configs/direct" ] || echo unbind-direct >>events
    /usr/bin/umount "$@"
}
mount -t tmpfs -o size=1m,mode=0700 fixture-userdisk "$direct"
printf 'fixture-state\n' >"$direct/active"
memory_ok() { return 0; }
core_stopped() { [ ! -f "$work/core" ]; }
owns_core() {
    case "$1" in
        "$live/CrashCore.raw") grep -Fxq stock "$work/core" 2>/dev/null ;;
        "$shared/CrashCore.raw") grep -Fxq managed "$work/core" 2>/dev/null ;;
        *) return 1 ;;
    esac
}
stop_live() { echo stop-core >>events; rm -f "$work/core"; }
restore() {
    no_mount "$live" && no_mount "$live/configs/direct" && core_stopped || return 1
    echo start-stock >>events
    printf 'stock\n' >"$work/core"
}
with_env() {
    case "$1" in
        stock_probe) owns_core "$live/CrashCore.raw" ;;
        managed_start)
            owned_direct && core_stopped || return 1
            printf 'managed\n' >"$work/core"
            r=$(active_digest)
            echo "start-$r" >>events
            [ ! -e "$work/fail-$r" ] ;;
        capture|restore) return 0 ;;
    esac
}
panel_class() { if [ -e "$work/panel" ]; then echo owned; else echo absent; fi; }
panel_port_clear() { [ ! -e "$work/panel" ]; }
panel_start() { [ ! -e "$work/nopanel" ] && owned_direct && echo panel-start >>events && touch "$work/panel"; }
panel_stop() {
    if [ -e "$work/panel" ]; then owned_app && echo panel-stop >>events && rm "$work/panel"; fi
}
# Keep real profile lock acquisition; release in fixture subshell exit.
locked_call() (
    profile_ours=no
    trap 'if [ "$profile_ours" = yes ]; then rm -f "$profile_lock/owner"; rmdir "$profile_lock"; fi' EXIT
    "$@"
)
artifact() (
    id=$1
    cd "$work/files"
    for f in task_chs.list fake_ip_filter.list servers_chs.list clash_providers.list menus/task_cmd.sh panel.sh; do printf 'fixture\n' >"$f"; done
    case "$id" in
        a) printf '0.4.4-permanent-preview\n' >be6500.version; printf '1\n' >be6500-permanent.abi ;;
        b|c) printf '0.4.5-permanent-preview\n' >be6500.version; printf '1\n' >be6500-permanent.abi ;;
        stockish) printf '0.4.3-preview\n' >be6500.version; printf '1\n' >be6500-permanent.abi ;;
        unknown|no_abi_lf|nul_abi)
            printf '0.4.5-permanent-preview\n' >be6500.version
            case "$id" in
                unknown) printf '2\n' ;;
                no_abi_lf) printf '1' ;;
                nul_abi) printf '1\000\n' ;;
            esac >be6500-permanent.abi ;;
    esac
    printf '%s\n' "$id" >version
    tar -czf "$work/$id.gz" task_chs.list fake_ip_filter.list servers_chs.list clash_providers.list menus/task_cmd.sh panel.sh be6500.version be6500-permanent.abi version
    checksum=$(sha256sum <"$work/$id.gz"); checksum=${checksum%% *}
    stage_archive "$work/$id.gz" "$checksum" || exit 1
    printf '%s\n' "$checksum"
)
a=$(artifact a); b=$(artifact b)
if artifact stockish || artifact unknown || artifact no_abi_lf || artifact nul_abi; then exit 1; fi
previous_choice=''
boot_once=$work/boot.once
touch no-sync
if locked_call transition_from_stock "$a"; then exit 1; fi
[ ! -e events ] && verify_stock
rm no-sync
clear_marker
touch obstruct_state
if locked_call transition_from_stock "$a"; then exit 1; fi
[ ! -e events ] && verify_stock
rm obstruct_state
locked_call transition_from_stock "$a"
owned_direct && [ "$(active_digest)" = "$a" ] && read_release && [ "$chosen" = "$a" ]
[ "$(sed -n '1,3p' events)" = "$(printf 'stop-core\nbind-app\nbind-direct')" ]
normal_hook=$hook
hook=$work/auto_start_no_final_lf.sh
printf 'ORIGINAL_NO_LF=1' >"$hook"
cp "$hook" "$work/expected_no_final_lf"
if edit_hook add; then exit 1; fi
cmp -s "$hook" "$work/expected_no_final_lf"
hook=$normal_hook
edit_hook add
edit_hook add
[ "$(grep -Fc SC_BE6500_PERMANENT_V1 "$hook")" = 1 ] && [ "$(stat -c %a "$hook")" = 750 ]
touch "fail-$b"
if locked_call upgrade "$b"; then exit 1; fi
owned_direct && owns_core "$shared/CrashCore.raw" && [ "$(active_digest)" = "$a" ]
[ "$(grep -Fc "start-$a" events)" = 2 ] && [ "$(grep -Fc "start-$b" events)" = 1 ]
awk '/^panel-stop$/{p=NR} /^unbind-direct$/{if (!p || p>=NR)exit 1; d=NR} /^unbind-app$/{if (!d||d>=NR)exit 1}' events
touch "fail-$a"
if locked_call upgrade "$b"; then exit 1; fi
verify_stock && no_mount "$base" && [ ! -e panel ] && [ ! -e "$marker" ]
[ "$(grep -Fc "start-$b" events)" = 2 ] && [ "$(grep -Fc "start-$a" events)" = 3 ]
[ "$(grep -Fc start-stock events)" = 1 ]
[ "$(cat "$direct/active")" = fixture-state ]
read_release && [ "$chosen" = "$a" ]
c=$(artifact c)
write_release "$a" "$b"
if discard_archive "$a" || discard_archive "$b"; then exit 1; fi
touch "$home/releases/$c/unrelated"
if discard_archive "$c"; then exit 1; fi
[ -f "$home/releases/$c/unrelated" ] && [ -f "$home/releases/$c/runtime.tar.gz" ]
rm "$home/releases/$c/unrelated"
discard_archive "$c"
[ ! -e "$home/releases/$c" ] && [ -f "$home/releases/$a/runtime.tar.gz" ] && [ -f "$home/releases/$b/runtime.tar.gz" ]
write_release "$a" ""
write_marker pending
before_events=$(cat events)
boot_start
read_marker && [ "$marker_value" = skipped ] && [ "$(cat events)" = "$before_events" ]
[ -z "$(boot_start)" ]
grep -Fx 'permanent=automatic_attempt_skipped_once' "$boot_once/result" >/dev/null
clear_marker
rm "fail-$a"
touch nopanel
locked_call transition_from_stock "$a"
rm "fail-$b"
c=$(artifact c)
touch "fail-$c"
if locked_call upgrade "$c"; then exit 1; fi
[ -f "$home/releases/$b/runtime.tar.gz" ] || exit 1
rm "fail-$c"
locked_call upgrade "$b"
[ ! -e "$home/releases/$c" ] || exit 1
read_release && [ "$chosen" = "$b" ] && [ "$older" = "$a" ] || exit 1
locked_call upgrade "$a"
owned_direct && owns_core "$shared/CrashCore.raw" && [ ! -e panel ]
write_marker pending
if (profile_ours=yes; transition_pending=yes; interrupt_transition); then exit 1; fi
verify_stock && read_marker && [ "$marker_value" = pending ]
clear_marker
locked_call transition_from_stock "$a"
locked_call rollback_or_uninstall rollback ""
verify_stock && [ -f "$direct/active" ] && [ ! -e "$work/purged" ]
printf 'fixture-state\n' >"$direct/active"
# Earlier upgrade and fallback ran with no hook. A retired executable
# must not run on takeover or rollback, even on a read-only volume.
probe="$work/other/tv-bypass.sh"
printf '#!/bin/sh\ntouch "%s/called"\nexit 91\n' "$work" >"$probe"
chmod 700 "$probe"
for access in writable readonly; do
    if [ "$access" = readonly ]; then
        mount -o bind "$work/other" "$work/other"
        mount -o remount,bind,ro "$work/other" "$work/other"
        if touch "$work/other/check" 2>/dev/null; then exit 1; fi
    fi
    locked_call transition_from_stock "$a"
    owned_direct && owns_core "$shared/CrashCore.raw"
    locked_call rollback_or_uninstall rollback ""
    verify_stock && [ ! -e "$work/called" ] && [ -x "$probe" ] || exit 1
done
umount "$work/other"
touch "fail-$a"
if locked_call transition_from_stock "$a"; then exit 1; fi
verify_stock && [ -f "$direct/active" ] && [ ! -e panel ] && [ ! -e "$work/called" ] || exit 1
edit_hook add
touch "$home/releases/unrelated"
if locked_call rollback_or_uninstall uninstall --purge; then exit 1; fi
[ -f "$home/releases/unrelated" ] && [ -f "$direct/active" ]
rm "$home/releases/unrelated"
mkdir "$state/snapshot"; touch "$state/snapshot/unrelated"
locked_call rollback_or_uninstall uninstall --purge
verify_stock && [ ! -e "$direct/active" ] && [ -s "$work/purged" ]
[ -f "$state/snapshot/unrelated" ] && [ ! -e "$choice" ] && [ -z "$(ls -A "$home/releases")" ]
[ "$(cat "$hook")" = "$(printf 'ORIGINAL_FIRST=1\nORIGINAL_OTHER=2')" ]
[ "$(cat "$live/configs/authorized_keys")" = fixture-original ]
[ "$(stat -c %a "$hook")" = 750 ]
[ ! -e "$work/od.called" ]
umount "$direct"
printf '%s\n' 'managed lifecycle fixture passed'

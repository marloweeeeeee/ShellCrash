#!/bin/sh
# Called only with a volume-checked, private directory and the active controller.
# stdin: secret, then group and node on separate lines for record only.
set -eu
umask 077
LC_ALL=C
export LC_ALL
[ "$#" -eq 3 ] || exit 2
op=$1 port=$2 state=$3
case "$op" in capture|restore|record) ;; *) exit 2 ;; esac
fail() { printf 'selection=refused\nreason=%s\n' "$1"; exit 1; }
case "$port" in ''|*[!0-9]*|0*) fail invalid_controller_port ;; esac
[ "${#port}" -le 5 ] && [ "$port" -le 65535 ] || fail invalid_controller_port
case "$state:$(uname -m)" in
    /data/userdisk/shellcrash-be6500/state:aarch64) mode=live ;;
    /tmp/sc-selection-test.*:x86_64) mode=fixture ;;
    *) fail invalid_state_directory ;;
esac
[ -d "$state" ] && [ ! -L "$state" ] && [ "$(readlink -f "$state")" = "$state" ] &&
    [ "$(stat -c '%a:%u' "$state")" = "700:$(id -u)" ] || fail invalid_state_directory
IFS= read -r secret || fail missing_controller_secret_line
[ "${#secret}" -le 4096 ] || fail invalid_controller_secret
case "$secret" in *[[:cntrl:]]*) fail invalid_controller_secret ;; esac
code=$(readlink -f "$0") || fail helper_unavailable
code=${code%/*}/permanent-selection.lua
[ -f "$code" ] && [ ! -L "$code" ] || fail helper_unavailable
mount_helper=${code%/*}/storage-preflight.sh
if [ "$mode" = live ]; then
    [ -f "$mount_helper" ] && [ ! -L "$mount_helper" ] || fail volume_guard_unavailable
    sh "$mount_helper" --guard >/dev/null 2>&1 || fail invalid_state_volume
fi
state_id=$(stat -c '%d:%i' "$state") || fail invalid_state_directory
same_state() {
    [ -d "$state" ] && [ ! -L "$state" ] &&
        [ "$(stat -c '%d:%i' "$state")" = "$state_id" ]
}
storage_ok() {
    same_state && { [ "$mode" = fixture ] || sh "$mount_helper" --guard >/dev/null 2>&1; }
}
if [ "$op" = record ]; then
    IFS= read -r group && IFS= read -r node || fail missing_group_or_selection
fi
file=$state/groups.v1
tmp=$state/.groups.v1.next
lock=/tmp/sc-perm-selection.lock
mkdir "$lock" 2>/dev/null || fail selection_busy
own_temp=no
cleanup() {
    if [ "$own_temp" = yes ] && same_state; then rm -f "$tmp"; fi
    rmdir "$lock" 2>/dev/null || :
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

private_file() {
    [ -f "$1" ] && [ ! -L "$1" ] &&
        [ "$(stat -c '%h:%a:%u' "$1")" = "1:600:$(id -u)" ]
}
if [ -e "$file" ] || [ -L "$file" ]; then
    private_file "$file" || fail unsafe_selection_file
fi
l() { lua "$code" "$@" 2>/dev/null; }
api() {
    method=$1 target=$2
    shift 2
    {
        if [ -n "$secret" ]; then printf 'Authorization: Bearer %s\n' "$secret"; fi
    } | curl -q --proto '=http' -fsS --noproxy '*' --connect-timeout 1 --max-time 2 \
        --max-filesize 1048576 -H @- -X "$method" "$@" \
        "http://127.0.0.1:$port/proxies$target" 2>/dev/null
}
prepare_temp() {
    storage_ok || fail invalid_state_volume
    if [ -e "$tmp" ] || [ -L "$tmp" ]; then
        private_file "$tmp" && rm -f "$tmp" || fail unsafe_selection_stage
    fi
    avail=$(df -Pk "$state" 2>/dev/null | awk 'END {print $4}')
    case "$avail" in ''|*[!0-9]*) fail selection_space_unknown ;; esac
    [ "$avail" -ge 544 ] || fail selection_space_too_low
    (set -C; : > "$tmp") || fail stage_not_created
    own_temp=yes
}
publish() {
    storage_ok || fail invalid_state_volume
    private_file "$tmp" && l validate "$tmp" || fail selection_stage_invalid
    if [ -f "$file" ] && cmp -s "$tmp" "$file"; then return 0; fi
    # Inject failure at the rename boundary only in x86 temporary fixtures.
    if [ "$mode" = fixture ] && [ "${SC_SELECTION_TEST_RENAME_REFUSE:-}" = yes ]; then
        fail selection_publish_failed
    fi
    mv -f "$tmp" "$file" || fail selection_publish_failed
    own_temp=no
}
case "$op" in
    capture)
        if [ -f "$file" ]; then
            l validate "$file" || fail invalid_selection_state
            printf '%s\n' selection=already_present; exit 0
        fi
        reply=$(api GET '') || fail controller_unavailable
        prepare_temp
        printf '%s' "$reply" | l capture > "$tmp" || fail selection_read_failed
        publish
        printf '%s\n' selection=captured ;;
    restore)
        [ -f "$file" ] || { printf '%s\n' selection=not_saved; exit 0; }
        l validate "$file" || fail invalid_selection_state
        reply=$(api GET '') || fail controller_unavailable
        plan=$(printf '%s' "$reply" | l plan "$file") || fail selection_plan_failed
        IFS=' ' read -r uptime rest < /proc/uptime || fail clock_unavailable
        deadline=$((${uptime%%.*}+30))
        tab=$(printf '\t')
        count=0 skipped=0
        while IFS="$tab" read -r action group node; do
            case "$action" in
                '') continue ;;
                selected) count=$((count+1)); continue ;;
                skip) skipped=$((skipped+1)); continue ;;
                change) ;;
                *) fail selection_plan_failed ;;
            esac
            IFS=' ' read -r uptime rest < /proc/uptime || fail clock_unavailable
            if [ "${uptime%%.*}" -ge "$deadline" ]; then
                skipped=$((skipped+1)); continue
            fi
            req=$(l request "$group" "$node") || fail invalid_group_or_selection
            path=${req%%'
'*}; body=${req#*'
'}
            if api PUT "/$path" -H 'Content-Type: application/json' --data-binary "$body" >/dev/null &&
                check=$(api GET "/$path") && printf '%s' "$check" | l check "$node"; then
                count=$((count+1))
            else
                skipped=$((skipped+1))
            fi
        done <<PLAN
$plan
PLAN
        printf 'selection=restored\nconfirmed=%s\nskipped=%s\n' "$count" "$skipped" ;;
    record)
        req=$(l request "$group" "$node") || fail invalid_group_or_selection
        path=${req%%'
'*}
        check=$(api GET "/$path") && printf '%s' "$check" | l check "$node" ||
            fail selection_not_confirmed
        prepare_temp
        l record "$file" "$group" "$node" > "$tmp" || fail selection_write_failed
        publish
        printf '%s\n' selection=recorded ;;
esac

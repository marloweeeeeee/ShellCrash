#!/bin/sh
# Managed BE6500 runtime only. No flash writes or persistent sysctl config.
set -u
umask 077
dir=/data/other_vol/ShellCrash
proc=/proc
[ -f "$dir/.permanent-managed" ] && [ -f "$dir/.trial" ] || exit 0
state=$dir/.net-limits
[ ! -L "$state" ] || exit 1
mkdir -p "$state" || exit 1
mkdir "$state/lock" || exit 1
trap 'rmdir "$state/lock"' EXIT
trap 'exit 1' HUP INT TERM
action=${1:-}
case "$action" in
    apply)
        [ ! -f "$state/disabled" ] || exit 0
        awk '/^MemAvailable:/ {ok=($2>=131072)} END{exit !ok}' "$proc/meminfo" || exit 0 ;;
    restore) ;;
    disable) : > "$state/disabled"; action=restore ;;
    *) exit 2 ;;
esac
# Normalize proc tabs. Only adjust the exact audited firmware baseline.
read_limit() {
    awk 'NR==1 { $1=$1; print; exit }' "$1"
}
limit() {
    path=$proc/sys/net/$1
    flag=$state/${1##*/}
    old=$2
    new=$3
    current=$(read_limit "$path" 2>/dev/null) || return 0
    if [ "$action" = apply ]; then
        [ "$current" = "$old" ] && [ -w "$path" ] || return 0
        mkdir "$flag" 2>/dev/null || return 0
        if ! printf '%s\n' "$new" > "$path" || [ "$(read_limit "$path")" != "$new" ]; then
            echo "net-tune: $1 not applied" >&2
        fi
    elif [ -d "$flag" ]; then
        if [ "$current" = "$new" ]; then
            printf '%s\n' "$old" > "$path" && [ "$(read_limit "$path")" = "$old" ] ||
                { echo "net-tune: $1 restore failed" >&2; return 1; }
        fi
        rmdir "$flag"
    fi
}
limit core/rmem_max 212992 4194304
limit core/wmem_max 212992 4194304
limit ipv4/tcp_rmem '4096 131072 6291456' '4096 131072 12582912'
limit ipv4/tcp_wmem '4096 16384 4194304' '4096 16384 8388608'

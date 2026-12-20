#!/bin/sh
set -e
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed '$d' permanent.sh >"$tmp/lib"
. "$tmp/lib"
db_port=9999 dns_redir_port=1053 mix_port=7890 pids=10
curl() { case "$*" in *http://127.0.0.1:9999/version) return "$rc";; *) return 99;; esac; }
netstat() {
    echo 'tcp 0 0 :::7890 :::* LISTEN 10/CrashCore'
    if [ "$dns" = yes ]; then echo 'udp 0 0 :::1053 :::* 10/CrashCore'; fi
}
rc=0 dns=yes
[ "$(health_probe)" = ok ]
dns=no
[ "$(health_probe)" = dns ]
rc=28
[ "$(health_probe)" = controller ]
rc=127
if health_probe; then exit 1; fi
live=$tmp base=$tmp runtime=$tmp shared=$tmp profile_lock=$tmp/direct.lock
echo 1 >"$tmp/crash_start_time"
health_now() { echo "$clock"; }
owned_direct() { return 0; }
health_event() { :; }
owns_core() { return 0; }
read_release() { chosen=a; }
active_digest() { echo a; }
acquire_profile() { return 0; }
logger() { :; }
storage() { :; }
write_marker() { :; }
clear_marker() { :; }
apply_tv_bypass() { echo tv >>"$tmp/actions"; }
return_stock_if_needed() { echo stock >>"$tmp/actions"; }
with_env() {
    case "$1" in
        health_probe) echo "$signal" ;;
        managed_start) echo restart >>"$tmp/actions"; signal=ok; [ "$works" = yes ] ;;
        restore) echo restore >>"$tmp/actions" ;;
        *) exit 2 ;;
    esac
}
tick() { clock=$((clock+180)); signal=$1; health_tick; }
clock=0 works=yes
mkdir "$base/.service-stopped"
tick controller
[ ! -e "$base/.health" ]
rmdir "$base/.service-stopped"
tick ok; tick controller; tick controller; tick ok
tick dns; tick dns; tick controller
health_tick
mkdir "$profile_lock"; tick controller; rmdir "$profile_lock"
tick controller; tick controller
[ ! -e "$tmp/actions" ]
tick controller
[ "$(cat "$tmp/actions")" = "$(printf 'restart\ntv\nrestore')" ]
tick dns; tick dns; tick dns
tick dns; tick dns; tick dns
[ "$(grep -c restart "$tmp/actions")" = 2 ]
[ "$(tail -1 "$tmp/actions")" = stock ]
tick dns; tick dns; tick dns
[ "$(grep -c stock "$tmp/actions")" = 1 ]
rm "$tmp/.health-stop"
clock=$((clock+1801)); works=no
tick dns; tick dns; tick dns
[ "$(grep -c restart "$tmp/actions")" = 3 ]
[ "$(grep -c stock "$tmp/actions")" = 2 ]
echo 'health tests passed'

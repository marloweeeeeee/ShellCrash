#!/bin/sh
# Run the real CGI dispatcher, service action and locks on a disposable tree.
set -eu
cd "$(dirname "$0")"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/web/cgi-bin" "$root/runtime" "$root/app"
touch "$root/menu.sh" "$root/be6500.version" "$root/app/start.sh"
sed "s|/data/shellcrash-be6500/permanent.sh|$root/manager|g" panel-v2/profile >"$root/web/cgi-bin/profile"
sed '$d' permanent.sh >"$root/manager"
cat >>"$root/manager" <<'EOF'
base=$PWD runtime=$PWD/runtime live=$PWD/app shared=$PWD
profile_lock=$runtime/direct.lock lifecycle_lock=$base/life
profile_ours=no trial_code=
[ "$1" = service ] || exit 2
mkdir "$lifecycle_lock" 2>/dev/null || exit 75
life_inode=$(inode "$lifecycle_lock")
trap release_locks EXIT
owned_direct() { [ ! -e stock ]; }
read_release() { chosen=abc; }
active_digest() { echo abc; }
storage() { [ "$1" = bound ] && [ ! -e bad_disk ]; }
owns_core() { [ -e running ] && [ ! -e foreign ]; }
core_stopped() { [ ! -e running ]; }
stop_live() {
    [ -d "$profile_lock" ] && [ ! -e stop_fail ] || return 1
    echo stop >>events
    rm -f running
}
with_env() {
    [ -d "$profile_lock" ] || return 1
    echo "$1" >>events
    case "$1" in
        managed_start) touch running runtime/crash_start_time; [ ! -e unready ] ;;
        health_probe) [ ! -e unhealthy ] && echo ok ;;
        *) return 1 ;;
    esac
}
apply_tv_bypass() { echo tv >>events; [ ! -e tv_fail ]; }
managed_service "$2"
EOF
cd "$root"
request() {
    answer=$(printf '%s\n' "$1" | REMOTE_ADDR=127.0.0.1 HTTP_HOST=127.0.0.1:9998 \
        REQUEST_METHOD=POST CONTENT_TYPE=application/x-shellcrash QUERY_STRING=service \
        DOCUMENT_ROOT="$root/web" CONTENT_LENGTH=$((${#1}+1)) sh "$root/web/cgi-bin/profile")
    case "$answer" in *"$2"*) ;; *) echo "$answer"; exit 1 ;; esac
}
touch running
request invalid '400 Bad Request'
mkdir life; request stop busy; rmdir life
mkdir runtime/direct.lock; request restart busy; rmdir runtime/direct.lock
for guard in foreign stock bad_disk stop_fail; do
    touch "$guard"; request restart failed; rm "$guard"
done
request start failed
[ ! -e events ]
request stop stopped
[ -d .service-stopped ] && [ ! -e running ] || exit 1
request start started
[ ! -e .service-stopped ] && [ -e running ] || exit 1
: >events
request restart restarted
[ "$(cat events)" = "$(printf 'stop\nmanaged_start\ntv\nhealth_probe')" ]
for guard in unready tv_fail unhealthy; do
    touch "$guard"; request restart failed
    [ ! -e running ] && [ ! -e runtime/crash_start_time ] || exit 1
    rm "$guard"; request start started
done
[ ! -e life ] && [ ! -e runtime/direct.lock ] || exit 1
echo 'service tests passed'

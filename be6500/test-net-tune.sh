#!/bin/sh
# No real sysctls touched.
set -eu
cd "$(dirname "$0")"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
sed 's|^dir=.*|dir=./app|;s|^proc=.*|proc=./proc|' net-tune.sh > "$t/tune"
cd "$t"
grep -Fx 'proc=./proc' tune
grep -Fx 'dir=./app' tune
mkdir app tools
ln -s "$(command -v awk)" tools/awk
ln -s "$(command -v mkdir)" tools/mkdir
ln -s "$(command -v rmdir)" tools/rmdir
run() { PATH="$PWD/tools" /bin/sh tune "$1"; }
core=proc/sys/net/core
tcp=proc/sys/net/ipv4
mkdir -p "$core" "$tcp"
echo 212992 >"$core/rmem_max"
echo 212992 >"$core/wmem_max"
echo 212992 >"$core/rmem_default"
printf '4096\t131072\t6291456\n' >"$tcp/tcp_rmem"
echo '4096 16384 4194304' >"$tcp/tcp_wmem"
echo 'MemAvailable: 250000 kB' >proc/meminfo
run apply
[ "$(cat "$core/rmem_max")" = 212992 ]
touch app/.trial app/.permanent-managed
echo 'MemAvailable: 110000 kB' >proc/meminfo
run apply
[ "$(cat "$core/rmem_max")" = 212992 ]
echo 'MemAvailable: 250000 kB' >proc/meminfo
run apply
run apply
[ "$(cat "$core/rmem_max")" = 4194304 ]
[ "$(cat "$core/wmem_max")" = 4194304 ]
[ "$(cat "$core/rmem_default")" = 212992 ]
[ "$(cat "$tcp/tcp_rmem")" = '4096 131072 12582912' ]
[ "$(cat "$tcp/tcp_wmem")" = '4096 16384 8388608' ]
echo 5000000 >"$core/wmem_max"
run restore
[ "$(cat "$core/rmem_max")" = 212992 ]
[ "$(cat "$core/wmem_max")" = 5000000 ]
[ "$(cat "$tcp/tcp_rmem")" = '4096 131072 6291456' ]
[ "$(cat "$tcp/tcp_wmem")" = '4096 16384 4194304' ]
run apply
run disable
run apply
[ "$(cat "$core/rmem_max")" = 212992 ]
echo 'managed network limits OK'

#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Redirect only the fixture copy. No proc-root override in production.
sed -e 's|^proc=/proc$|proc=before|' -e 's/sleep "$seconds"/proc=after/' perf-baseline.sh > "$tmp/run"
cd "$tmp"
mkdir tools
ln -s "$(command -v awk)" tools/awk
ln -s "$(command -v cat)" tools/cat
printf '%s\n' '#!/bin/sh' '[ "$1" = -n ] && [ "$2" = net.core.wmem_max ] || exit 1' 'echo 212992' >tools/sysctl
chmod +x tools/sysctl
printf '#!/bin/sh\necho 12\n' > tools/pidof
chmod +x tools/pidof
for d in before after; do
    mkdir -p "$d/net" "$d/12" "$d/sys/net/ipv4"
    echo '4096 212992 6291456' > "$d/sys/net/ipv4/tcp_rmem"
    echo 'MemAvailable: 110000 kB' > "$d/meminfo"
    echo 'VmRSS: 40000 kB' > "$d/12/status"
done
echo '90.00 0' > before/uptime
echo '100.00 0' > after/uptime
echo 'cpu0 400 0 200 300 0 0 100 0' > before/stat
echo 'cpu0 800 0 400 400 0 0 400 0' > after/stat
echo 'NET_RX: 10000' > before/softirqs
echo 'NET_RX: 19000' > after/softirqs
printf ' CPU0\n 51: 100 GIC\n' > before/interrupts
printf ' CPU0\n 51: 905 GIC\n' > after/interrupts
echo '0 0000000f 00000001' > before/net/softnet_stat
echo '0 00000011 0000000b' > after/net/softnet_stat
printf 'Tcp: OutSegs RetransSegs\nTcp: 123 11\n' > before/net/snmp
printf 'Tcp: OutSegs RetransSegs\nTcp: 1200 14\n' > after/net/snmp
echo 'eth0: 8000000000 0 0 0 0 0 0 0 100 0 0 0' > before/net/dev
echo 'eth0: 8750000000 0 0 1 0 0 0 0 100 0 0 0' > after/net/dev
echo '12 (CrashCore) S 4 5 6 7 8 9 10 11 12 13 100 200 16 17 18 19 20 21 800' > before/12/stat
sed 's/100 200/400 300/' before/12/stat > after/12/stat
run() { PATH="$PWD/tools" /bin/sh run "$@"; }
run 10 eth0 > report
grep -Fx 'core/wmem_max=212992' report
grep -Fx 'core/rmem_max=NA' report
for line in 'cpu0 busy=90.0% softirq=30.0% NET_RX=9000 NET_TX=NA' \
 'softnet_dropped=2 time_squeeze=10 TcpOutSegs=1077 TcpRetransSegs=3' \
 'CrashCore_cpu_one_core=40.0% RSS_KiB=40000->40000' 'irq51 cpu0=805' \
 'eth0 rx_Mbps=600.00 tx_Mbps=0.00 rx_drop=1 tx_drop=0' 'ipv4/tcp_rmem=4096 212992 6291456'; do
    grep -Fx "$line" report
done
for arg in 0 181 01 -1 x; do if run "$arg" >/dev/null 2>&1; then exit 1; fi; done
if run 1 unknown >/dev/null; then exit 1; fi
sed -i 's/800$/900/' after/12/stat
echo 'NET_RX: 1' > after/softirqs
rm after/net/snmp
run 10 > report
grep -F 'NET_RX=NA' report
grep -Fx 'CrashCore=missing_or_changed' report
grep -F 'TcpOutSegs=NA TcpRetransSegs=NA' report
# Regular files cannot reproduce short reads from numeric Linux sysctls.
if [ -r /proc/sys/net/ipv4/tcp_rmem ]; then
    /bin/sh "$OLDPWD/perf-baseline.sh" 1 >live
    grep -Fx "ipv4/tcp_rmem=$(cat /proc/sys/net/ipv4/tcp_rmem)" live
fi

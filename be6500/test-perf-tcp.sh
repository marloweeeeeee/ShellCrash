#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ln -s "$(command -v awk)" "$tmp/awk"
ln -s /bin/true "$tmp/sleep"
run() { PATH="$tmp" /bin/sh perf-tcp.sh; }
if run >"$tmp/out"; then exit 1; fi
grep -Fx tcp_info=no_ss "$tmp/out"
cat > "$tmp/ss" <<'STUB'
#!/bin/sh
echo 'ESTAB 0 0 127.0.0.1:7890 127.0.0.1:45892 users:(("CrashCore",pid=17,fd=3))'
echo '  cubic rtt:999/1'
echo 'ESTAB 0 0 [::1]:123 [2001:db8::2]:443 users:(("CrashCore",pid=17,fd=4))'
echo '  skmem:(r256,rb4194304,t0,tb2048) cubic rtt:57.3/1.1 bytes_received:80000000 rcv_space:451000 extra:secret'
echo 'ESTAB 0 0 192.0.2.1:80 192.0.2.2:12000 users:(("other",pid=18,fd=5))'
echo '  cubic rtt:888/1'
STUB
chmod +x "$tmp/ss"
run >"$tmp/out"
[ "$(grep -Fc 'recv_alloc:256 recv_limit:4194304 rtt:57.3/1.1 bytes_received:80000000 rcv_space:451000' "$tmp/out")" = 3 ]
if grep -Eq 'secret|db8|pid|999|888|192\.0|127\.0' "$tmp/out"; then exit 1; fi
echo 'TCP sample checks passed'

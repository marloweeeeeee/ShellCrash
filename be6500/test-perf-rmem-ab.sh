#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -e 's|^key=.*|key=./mock-key|' -e 's|^lock=.*|lock=./mock-lock|' perf-rmem-ab.sh >"$tmp/test"
cd "$tmp"
grep -qx 'key=./mock-key' test
grep -qx 'lock=./mock-lock' test
cat >curl <<'MOCK'
#!/bin/sh
v=$(cat mock-key)
echo "$v" >>events
if [ "$v" = 4194304 ]; then
    case "$(cat mode)" in
        fail) exit 28 ;;
        signal) kill -TERM "$PPID"; exit 28 ;;
        short) echo '200 1024 1'; exit ;;
        external) echo 555555 >mock-key; exit 28 ;;
    esac
    echo '200 104857600 8'
else
    echo '200 104857600 10'
fi
MOCK
chmod +x curl
run() { printf '%s\n' 'https://test.invalid/100M' | PATH="$PWD:$PATH" /bin/sh test --temporary-rmem >out 2>&1; }
echo 212992 >mock-key
echo ok >mode
run
grep -Fx 'B_faster=5/5 median_change=+25.00%' out
[ "$(wc -l <events)" -eq 10 ]
[ "$(cat mock-key)" = 212992 ]
for m in fail signal short; do
    echo "$m" >mode
    if run; then exit 1; fi
    [ "$(cat mock-key)" = 212992 ] && [ ! -d mock-lock ] || exit 1
done
echo external >mode
if run; then exit 1; fi
[ "$(cat mock-key)" = 555555 ]
grep -F WARNING out
echo 'mock A/B passed'

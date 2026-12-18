#!/bin/sh
# Manual, temporary experiment. Never sourced by the service or installer.
set -eu
umask 077
LC_ALL=C
export LC_ALL
[ "$#" = 1 ] && [ "$1" = --temporary-rmem ] || {
    echo 'Usage: sh perf-rmem-ab.sh --temporary-rmem (public HTTPS file URL on stdin)' >&2
    exit 2
}
key=/proc/sys/net/core/rmem_max
lock=/tmp/sc-perf-rmem.lock
a=212992
b=4194304
IFS= read -r url || exit 2
case "$url" in
    *[[:space:]]*|*'@'*|*'?'*|*'#'*|*'"'*|*'\'*) exit 2 ;;
    https://?*/*) ;;
    *) exit 2 ;;
esac
command -v curl >/dev/null && command -v awk >/dev/null || exit 1
[ -w "$key" ] && [ "$(cat "$key")" = "$a" ] || { echo unexpected_baseline >&2; exit 1; }
mkdir "$lock" || exit 1
owned=0
restore() {
    [ "$owned" = 1 ] || return 0
    value=$(cat "$key") || return 1
    case "$value" in
        "$b") printf '%s\n' "$a" >"$key" || return 1 ;;
        "$a") ;;
        *) return 1 ;;
    esac
    [ "$(cat "$key")" = "$a" ] || return 1
    owned=0
}
finish() {
    rc=$?
    trap - EXIT
    trap '' HUP INT TERM
    if ! restore || [ "$(cat "$key")" != "$a" ]; then
        echo 'WARNING: check net.core.rmem_max manually' >&2
        exit 1
    fi
    echo "verified_rmem_max=$a"
    rmdir "$lock"
    exit "$rc"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
rows=
size=
for pair in 1 2 3 4 5; do
    case "$pair" in 2|4) order='B A' ;; *) order='A B' ;; esac
    for arm in $order; do
        [ "$(cat "$key")" = "$a" ] || exit 1
        target=$a
        if [ "$arm" = B ]; then
            target=$b
            owned=1
            printf '%s\n' "$target" >"$key"
        fi
        [ "$(cat "$key")" = "$target" ] || exit 1
        result=$(curl -q -fgsS --proto '=https' --proxy http://127.0.0.1:7890 --noproxy '' \
            --http1.1 --connect-timeout 8 --max-time 60 --max-filesize 104857600 \
            -o /dev/null -w '%{http_code} %{size_download} %{time_total}' "$url") || exit 1
        [ "$(cat "$key")" = "$target" ] || exit 1
        restore || exit 1
        IFS=' ' read -r code bytes elapsed extra <<DATA
$result
DATA
        [ "$code" = 200 ] && [ -z "$extra" ] || exit 1
        case "$bytes" in 100000000|104857600) ;; *) echo unexpected_size >&2; exit 1 ;; esac
        [ -z "$size" ] || [ "$size" = "$bytes" ] || exit 1
        size=$bytes
        speed=$(awk -v n="$bytes" -v t="$elapsed" 'BEGIN {
            if(t !~ /^[0-9]+([.][0-9]+)?$/ || t+0<=0) exit 1
            printf "%.3f",n*8/t/1000000
        }')
        echo "pair=$pair arm=$arm bytes=$bytes sec=$elapsed Mbps=$speed"
        rows="$rows$pair $arm $speed
"
    done
done
printf '%s' "$rows" | awk '
{rate[$1,$2]=$3}
END {
    for(i=1;i<=5;i++){
        d[i]=100*(rate[i,"B"]/rate[i,"A"]-1)
        if(d[i]>0) wins++
        printf "pair=%d change=%+.2f%%\n",i,d[i]
    }
    for(i=1;i<=5;i++)for(j=i+1;j<=5;j++)if(d[j]<d[i]){
        t=d[i]; d[i]=d[j]; d[j]=t
    }
    printf "B_faster=%d/5 median_change=%+.2f%%\n",wins,d[3]
}'

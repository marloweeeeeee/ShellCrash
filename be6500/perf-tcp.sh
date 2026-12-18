#!/bin/sh
# Read-only samples during one isolated proxy download. Never print endpoints.
set -u
LC_ALL=C
export LC_ALL
command -v ss >/dev/null 2>&1 || { echo tcp_info=no_ss; exit 1; }
for sample in 1 2 3; do
    if ! raw=$(ss -tinmp 2>/dev/null); then
        echo tcp_info=ss_unavailable
        exit 1
    fi
    printf '%s\n' "$raw" | awk -v sample="$sample" '
    function flush() {
        if (matchcore && info!="") {
            count++
            if (count<=8) print "sample=" sample,"row=" count,info
        }
        info="";matchcore=0
    }
    $1=="ESTAB" {
        flush()
        matchcore=($0 ~ /"CrashCore"/ && $5 !~ /^(127\.|\[::1\]:|\[::ffff:127\.)/)
        next
    }
    matchcore {
        for(i=1;i<=NF;i++){
            x=$i
            if (x ~ /^(rtt|rto|cwnd|rcv_space|rcv_ssthresh|bytes_received|bytes_sent|retrans|wscale|snd_wnd|mss|rcvmss|advmss):[0-9.,\/]+$/)
                info=info " " x
            if (x ~ /^skmem:\(r[0-9]+,rb[0-9]+,/) {
                split(x,a,",")
                info=info " recv_alloc:" substr(a[1],9) " recv_limit:" substr(a[2],3)
            }
        }
    }
    END {flush(); if(!count) print "sample=" sample,"tcp_info=no_matching_socket"}'
    [ "$sample" = 3 ] || sleep 2
done

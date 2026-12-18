#!/bin/sh
# Standalone, read-only. Sample while a LAN client runs a sustained transfer.
set -u
LC_ALL=C
export LC_ALL
seconds=${1:-30}
dev=${2:-}
usage() { echo 'usage: sh perf-baseline.sh [1..180 seconds] [interface]' >&2; exit 2; }
[ "$#" -le 2 ] || usage
case "$seconds" in ''|0*|*[!0-9]*|????*) usage ;; esac
[ "$seconds" -le 180 ] || usage
case "$dev" in *[!A-Za-z0-9_.-]*|.|..) usage ;; esac
proc=/proc
snapshot() {
    pid=$(pidof CrashCore 2>/dev/null) || pid=
    case "$pid" in ''|*[!0-9]*) pid=none ;; esac
    awk -v root="$proc" -v pid="$pid" -v dev="$dev" '
    function hex(v,   i,x,y) {
        x=0
        for(i=1;i<=length(v);i++){
            y=index("0123456789abcdef",tolower(substr(v,i,1)))-1
            if(y<0) return -1
            x=x*16+y
        }
        return x
    }
    function openfile(name){ f=root "/" name }
    function done(){ close(f) }
    BEGIN {
        openfile("uptime")
        if((getline < f)!=1) exit 1
        print "sample",$1
        done()
        openfile("stat")
        while((getline < f)>0) if($1~/^cpu[0-9]+$/){
            total=0
            for(i=2;i<=9;i++) total+=$i
            printf "%s %.0f %.0f %.0f\n",$1,total,$5+$6,$8
        }
        done()
        openfile("softirqs")
        while((getline < f)>0) if($1=="NET_RX:" || $1=="NET_TX:"){
            for(i=2;i<=NF;i++) print substr($1,1,6) (i-2),$i
        }
        done()
        openfile("interrupts")
        if((getline < f)>0){
            n=NF
            while((getline < f)>0) if($1~/^[0-9]+:$/){
                for(i=1;i<=n;i++) if($(i+1)~/^[0-9]+$/) print "irq" $1 (i-1),$(i+1)
            }
        }
        done()
        openfile("net/softnet_stat")
        row=0
        while((getline < f)>0){
            row++
            drop+=hex($2); squeeze+=hex($3)
        }
        if(row) printf "softnet %.0f %.0f\n",drop,squeeze
        done()
        openfile("net/snmp")
        while((getline < f)>0) if($1=="Tcp:"){
            for(i=2;i<=NF;i++) key[i]=$i
            if((getline < f)>0 && $1=="Tcp:") for(i=2;i<=NF;i++)
                if(key[i]=="OutSegs" || key[i]=="RetransSegs") print key[i],$i
            break
        }
        done()
        if(dev!=""){
            openfile("net/dev")
            while((getline < f)>0) if($1==dev ":") print "link",$2,$10,$5,$13
            done()
        }
        openfile("meminfo")
        while((getline < f)>0) if($1=="MemAvailable:") print "ram",$2
        done()
        if(pid!="none"){
            openfile(pid "/stat")
            if((getline < f)>0 && $2=="(CrashCore)") print "core",pid,$22,$14,$15
            done()
            openfile(pid "/status")
            while((getline < f)>0) if($1=="VmRSS:") print "rss",$2
            done()
        }
    }'
}
for key in core/rmem_default core/rmem_max core/wmem_default core/wmem_max ipv4/tcp_rmem ipv4/tcp_wmem ipv4/tcp_moderate_rcvbuf ipv4/tcp_congestion_control; do
    file=$proc/sys/net/$key
    # Some shells read one byte at a time. Numeric proc handlers can
    # return EOF on the next offset, silently leaving just the first digit.
    val=$(cat "$file" 2>/dev/null) || val=
    if [ -z "$val" ] && command -v sysctl >/dev/null 2>&1; then
        val=$(sysctl -n "net.${key%/*}.${key#*/}" 2>/dev/null) || val=
    fi
    val=${val:-NA}
    printf '%s=%s\n' "$key" "$val"
done
echo "Sampling ${seconds}s" >&2
{ snapshot && sleep "$seconds" && snapshot; } | awk -v dev="$dev" '
$1=="sample" { t[++s]=$2; next }
{
    for(i=2;i<=NF;i++) v[s,$1,i]=$i
    if($1~/^cpu[0-9]+$/ && s==1) cpus++
    if($1~/^irq/ && s==1) irqs[$1]=1
}
function delta(k,i,  x) {
    if(!((1,k,i) in v) || !((2,k,i) in v)) return -1
    x=v[2,k,i]-v[1,k,i]
    return x<0 ? -1 : x
}
function fmt(x){return x<0 ? "NA" : sprintf("%.0f",x)}
function pair(k){
    if(!((1,k,2) in v) || !((2,k,2) in v)) return "NA"
    return v[1,k,2] "->" v[2,k,2]
}
END {
    dt=t[2]-t[1]
    if(s!=2 || dt<=0 || !cpus){ print "invalid_sample"; exit 1 }
    printf "seconds=%.2f MemAvailable_KiB=%s\n",dt,pair("ram")
    for(i=0;i<cpus;i++){
        k="cpu" i
        total=delta(k,2); idle=delta(k,3); soft=delta(k,4)
        if(total<=0 || idle<0 || soft<0 || idle>total){print "invalid_cpu_sample"; exit 1}
        ticks+=total
        printf "%s busy=%.1f%% softirq=%.1f%% NET_RX=%s NET_TX=%s\n",k,100*(total-idle)/total,100*soft/total,fmt(delta("NET_RX" i,2)),fmt(delta("NET_TX" i,2))
    }
    if(v[1,"core",2]!="" && v[1,"core",2]==v[2,"core",2] && v[1,"core",3]==v[2,"core",3] && delta("core",4)>=0 && delta("core",5)>=0)
        printf "CrashCore_cpu_one_core=%.1f%% RSS_KiB=%s\n",100*cpus*(delta("core",4)+delta("core",5))/ticks,pair("rss")
    else print "CrashCore=missing_or_changed"
    printf "softnet_dropped=%s time_squeeze=%s TcpOutSegs=%s TcpRetransSegs=%s\n",fmt(delta("softnet",2)),fmt(delta("softnet",3)),fmt(delta("OutSegs",2)),fmt(delta("RetransSegs",2))
    for(j=1;j<=3;j++){
        best=0
        for(k in irqs) if(delta(k,2)>best){ best=delta(k,2);top=k }
        if(!best) break
        split(top,a,":")
        printf "%s cpu%s=%.0f\n",a[1],a[2],best
        delete irqs[top]
    }
    if(dev!=""){
        if(delta("link",2)<0 || delta("link",3)<0){ print "invalid_interface_sample"; exit 1 }
        printf "%s rx_Mbps=%.2f tx_Mbps=%.2f rx_drop=%s tx_drop=%s\n",dev,8*delta("link",2)/dt/1000000,8*delta("link",3)/dt/1000000,fmt(delta("link",4)),fmt(delta("link",5))
    }
}'

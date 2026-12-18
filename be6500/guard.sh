# Explicit block YAML only for the router-facing settings. Mihomo validates the rest.
direct_preflight() {
    [ "$redir_mod" = Mix ] && [ "$firewall_area" = 1 ] &&
        [ "$firewall_mod" = iptables ] && [ "$crashcore" = meta ] ||
        { echo "直链预览版仅支持 Mihomo + Mix + iptables 局域网模式。"; return 1; }
    awk -v fake="${fakeip4:-198.18.0.1/16}" -v mix="$mix_port" -v redir="$redir_port" -v db="$db_port" \
        -v dns="$dns_redir_port" -v mark="$routing_mark" '
    function need(k,expected) {
        if (n[k]!=1 || v[k]!=expected) {
            print "配置缺失、重复或不匹配: " k " (需要 " expected ")"; bad=1
        }
    }
    /^[[:space:]]*(#|$)/ {next}
    {
        sub(/\r$/, ""); sub(/[ \t]+#.*/, ""); sub(/[ \t]+$/, "")
        depth=match($0,/[^ ]/)-1
        if (!depth) { section=""; indent=0 }
        if (!match($0,/^ *[A-Za-z0-9_-]+:/)) next
        key=substr($0,depth+1,RLENGTH-depth-1)
        val=substr($0,RLENGTH+1); sub(/^ +/,"",val)
        if (val ~ /^".*"$/ || val ~ /^\047.*\047$/) val=substr(val,2,length(val)-2)
        if (!depth) {
            if (key=="dns" || key=="tun") { section=key; if(val!="") {print key " 请使用分行缩进的 block YAML"; bad=1} }
        } else {
            if (!section) next
            if (!indent) indent=depth
            if (depth!=indent) next
            key=section "." key
        }
        v[key]=val; n[key]++
    }
    END {
        need("mixed-port",mix); need("redir-port",redir); need("allow-lan","true")
        need("routing-mark",mark)
        need("dns",""); need("dns.enable","true")
        if(n["dns.listen"]!=1 || v["dns.listen"] !~ /^(:|0\.0\.0\.0:|\[::\]:)[0-9]+$/ ||
           v["dns.listen"] !~ (":" dns "$")) {print "dns.listen 需要通配地址及端口 " dns;bad=1}
        if(n["external-controller"]!=1 || v["external-controller"] !~ /^(:|127\.0\.0\.1:|0\.0\.0\.0:|\[::\]:)[0-9]+$/ ||
           v["external-controller"] !~ (":" db "$")) {print "external-controller 端口应为 " db;bad=1}
        need("tun",""); need("tun.enable","true"); need("tun.device","utun")
        need("tun.auto-route","false")
        if (v["dns.enhanced-mode"]!="fake-ip" || v["dns.fake-ip-range"]!=fake)
            print "警告: 请核对 fake-ip 模式与路由器网段 " fake
        exit bad ? 1 : 0
    }' "$1"
}

direct_api() {
    printf 'Authorization: Bearer %s\n' "$secret" |
        curl -q -fsS --noproxy '*' --connect-timeout 1 --max-time 2 \
            -H @- "http://127.0.0.1:$db_port/$1" 2>/dev/null
}

direct_now() {
    read -r up rest < /proc/uptime || return 1
    echo "${up%%.*}"
}

# One monotonic budget, including time spent in API requests.
direct_wait() {
    since=$(direct_now) || return 1
    limit=$((since + 60))
    while :; do
        direct_ready && return 0
        status=$?
        now=$(direct_now) || return 1
        if [ "$now" -ge "$limit" ]; then
            case "$status" in
                2) echo "控制器无响应，请检查端口及 secret 是否一致。" >&2 ;;
                3) echo "规则或节点资源未就绪，请检查链接、缓存及 Lua cjson。" >&2 ;;
                *) echo "请检查 utun、DNS 和代理端口。" >&2 ;;
            esac
            return 1
        fi
        sleep 2
    done
}

direct_ready() (
    ip link show dev utun >/dev/null 2>&1 || exit 1
    netstat -lnp 2>/dev/null | awk -v d="$dns_redir_port" -v m="$mix_port" -v r="$redir_port" '
        /\/CrashCore/ && $4 ~ /^(0\.0\.0\.0:|:::|\[::\]:)/ {
            port=$4; sub(/^.*:/,"",port)
            if ($1 ~ /^tcp/ && /LISTEN/) tcp[port]=1
            if ($1 ~ /^udp/) udp[port]=1
        }
        END { exit !(tcp[d] && udp[d] && tcp[m] && tcp[r]) }' || exit 1
    direct_api version | grep -q '"version"' || exit 2
    for kind in rules proxies; do
        case "$kind" in rules) section=rule-providers ;; proxies) section=proxy-providers ;; esac
        grep -Eq "^[\"']?$section[\"']?:" "$TMPDIR/config.yaml" || continue
        direct_api "providers/$kind" | lua "$CRASHDIR/libs/provider_check.lua" "$kind" || exit 3
    done
)

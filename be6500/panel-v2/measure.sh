    measure_node() {
        route=$(query_nodes measure) || { echo measure_inventory >&2; exit 1; }
        delay=$(printf 'Authorization: Bearer %s\n' "$secret" |
            curl -q -fsS --noproxy '*' --connect-timeout 1 --max-time 6 -H @- \
            "http://127.0.0.1:$db_port/$route?timeout=4000&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204" 2>/dev/null) ||
            { echo measure_request >&2; exit 1; }
        printf '%s' "$delay" | lua "$CRASHDIR/libs/nodes.lua" delay 2>/dev/null ||
            { echo measure_response >&2; exit 1; }
    }

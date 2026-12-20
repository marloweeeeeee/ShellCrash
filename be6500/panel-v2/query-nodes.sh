    query_nodes() {
        inventory=$(direct_api proxies) || return 1
        sources=
        case "$1" in
            groups|measure)
                sources=$(direct_api providers/proxies) || {
                    [ "$1" = groups ] || return 1
                    sources=
                } ;;
        esac
        # JSON strings cannot contain literal LF. Flatten only formatting.
        {
            printf '%s\n%s\n' "$group" "$node"
            [ -z "$sources" ] || printf '%s' "$sources" | tr -d '\n'
            printf '\n%s' "$inventory"
        } | lua "$CRASHDIR/libs/nodes.lua" "$1" "$TMPDIR/config.yaml"
    }

web_restore() (
    . "$CRASHDIR/libs/web_save.sh" || exit 1
    data=$(get_save) || exit 1
    pin_file=-
    if [ -f "$CRASHDIR/.permanent-managed" ]; then panel_pins || exit 1; fi
    changes=$(printf '%s' "$data" | lua "$CRASHDIR/libs/nodes.lua" changes "$CRASHDIR/configs/web_save" "$pin_file") || exit 1
    while IFS=' ' read -r path body; do
        [ -n "$path" ] || continue
        printf 'Authorization: Bearer %s\n' "$secret" |
            curl -q -fsS --noproxy '*' --connect-timeout 1 --max-time 2 -H @- \
            -X PUT -H 'Content-Type: application/json' --data-binary "$body" \
            "http://127.0.0.1:$db_port/proxies/$path" >/dev/null || exit 1
    done <<CHANGES
$changes
CHANGES
)

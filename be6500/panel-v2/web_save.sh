# Current mount only. Persistent choices remain owned by permanent-selection.
get_save() {
    case "$db_port" in ''|*[!0-9]*) return 1 ;; esac
    printf 'Authorization: Bearer %s\n' "$secret" |
        curl -q -fsS --noproxy '*' --connect-timeout 1 --max-time 2 -H @- \
        "http://127.0.0.1:$db_port/proxies" 2>/dev/null
}
web_save() (
    umask 077
    file=$CRASHDIR/configs/web_save
    data=$(get_save) || exit 1
    tmp=$(mktemp "$file.XXXXXX") || exit 1
    trap 'rm -f "$tmp"' EXIT
    printf '%s' "$data" | lua "$CRASHDIR/libs/nodes.lua" snapshot >"$tmp" || exit 1
    cmp -s "$tmp" "$file" || mv -f "$tmp" "$file"
)

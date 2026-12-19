# Sourced only by the managed runtime. Writes run under the lifecycle lock.
panel_pins() {
    pin_path=/data/userdisk/shellcrash-be6500/state/pins.v1
    pin_file=-
    [ ! -L "$pin_path" ] || return 1
    if [ -e "$pin_path" ]; then
        [ -f "$pin_path" ] && [ "$(stat -c %u:%a:%h "$pin_path")" = 0:600:1 ] || return 1
        pin_file=$pin_path
    fi
}
panel_lua() {
    lua "$CRASHDIR/libs/dashboard.lua" "$1" "$pin_file" "$CRASHDIR" "${2:-}" "$TMPDIR"
}
panel_revision() {
    direct_select "" && printf '%s-%s' "$direct_slot" "$applied"
}
panel_overview() (
    panel_pins || exit 1
    info=$(direct_status) || exit 1
    mode='{}'
    list='{"groups":[]}'
    case "$info" in
        *'"running":true'*)
            mode=$(permanent_panel_control_locked mode) || mode='{}'
            list=$(permanent_direct_nodes groups) || list='{"groups":[],"unavailable":true}' ;;
    esac
    revision=$(panel_revision) || exit 1
    printf '%s\n%s\n%s' "$info" "$mode" "$list" | panel_lua overview "$revision"
)
panel_pin() (
    umask 077
    IFS= read -r group && IFS= read -r node || exit 1
    panel_pins && [ ! -d "$TMPDIR/direct.lock" ] || exit 1
    list='{"groups":[]}'
    if [ "$1" = pin ]; then
        [ "$(permanent_panel_control_locked mode)" = '{"mode":"rule"}' ] || exit 1
        list=$(permanent_direct_nodes groups) || exit 1
    fi
    next=$(printf '%s\n%s\n%s' "$group" "$node" "$list" | panel_lua "$1") || exit 1
    if [ "$1" = pin ]; then permanent_record_selection || exit 1; fi
    if [ "$next" = '{}' ]; then
        rm -f "$pin_path" || exit 1
        printf '%s\n' '{"result":"unpin"}'
        exit 0
    fi
    tmp="$pin_path.new"
    [ ! -L "$tmp" ] && rm -f "$tmp" || exit 1
    (set -C; printf '%s\n' "$next" >"$tmp") && mv -f "$tmp" "$pin_path" ||
        { rm -f "$tmp"; exit 1; }
    printf '{"result":"%s"}\n' "$1"
)
panel_restore_pins() (
    panel_pins || exit 1
    [ "$pin_file" != - ] || exit 0
    if panel_lua mode >/dev/null 2>&1; then exit 0; fi
    [ "$(permanent_panel_control_locked mode)" = '{"mode":"rule"}' ] || exit 1
    list=$(permanent_direct_nodes groups) || exit 1
    plan=$(printf '\n\n%s' "$list" | panel_lua plan) || exit 1
    [ -n "$plan" ] || exit 0
    while IFS=' ' read -r path body; do
        printf 'Authorization: Bearer %s\n' "$secret" |
            curl -q -fsS --noproxy '*' --max-time 2 -H @- -X PUT -H 'Content-Type: application/json' \
                --data-binary "$body" "http://127.0.0.1:$db_port/proxies/$path" >/dev/null || exit 1
    done <<PLAN
$plan
PLAN
    list=$(permanent_direct_nodes groups) || exit 1
    printf '\n\n%s' "$list" | panel_lua verify
)

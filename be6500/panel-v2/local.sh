# Managed v2 only. The v1 bind stays read-only to this code for downgrade.
profile_paths() {
    state_dir=/data/userdisk/shellcrash-be6500/state
    profiles=$state_dir/profiles
    legacy=$CRASHDIR/configs/direct
    p_lock=$TMPDIR/direct.lock
    IFS= read -r old_slot <"$legacy/active" || return 1
    case "$old_slot" in a|b|c) ;; *) return 1;; esac
    baseline=$legacy/$old_slot/config.yaml
}
profile_lua() (
    if [ "$1" = render ]; then
        hash=$(sha256sum <"$4") || exit 1
        set -- "$@" "${hash%% *}"
    fi
    lua "$CRASHDIR/libs/local.lua" "$@" 2>/dev/null
)
private_profile() {
    [ ! -L "$1" ] && [ -f "$1" ] && [ "$(stat -c %u:%a:%h "$1")" = 0:600:1 ]
}
profile_dir() {
    [ -d "$profiles" ] && [ "$(readlink -f "$profiles")" = "$profiles" ] &&
        [ "$(stat -c %u:%a "$profiles")" = 0:700 ] &&
        [ "$(stat -c %d "$profiles")" = "$(stat -c %d "$state_dir")" ]
}
profile_active() {
    profile_dir && private_profile "$profiles/active" &&
        IFS= read -r direct_slot <"$profiles/active" || return 1
    case "$direct_slot" in a|b) ;; *) return 1;; esac
    [ "$(wc -c <"$profiles/active")" -eq 2 ]
}
profile_files() {
    template=$profiles/$1.yaml
    address=$profiles/$1.url
    private_profile "$template" && private_profile "$address"
}
direct_select() {
    profile_paths && profile_dir || return 1
    if [ "$1" = boot ] && [ -f "$p_lock/pending" ]; then
        IFS= read -r owner <"$p_lock/owner" || return 1
        case "$owner" in ''|*[!0-9]*) return 1;; esac
        [ -d "/proc/$owner" ] && IFS= read -r direct_slot <"$p_lock/pending" || return 1
        case "$direct_slot" in a|b) ;; *) return 1;; esac
    else
        profile_active || return 1
    fi
    profile_files "$direct_slot" || return 1
    applied=$(stat -c %Y "$template") || return 1
    if [ "$1" = boot ]; then
        core_config=$(mktemp "$TMPDIR/local.XXXXXX") || return 1
        profile_lua render "$baseline" "$template" "$address" "$core_config" ||
            { rm -f "$core_config"; return 1; }
    fi
}
direct_status() (
    direct_select "" || exit 1
    running=false
    pidof CrashCore >/dev/null && running=true
    printf '{"slot":"%s","applied_at":%s,"running":%s,"can_rollback":false}\n' "$direct_slot" "$applied" "$running"
)
profile_store() (
    permanent_slots before-index "$legacy" && profile_dir || exit 1
    df -Pk "$state_dir" | awk 'END{exit !(NF>=6 && $4~/^[0-9]+$/ && $4>=1100)}' || exit 1
    for kind in yaml url; do
        dest=$profiles/$1.$kind
        [ ! -L "$dest" ] && { [ ! -e "$dest" ] || private_profile "$dest"; } || exit 1
        rm -f "$dest.new" &&
            (set -C; cat "$p_lock/$kind" >"$dest.new") &&
            cmp -s "$p_lock/$kind" "$dest.new" && mv -f "$dest.new" "$dest" || exit 1
    done
    sync
)
profile_commit() (
    profile_paths && profile_dir && permanent_slots before-index "$legacy" || exit 1
    IFS= read -r candidate <"$p_lock/pending" || exit 1
    case "$candidate" in a|b) ;; *) exit 1;; esac
    profile_files "$candidate" || exit 1
    rm -f "$profiles/active.new" &&
        (set -C; printf '%s\n' "$candidate" >"$profiles/active.new") &&
        mv -f "$profiles/active.new" "$profiles/active" || exit 1
    sync || :
)
profile_init() (
    umask 077
    profile_paths && permanent_slots bound "$legacy" || exit 1
    if [ -e "$profiles/active" ] || [ -L "$profiles/active" ]; then
        direct_select ""; exit $?
    fi
    [ -d "$profiles" ] || mkdir "$profiles" || exit 1
    profile_dir && profile_lua split "$baseline" "$p_lock/yaml" "$p_lock/url" &&
        profile_lua render "$baseline" "$p_lock/yaml" "$p_lock/url" "$p_lock/rendered" &&
        cmp -s "$baseline" "$p_lock/rendered" &&
        direct_preflight "$p_lock/rendered" && profile_store a &&
        echo a >"$p_lock/pending"
)
profile_prepare() (
    umask 077
    direct_select "" && [ "$crashcore" = meta ] || exit 1
    case "$1" in
        upload-config) input=yaml; cp "$address" "$p_lock/url" || exit 1 ;;
        set-subscription) input=url; cp "$template" "$p_lock/yaml" || exit 1 ;;
        *) exit 1 ;;
    esac
    # Read exactly the declared number of bytes, including any NUL. Lua rejects
    # binary bodies and truncated uploads before the candidate reaches flash.
    profile_lua receive "$p_lock/$input" "$2" &&
        profile_lua render "$baseline" "$p_lock/yaml" "$p_lock/url" "$p_lock/rendered" &&
        direct_preflight "$p_lock/rendered" || exit 21
    if cmp -s "$template" "$p_lock/yaml" && cmp -s "$address" "$p_lock/url"; then
        cmp -s "$TMPDIR/config.yaml" "$p_lock/rendered" && direct_ready || exit 23
        exit 20
    fi
    panel_pins || exit 21
    profile_lua inspect "$p_lock/rendered" "$pin_file" || exit 24
    if [ "$1" = set-subscription ]; then
        IFS= read -r url <"$p_lock/url" || exit 21
        printf 'url = "%s"\n' "$url" | curl -q -gfsS --proto '=https' --noproxy '*' \
            --connect-timeout 5 --max-time 25 --max-filesize 2097152 --config - \
            -o "$p_lock/provider" 2>/dev/null &&
            profile_lua members "$p_lock/provider" "$pin_file" || exit 25
    fi
    "$BINDIR/CrashCore.raw" -t -d "$BINDIR" -f "$p_lock/rendered" >/dev/null 2>&1 || exit 21
    next=a; [ "$direct_slot" != a ] || next=b
    profile_store "$next" && echo "$next" >"$p_lock/pending" || exit 22
)
fleet_info() (
    permanent_panel_controller GET providers/proxies/fleet | profile_lua fleet
)
fleet_update() (
    [ ! -d "$TMPDIR/direct.lock" ] && pidof CrashCore >/dev/null || exit 26
    fleet_info >/dev/null || exit 25
    code=$(permanent_panel_controller PUT providers/proxies/fleet) || exit 27
    [ "$code" = 204 ] || exit 25
    rm -f "$CRASHDIR"/configs/.ms-*
    panel_pins || exit 24
    if [ "$pin_file" != - ]; then
        list=$(permanent_direct_nodes groups) || exit 27
        printf '\n\n%s' "$list" | panel_lua verify || exit 24
    fi
    fleet_info || exit 27
)
profile_read() (
    direct_select "" || exit 1
    case "$1" in
        subscription) fleet_info ;;
        update-subscription) fleet_update ;;
        download-config) profile_lua export "$baseline" "$template" "$address" ;;
        config-info) printf '{"bytes":%s,"applied":%s}\n' "$(stat -c %s "$template")" "$applied" ;;
        *) exit 1 ;;
    esac
)
profile_verify() (
    panel_restore_pins && fleet_info >/dev/null
)

# ABI 3: commit one validated object by same-filesystem rename. No live index.
profile_paths() {
    state_dir=/data/userdisk/shellcrash-be6500/state
    profiles=$state_dir/local9
    bound_path=$CRASHDIR/configs/direct
    p_lock=$TMPDIR/direct.lock
    direct_slot=
    baseline=$profiles/config.yaml
    template=$baseline
    address=$profiles/subscription.url
    private=$profiles/private.json
}
profile_lua() (
    if [ "$1" = render ]; then
        hash=$(sha256sum <"$4") || exit 1
        set -- "$1" "$2" "$3" "$4" "$5" "${hash%% *}" "$6"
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
profile_render() {
    profile_lua render "$baseline" "$template" "$address" "$1" "$private"
}
direct_select() {
    profile_paths && profile_dir || return 1
    if [ "$1" = boot ] && [ -f "$p_lock/pending" ]; then
        IFS= read -r owner <"$p_lock/owner" || return 1
        case "$owner" in ''|*[!0-9]*) return 1;; esac
        [ -d "/proc/$owner" ] && IFS= read -r pending <"$p_lock/pending" || return 1
        case "$pending" in
            migrate) template=$template.new; baseline=$template; address=$address.new; private=$private.new ;;
            recover) template=$template.new; baseline=$template ;;
            yaml) template=$template.new ;;
            url) address=$address.new ;;
            *) return 1 ;;
        esac
    fi
    private_profile "$template" && private_profile "$address" && private_profile "$private" || return 1
    applied=$(stat -c %Y "$template") || return 1
    if [ "$1" = boot ]; then
        core_config=$(mktemp "$TMPDIR/local.XXXXXX") || return 1
        profile_render "$core_config" || { rm -f "$core_config"; return 1; }
    fi
}
direct_status() (
    direct_select "" || exit 1
    running=false
    pidof CrashCore >/dev/null && running=true
    printf '{"slot":"%s","applied_at":%s,"running":%s,"can_rollback":false}\n' "$direct_slot" "$applied" "$running"
)
profile_stage() (
    umask 077
    dest=$2.new
    rm -f "$dest" && (set -C; cat "$1" >"$dest") && private_profile "$dest" &&
        cmp -s "$1" "$dest"
)
profile_publish() {
    private_profile "$1.new" && { [ ! -e "$1" ] || private_profile "$1"; } &&
        [ ! -L "$1" ] && mv -f "$1.new" "$1"
}
profile_commit() (
    profile_paths && profile_dir && permanent_slots before-index "$bound_path" || exit 1
    IFS= read -r pending <"$p_lock/pending" || exit 1
    sync || exit 1
    case "$pending" in
        migrate)
            [ ! -e "$template" ] && profile_publish "$private" && profile_publish "$address" &&
                sync && profile_publish "$template" || exit 1 ;;
        recover) profile_publish "$template" || exit 1; rm -f "$profiles/deleted" || : ;;
        yaml) profile_publish "$template" || exit 1 ;;
        url) profile_publish "$address" || exit 1 ;;
        *) exit 1 ;;
    esac
    sync || :
)
profile_space() {
    df -Pk "$state_dir" | awk 'END{exit !(NF>=6 && $4~/^[0-9]+$/ && $4>=1100)}'
}
profile_init() (
    umask 077
    profile_paths && permanent_slots bound "$bound_path" && profile_dir || exit 1
    if [ -e "$template" ] || [ -L "$template" ]; then
        direct_select "" || exit 1
        rm -f "$template.new" "$address.new" "$private.new" "$profiles/deleted"
        exit $?
    fi
    if [ -e "$profiles/deleted" ]; then
        [ -n "${rescue:-}" ] && private_profile "$rescue/accepted" &&
            profile_lua render "$rescue/guard" "$rescue/accepted" "$address" "$p_lock/rendered" "$private" &&
            direct_preflight "$p_lock/rendered" &&
            profile_space && profile_stage "$rescue/accepted" "$template" &&
            echo recover >"$p_lock/pending"
        exit $?
    fi
    # v0.8 is the migration source. Never fall back to a stale v0.7 template.
    old=$state_dir/profiles
    profile_space && [ "$(readlink -f "$old")" = "$old" ] &&
        [ "$(stat -c %u:%a "$old")" = 0:700 ] && private_profile "$old/active" &&
        [ "$(wc -c <"$old/active")" -eq 2 ] && IFS= read -r slot <"$old/active" &&
        IFS= read -r orig <"$state_dir/direct/active" || exit 1
    case "$slot:$orig" in [ab]:[abc]) ;; *) exit 1;; esac
    source=$state_dir/direct/$orig/config.yaml
    private_profile "$old/$slot.yaml" && private_profile "$old/$slot.url" &&
        profile_lua split "$source" "$p_lock/url" || exit 1
    hash=$(sha256sum <"$p_lock/url") || exit 1
    profile_lua migrate "$source" "$p_lock/provider" "${hash%% *}" &&
        profile_stage "$p_lock/provider" "$private" &&
        profile_stage "$old/$slot.url" "$address" &&
        profile_stage "$old/$slot.yaml" "$template" || exit 1
    baseline=$template.new template=$template.new address=$address.new private=$private.new
    profile_render "$p_lock/rendered" && direct_preflight "$p_lock/rendered" &&
        echo migrate >"$p_lock/pending"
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
        profile_lua render "$baseline" "$p_lock/yaml" "$p_lock/url" "$p_lock/rendered" "$private" &&
        direct_preflight "$p_lock/rendered" || exit 21
    if cmp -s "$template" "$p_lock/yaml" && cmp -s "$address" "$p_lock/url"; then
        cmp -s "$TMPDIR/config.yaml" "$p_lock/rendered" && direct_ready || exit 23
        exit 20
    fi
    "$BINDIR/CrashCore.raw" -t -d "$BINDIR" -f "$p_lock/rendered" >/dev/null 2>&1 || exit 21
    if [ "$input" = yaml ]; then dest=$template; else dest=$address; fi
    profile_space && permanent_slots before-index "$bound_path" &&
        profile_stage "$p_lock/$input" "$dest" && echo "$input" >"$p_lock/pending" || exit 22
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
    fleet_info || exit 27
)
profile_read() (
    direct_select "" || exit 1
    case "$1" in
        subscription) fleet_info ;;
        update-subscription) fleet_update ;;
        download-config) profile_lua export "$baseline" "$template" "$address" "$private" ;;
        config-info) printf '{"bytes":%s,"applied":%s}\n' "$(stat -c %s "$template")" "$applied" ;;
        *) exit 1 ;;
    esac
)
profile_verify() (
    panel_restore_pins || :
    fleet_info >/dev/null
)

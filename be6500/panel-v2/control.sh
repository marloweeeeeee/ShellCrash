# Appended only to the separately versioned permanent v2 menu.
permanent_panel_control() (
    case "$1" in
        mode|set-mode|core-version) ;;
        *) exit 2 ;;
    esac
    # Reuse the established mount and lifecycle lock. Do not ever issue a
    # controller request against a stock instance during handoff or rollback.
    permanent_with_lock permanent_panel_control_locked "$1"
)

permanent_panel_controller() (
    method=$1 resource=$2
    shift 2
    case "$method:$resource" in GET:configs|GET:version|PATCH:configs) ;; *) exit 1 ;; esac
    port=${db_port:-}
    case "$port" in ''|0*|*[!0-9]*) exit 1 ;; esac
    [ "${#port}" -le 5 ] && [ "$port" -le 65535 ] || exit 1
    LC_ALL=C
    export LC_ALL
    token=${secret:-}
    [ "${#token}" -le 4096 ] || exit 1
    case "$token" in *[[:cntrl:]]*) exit 1 ;; esac
    # Only loopback, no proxy, no curlrc and no redirects. Never put auth in
    # argv, emit response into a log, or persist the controller payload.
    {
        if [ -n "$token" ]; then printf 'Authorization: Bearer %s\n' "$token"; fi
    } | curl -q -fsS --proto '=http' --noproxy '*' --connect-timeout 1 \
        --max-time 2 --max-filesize 262144 -H @- -X "$method" "$@" \
        "http://127.0.0.1:$port/$resource" 2>/dev/null
)

permanent_panel_control_locked() (
    helper="$CRASHDIR/libs/panel-v2-control.lua"
    [ -f "$helper" ] && [ ! -L "$helper" ] || exit 1
    panel_read() {
        raw=$(permanent_panel_controller GET "$1") || return 1
        printf '%s' "$raw" | lua "$helper" "$2" 2>/dev/null
    }
    case "$1" in
        mode) panel_read configs mode ;;
        core-version) panel_read version version ;;
        set-mode)
            IFS= read -r desired || exit 1
            case "$desired" in rule|direct|global) ;; *) exit 1 ;; esac
            extra=''
            if IFS= read -r extra || [ -n "$extra" ]; then exit 1; fi
            body=$(printf '{"mode":"%s"}' "$desired")
            permanent_panel_controller PATCH configs -H 'Content-Type: application/json' \
                --data-binary "$body" >/dev/null || exit 1
            result=$(panel_read configs mode) || exit 1
            [ "$result" = "$body" ] || exit 1
            printf '%s\n' "$result" ;;
        *) exit 2 ;;
    esac
)

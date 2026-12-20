# Appended only to the separately versioned permanent v2 menu.
permanent_panel_control() (
    case "$1" in
        mode|set-mode|core-version|rules|update-rules) ;;
        *) exit 2 ;;
    esac
    # Reuse the established mount and lifecycle lock. Do not ever issue a
    # controller request against a stock instance during handoff or rollback.
    permanent_with_lock permanent_panel_control_locked "$1"
)

permanent_panel_controller() (
    method=$1 resource=$2
    shift 2
    max_time=2
    case "$method:$resource" in
        GET:configs|GET:version|GET:providers/rules|GET:providers/proxies/fleet|PATCH:configs) set -- -f "$@" ;;
        PUT:providers/proxies/fleet)
            [ "$#" -eq 0 ] || exit 1
            max_time=30
            set -- --output /dev/null --write-out '%{http_code}' ;;
        PUT:providers/rules/*)
            [ "$#" -eq 0 ] || exit 1
            key=${resource#providers/rules/}
            case "$key" in ''|.|..|*[!a-zA-Z0-9._~%-]*) exit 1 ;; esac
            printf '%s\n' "$key" | grep -Eq '^([A-Za-z0-9._~-]|%[0-9A-F]{2})+$' || exit 1
            max_time=25
            # Upstream reports 204, even when data did not change. Only
            # the status is needed; a core error body may include its URL.
            set -- --output /dev/null --write-out '%{http_code}' ;;
        *) exit 1 ;;
    esac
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
    } | curl -q -sS --proto '=http' --noproxy '*' --connect-timeout 1 \
        --max-time "$max_time" --max-filesize 262144 -H @- -X "$method" "$@" \
        "http://127.0.0.1:$port/$resource" 2>/dev/null
)

permanent_panel_update_rules() (
    cursor="$CRASHDIR/configs/.rules-next"
    resume=
    if [ -f "$cursor" ] && [ ! -L "$cursor" ]; then IFS= read -r resume <"$cursor" || resume=; fi
    plan=$(panel_read providers/rules rules-plan "$resume") || exit 1
    started=$(direct_now) || exit 1
    deadline=$((started + 75))
    uncertain=no report= next_rule=
    while IFS=' ' read -r eligible encoded extra; do
        [ -n "$eligible" ] || continue
        [ -z "$extra" ] && [ -n "$encoded" ] || exit 1
        case "$eligible" in yes|no) ;; *) exit 1 ;; esac
        status=unsupported
        if [ "$eligible" = yes ] && [ "$uncertain" = yes ]; then
            status=blocked
        elif [ "$eligible" = yes ]; then
            status=budget
            now=$(direct_now) || exit 1
            # Give the core's 20-second HTTP vehicle a full request window.
            if [ "$((now + 25))" -le "$deadline" ]; then
                if code=$(permanent_panel_controller PUT "providers/rules/$encoded"); then
                    case "$code" in
                        204) status=updated ;;
                        503) status=failed ;;
                        *) status=uncertain; uncertain=yes ;;
                    esac
                else
                    # The core does not use the client request context for
                    # Update(): a timeout may still apply. Never retry it.
                    status=uncertain; uncertain=yes
                fi
            fi
        fi
        case "$status" in
            budget|blocked) [ -n "$next_rule" ] || next_rule=$encoded ;;
        esac
        report="${report}${status} ${encoded}
"
    done <<PLAN
$plan
PLAN
    # Runtime tmpfs only. Resume on the next explicit click, never auto-retry.
    if [ -n "$next_rule" ]; then
        (umask 077; set -C; printf '%s\n' "$next_rule" >"$cursor.$$") &&
            mv -f "$cursor.$$" "$cursor" || rm -f "$cursor.$$"
    else
        rm -f "$cursor"
    fi
    printf '%s' "$report" | lua "$helper" rules-report 2>/dev/null
)

permanent_panel_control_locked() (
    helper="$CRASHDIR/libs/panel-v2-control.lua"
    [ -f "$helper" ] && [ ! -L "$helper" ] || exit 1
    panel_read() {
        raw=$(permanent_panel_controller GET "$1") || return 1
        printf '%s' "$raw" | lua "$helper" "$2" "${3:-}" 2>/dev/null
    }
    case "$1" in
        mode) panel_read configs mode ;;
        core-version) panel_read version version ;;
        rules) panel_read providers/rules rules ;;
        update-rules) permanent_panel_update_rules ;;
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

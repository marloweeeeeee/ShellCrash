# Sourced only by the separately versioned permanent panel.
# Caller authorizes the CGI action; no polling, update or deployment occurs.
permanent_core_check() (
    [ "$#" -eq 0 ] || exit 2
    umask 077
    LC_ALL=C
    export LC_ALL
    helper="$CRASHDIR/libs/panel-v2-core-check.lua"
    [ -f "$helper" ] && [ ! -L "$helper" ] || exit 1
    # Pin the verified program while the controller-operation lock may later
    # be released. The program contains code only, never a payload or secret.
    exec 3<"$helper" || exit 1
    parse() { lua /proc/self/fd/3 "$@" 2>/dev/null; }
    raw=$(permanent_with_lock permanent_panel_controller GET version) ||
        { parse current-unavailable </dev/null; exit $?; }
    details=$(printf '%s' "$raw" | parse identify) ||
        { parse unavailable </dev/null; exit $?; }
    unset raw
    IFS=' 	' read -r current channel revision <<VERSION
$details
VERSION
    case "$channel" in
        stable|alpha) ;;
        *) parse unavailable "$current" </dev/null; exit $? ;;
    esac
    # Public upstream responses are bounded in a private temp file. Keeping
    # both curl's bound and a kernel file-size cap covers old curl versions
    # which only enforce --max-filesize when Content-Length is known.
    temp=$(mktemp /tmp/sc-core-check.XXXXXX) ||
        { parse unavailable "$current" </dev/null; exit $?; }
    trap 'rm -f "$temp"' EXIT
    trap 'exit 1' HUP INT TERM
    hex() { case "$1" in ''|*[!0123456789abcdef]*) return 1 ;; esac; }
    github() {
        case "$1" in
            stable) endpoint=releases/latest ;;
            alpha) endpoint=git/ref/tags/Prerelease-Alpha ;;
            compare)
                [ "$#" -eq 3 ] && hex "$2" && hex "$3" &&
                    [ "${#2}" -ge 7 ] && [ "${#2}" -le 40 ] && [ "${#3}" -eq 40 ] || return 1
                # GitHub includes potentially huge diff metadata on the first
                # compare page. Page 2 still returns ancestry and counts.
                endpoint="compare/$2...$3?per_page=1&page=2" ;;
            *) return 1 ;;
        esac
        (
            ulimit -f 1024 || exit 1
            curl -q -fsS --proto '=https' --noproxy '*' --max-redirs 0 \
                --connect-timeout 2 --max-time 4 --max-filesize 524288 \
                -H 'Accept: application/vnd.github+json' -o "$temp" \
                "https://api.github.com/repos/MetaCubeX/mihomo/$endpoint"
        ) 2>/dev/null &&
            [ "$(wc -c < "$temp")" -gt 0 ] && [ "$(wc -c < "$temp")" -le 524288 ]
    }
    case "$channel" in
        stable)
            if github stable; then parse stable "$current" <"$temp"
            else parse unavailable "$current" </dev/null; fi ;;
        alpha)
            if github alpha && head=$(parse alpha-tag <"$temp"); then
                case "$head" in
                    "$revision"*) parse alpha "$current" "$head" </dev/null ;;
                    *)
                        if [ "$revision" != "-" ] && github compare "$revision" "$head"; then
                            parse alpha "$current" "$head" <"$temp"
                        else
                            parse alpha "$current" "$head" </dev/null
                        fi ;;
                esac
            else
                parse unavailable "$current" </dev/null
            fi ;;
    esac
)

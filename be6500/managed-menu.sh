#!/bin/sh
# Runtime CLI for the managed router. The upstream installer stays in stock.
CRASHDIR=$(cd "$(dirname "$0")" && pwd) || exit 1
CFG_PATH=$CRASHDIR/configs/ShellCrash.cfg
[ -s "$CFG_PATH" ] || exit 1
case "${1:-}" in
    -s)
        case "${2:-}" in
            start|stop|restart)
                if [ -f "$CRASHDIR/.permanent-managed" ]; then
                    exec /bin/sh /data/shellcrash-be6500/permanent.sh service "$2"
                fi
                exec "$CRASHDIR/start.sh" "$2" ;;
            *) exit 2 ;;
        esac ;;
    -h|--help)
        echo 'menu.sh [6 | profile ACTION | -s start|stop|restart]'
        exit 0 ;;
    profile) shift; [ -n "${1:-}" ] || exit 2 ;;
    ''|6) set -- ;;
    *) exit 2 ;;
esac
. "$CRASHDIR/libs/get_config.sh" || :
. "$CRASHDIR/menus/6_core_config.sh" || exit 1
if [ -n "${1:-}" ]; then
    direct_command "$1"
else
    set_core_config
fi

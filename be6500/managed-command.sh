# Both the firmware's external procd script and legacy startup read command.env.
# Replace only the known, generated command on the current tmpfs bind.
managed_command() (
    app=/tmp/ShellCrash-be6500-permanent/app
    [ "$CRASHDIR" = /data/other_vol/ShellCrash ] &&
        [ "$CRASHDIR" -ef "$app" ] && [ -f "$app/.permanent-managed" ] &&
        [ -f "$app/.trial" ] && [ "$app/configs" -ef "$CRASHDIR/configs" ] &&
        [ ! -L "$app/configs" ] && [ -f "$app/libs/managed-launch.sh" ] || exit 1
    file=$app/configs/command.env
    [ -f "$file" ] && [ ! -L "$file" ] || exit 1
    original='COMMAND="$TMPDIR/CrashCore -d $BINDIR -f $TMPDIR/config.yaml"'
    desired='COMMAND="/bin/sh /data/other_vol/ShellCrash/libs/managed-launch.sh"'
    printf '%s\n' "$desired" | cmp -s - "$file" && exit 0
    printf '%s\n' "$original" | cmp -s - "$file" || exit 1
    tmp=$(mktemp "$app/configs/.launch.XXXXXX") || exit 1
    trap 'rm -f "$tmp"' EXIT
    printf '%s\n' "$desired" >"$tmp" && mv -f "$tmp" "$file"
)
if [ "$1" = start ] && [ -f "$CRASHDIR/.permanent-managed" ]; then
    managed_command || echo 'Managed memory policy unavailable; keeping existing command.' >&2
fi

# Included only in the permanent runtime; the verified v0.4.3 preview is unchanged.
permanent_with_lock() (
    [ "$CRASHDIR" = /data/other_vol/ShellCrash ] &&
        [ "$TMPDIR" = /tmp/ShellCrash ] &&
        [ -f "$CRASHDIR/.permanent-managed" ] && [ ! -L "$CRASHDIR/.permanent-managed" ] ||
        { echo "配置校验失败：不是受管理的定制运行环境。"; exit 1; }
    # Same order as the lifecycle: sc-trial.lock, then direct_apply's direct.lock.
    lock_path=/tmp/sc-trial.lock
    mkdir "$lock_path" 2>/dev/null || { echo "已有更新或接管操作。"; exit 1; }
    trap 'rmdir "$lock_path"' EXIT
    trap 'exit 1' HUP INT TERM
    permanent_slots bound "$CRASHDIR/configs/direct" || exit 1
    "$@"
)

permanent_slots() {
    helper=/data/shellcrash-be6500/permanent-slots.sh
    [ -f "$helper" ] && [ ! -L "$helper" ] &&
        /bin/sh "$helper" "$@" >/dev/null 2>&1 ||
        { echo "配置保存失败：持久卷、槽位或空间检查未通过。"; return 1; }
}

permanent_record_selection() (
    helper=/data/shellcrash-be6500/permanent-selection.sh
    [ -f "$helper" ] && [ ! -L "$helper" ] || exit 1
    printf '%s\n%s\n%s\n' "$secret" "$group" "$node" |
        /bin/sh "$helper" record "$db_port" /data/userdisk/shellcrash-be6500/state >/dev/null 2>&1
)

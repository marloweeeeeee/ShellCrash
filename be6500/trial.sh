#!/bin/sh
# Trial only. Run the generated dist script from outside the live installation.
# bind mounts disappear at reboot; no edits to SSH, UCI or the boot hook.
umask 077
live=/data/other_vol/ShellCrash
volume=/data/other
trial=$volume/ShellCrash-be6500-trial
digest=@ARCHIVE_SHA256@
die() { echo "$*" >&2; exit 1; }
mounted() { awk -v d="$live" '$2==d {ok=1} END{exit !ok}' /proc/mounts; }
ours() { mounted && [ "$live" -ef "$trial" ]; }
verify_keys() {
    [ -s "$live/configs/authorized_keys" ] || return 1
    for name in authorized_keys dropbear_rsa_host_key; do
        [ -f "$live/configs/$name" ] || continue
        cmp -s "$live/configs/$name" "$trial/configs/$name" || return 1
    done
}
check_archive() {
    result=$(sha256sum < "$1") || return 1
    [ "${result%% *}" = "$digest" ]
}
prepare() (
    archive=$1
    check_archive "$archive" || die "安装包校验失败"
    [ ! -e "$trial" ] && [ ! -L "$trial" ] || die "试装目录已存在，拒绝覆盖"
    need=$(du -sk "$live" | awk 'NR==1 {print $1}')
    free=$(df -Pk "$volume" | awk 'END {print $4}')
    [ -n "$need" ] && [ "$free" -gt "$((need + 16384))" ] || die "空间不足，需额外预留 16 MiB"
    stage="$trial.tmp.$$"
    mkdir "$stage" || exit 1
    trap 'rm -rf "$stage"' EXIT
    tar -xzf "$archive" -C "$stage" || exit 1
    # Copy data only. Never overlay the old program tree or run upstream init.sh.
    for name in configs yamls ui CrashCore.raw; do
        [ ! -L "$live/$name" ] && cp -a "$live/$name" "$stage/" || exit 1
    done
    [ -z "$(find "$stage/configs" "$stage/yamls" -type l -print)" ] || die "配置含软链接，请先审核实际路径"
    [ ! -e "$stage/configs/direct" ] || die "只支持从原版首次试装"
    for name in providers ruleset cache.db; do
        src="$live/$name"
        [ -e "$src" ] || continue
        real=$(readlink -f "$src") || exit 1
        case "$real" in "$live"/*|"$volume"/shellcrash-data/*) ;; *) exit 1 ;; esac
        cp -a "$real" "$stage/$name" || exit 1
    done
    mkdir -p "$stage/task" "$stage/tools" "$stage/configs/task" "$stage/providers" "$stage/ruleset" || exit 1
    mv "$stage/menus/task_cmd.sh" "$stage/task/task.sh" &&
        mv "$stage/task_chs.list" "$stage/task/" || exit 1
    for name in fake_ip_filter.list servers_chs.list clash_providers.list; do
        mv "$stage/$name" "$stage/configs/" || exit 1
    done
    printf 'TMPDIR=/tmp/ShellCrash\nBINDIR=%s\n' "$live" > "$stage/configs/directories.env" || exit 1
    echo 'COMMAND="$TMPDIR/CrashCore -d $BINDIR -f $TMPDIR/config.yaml"' > "$stage/configs/command.env" || exit 1
    echo chs > "$stage/configs/i18n.cfg" || exit 1
    [ -x "$stage/CrashCore.raw" ] && cmp -s "$stage/CrashCore.raw" "$live/CrashCore.raw" || exit 1
    printf '%s\n' "$digest" > "$stage/.trial" && mv "$stage" "$trial" || exit 1
    echo "副本准备完成，原服务仍在运行。"
)
service() { CRASHDIR="$live" "$live/start.sh" "$1"; }
stop_live() {
    service stop || return 1
    for i in 1 2 3 4 5; do pidof CrashCore >/dev/null || return 0; sleep 1; done
    return 1
}
restore() {
    if mounted; then
        ours || return 1
        stop_live && umount "$live" || return 1
    fi
    rm -f /tmp/ShellCrash/crash_start_time || return 1
    service start || return 1
    i=0
    while [ "$i" -lt 60 ]; do
        if pidof CrashCore >/dev/null && [ -s /tmp/ShellCrash/crash_start_time ]; then
            echo "原版已启动，请复核 DNS 和联网。"
            return 0
        fi
        i=$((i+1)); sleep 1
    done
    return 1
}
# Validate and populate a private slot while the existing connection is available.
seed() (
    CRASHDIR=$trial
    . "$trial/libs/get_config.sh" || exit 1
    BINDIR=$trial
    seed_tmp=$(mktemp -d /tmp/sc-seed.XXXXXX) || exit 1
    TMPDIR=$seed_tmp
    trap 'rm -rf "$seed_tmp"' EXIT
    . "$trial/menus/6_core_config.sh" || exit 1
    direct_start() { return 0; }
    printf '试装用完整 YAML 的 HTTPS 直链 > '
    IFS= read -r url && [ -n "$url" ] || exit 1
    direct_apply "$url" >/dev/null || die "候选配置校验或保存失败，原服务未变"
)
activate() (
    mounted && die "当前已存在挂载，拒绝叠加"
    [ "$(cat "$trial/.trial")" = "$digest" ] && verify_keys || die "版本或 SSH 文件不一致"
    pidof CrashCore >/dev/null || die "原版必须处于运行状态"
    seed || exit 1
    trap 'trap - EXIT HUP INT TERM; restore || echo "原版恢复失败，请检查服务" >&2' EXIT
    trap 'exit 1' HUP INT TERM
    stop_live && mount -o bind "$trial" "$live" && ours || exit 1
    CRASHDIR=$live
    . "$live/libs/get_config.sh" || exit 1
    . "$live/menus/6_core_config.sh" || exit 1
    direct_start || exit 1
    trap - EXIT HUP INT TERM
    echo "试装运行中，rollback 或重启可回到原版。"
)
main() {
    [ "$(id -u)" = 0 ] && [ "$(uname -m)" = aarch64 ] || die "仅限目标路由器"
    awk '$2=="/data/other" {ok=1} END{exit !ok}' /proc/mounts || die "加密卷未挂载"
    [ -d "$live" ] && [ ! -L "$live" ] && [ ! -L "$trial" ] || exit 1
    cd / || exit 1
    mkdir /tmp/sc-trial.lock 2>/dev/null || die "已有试装或回滚任务，请检查 /tmp/sc-trial.lock"
    trap 'rmdir /tmp/sc-trial.lock' EXIT
    case "$1" in
        stage)
            mounted && exit 1
            case "$2" in /*) prepare "$2" ;; *) die "请提供安装包绝对路径" ;; esac ;;
        trial)
            lua -e 'require("cjson")' && command -v cmp >/dev/null || exit 1
            activate ;;
        rollback) ours && restore ;;
        *) die "stage /绝对路径/安装包 | trial | rollback" ;;
    esac
}
main "$@"

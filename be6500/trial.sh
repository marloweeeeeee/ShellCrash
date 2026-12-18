#!/bin/sh
# Trial only. Run the generated dist script from outside the live installation.
# bind mounts disappear at reboot; no edits to SSH, UCI or the boot hook.
umask 077
live=/data/other_vol/ShellCrash
volume=/tmp
base=$volume/ShellCrash-be6500-trial
trial=$base/app
shared=$base/shared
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
is_mount() { awk -v d="$1" '$2==d {ok=1} END{exit !ok}' /proc/mounts; }
tmp_stage() {
    awk -v d="$base" '$2==d && $3=="tmpfs" && $1=="sc-trial" {ok=1} END{exit !ok}' /proc/mounts
}
memory_ok() {
    awk '$1=="MemAvailable:" && $2>=98304 {ok=1} END{exit !ok}' /proc/meminfo
}
stage_space() {
    free=$(df -Pk "$base" | awk 'END {print $4}')
    [ "$free" -ge 12288 ] && memory_ok
}
release_assets() {
    mounted && return 1
    for name in CrashCore.raw; do
        if is_mount "$shared/$name"; then umount "$shared/$name" || return 1; fi
    done
    return 0
}
readonly_bind() {
    mount -o bind "$1" "$2" || return 1
    mount -o remount,bind,ro none "$2" || return 1
    [ "$1" -ef "$2" ] &&
        awk -v d="$2" '$2==d && $4 ~ /^ro,/ {ok=1} END{exit !ok}' /proc/mounts
}
share_assets() {
    readonly_bind "$live/CrashCore.raw" "$shared/CrashCore.raw" &&
        [ -x "$trial/CrashCore.raw" ]
}
prepare() (
    archive=$1
    check_archive "$archive" || die "安装包校验失败"
    [ -f "$live/CrashCore.raw" ] && [ -x "$live/CrashCore.raw" ] &&
        [ ! -L "$live/CrashCore.raw" ] || die "原版内核不可共享"
    memory_ok || die "至少需要 96 MiB 可用内存"
    mkdir "$base" || die "试装目录已存在，拒绝覆盖"
    trap 'if is_mount "$base"; then umount "$base" || echo "试装卷卸载失败" >&2; fi; rmdir "$base"' EXIT
    trap 'exit 1' HUP INT TERM
    mount -t tmpfs -o size=20m,mode=0700,nodev,nosuid sc-trial "$base" &&
        tmp_stage && stage_space || die "独立内存卷不可用，取消试装"
    stage=$trial
    mkdir "$stage" "$shared" && : > "$shared/CrashCore.raw" || exit 1
    tar -xzf "$archive" -C "$stage" && stage_space || exit 1
    ln -s "$shared/CrashCore.raw" "$stage/CrashCore.raw" || exit 1
    # The cloud profile replaces legacy YAML. Import only router settings and SSH files.
    mkdir "$stage/configs" "$stage/yamls" || exit 1
    for name in ShellCrash.cfg authorized_keys dropbear_rsa_host_key; do
        src="$live/configs/$name"
        [ "$name" != dropbear_rsa_host_key ] || [ -e "$src" ] || continue
        [ -s "$src" ] && [ -f "$src" ] && [ ! -L "$src" ] &&
            cp -p "$src" "$stage/configs/$name" && stage_space || exit 1
    done
    # Snapshot the two small rule caches. Never copy the live writable database.
    for name in providers ruleset; do
        src="$live/$name"
        [ -d "$src" ] || continue
        real=$(readlink -f "$src") || exit 1
        case "$real" in "$live"/*|/data/other/shellcrash-data/*) ;; *) exit 1 ;; esac
        [ -z "$(find "$real" ! -type d ! -type f -print)" ] || die "缓存含非普通文件"
        cp -a "$real" "$stage/$name" && stage_space || die "缓存复制失败或剩余内存不足"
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
    verify_keys && stage_space || exit 1
    printf '%s\n' "$digest" > "$stage/.trial" || exit 1
    trap - EXIT HUP INT TERM
    du -sk "$stage"
    echo "内存副本准备完成，原服务仍在运行。"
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
    release_assets || echo "共享挂载未能释放，请检查占用" >&2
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
    set +e
    CRASHDIR=$trial
    . "$trial/libs/get_config.sh" || :
    [ -n "$crashcore" ] || exit 1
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
    tmp_stage && memory_ok || die "内存卷或可用内存检查失败"
    trap 'release_assets || echo "请检查共享挂载" >&2' EXIT
    trap 'exit 1' HUP INT TERM
    share_assets || die "无法只读共享原版内核，未停服"
    seed && memory_ok || exit 1
    trap 'trap - EXIT HUP INT TERM; restore || echo "原版恢复失败，请检查服务" >&2' EXIT
    trap 'exit 1' HUP INT TERM
    stop_live && mount -o bind "$trial" "$live" && ours || exit 1
    CRASHDIR=$live
    . "$live/libs/get_config.sh" || :
    [ "$TMPDIR" = /tmp/ShellCrash ] && [ "$BINDIR" = "$live" ] || exit 1
    . "$live/menus/6_core_config.sh" || exit 1
    direct_start || exit 1
    trap - EXIT HUP INT TERM
    echo "试装运行中，rollback 或重启可回到原版。"
)
main() {
    [ "$(id -u)" = 0 ] && [ "$(uname -m)" = aarch64 ] || die "仅限目标路由器"
    awk '$2=="/tmp" && $3=="tmpfs" {ok=1} END{exit !ok}' /proc/mounts || die "/tmp 不是内存卷"
    [ ! -L "$base" ] || exit 1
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
        rollback) tmp_stage && ours && restore ;;
        cleanup)
            tmp_stage && ! mounted && release_assets && umount "$base" && rmdir "$base" || exit 1 ;;
        *) die "stage /绝对路径/安装包 | trial | rollback | cleanup" ;;
    esac
}
main "$@"

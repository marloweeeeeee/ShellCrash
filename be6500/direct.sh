# BE6500 Pro: full Mihomo profiles. Never source the URL or YAML.
direct_select() {
    direct_root="$CRASHDIR/configs/direct"
    direct_slot=
    if [ -f "$direct_root/active" ]; then
        IFS= read -r direct_slot < "$direct_root/active" || return 1
        case "$direct_slot" in a|b) ;; *) return 1 ;; esac
        core_config="$direct_root/$direct_slot/config.yaml"
        [ -s "$core_config" ] || return 1
    fi
    return 0
}

direct_publish() {
    printf '%s\n' "$1" > "$direct_root/index.$$" &&
        mv -f "$direct_root/index.$$" "$direct_root/active"
}

direct_start() {
    rm -f "$TMPDIR/crash_start_time" || return 1
    "$CRASHDIR/start.sh" start || return 1
    # Include configured delay, 60s readiness, firewall setup and scheduling margin.
    delay=${start_delay:-0}
    case "$delay" in *[!0-9]*) delay=0 ;; esac
    count=0
    while [ "$count" -lt "$((120 + delay))" ]; do
        [ ! -f "$CRASHDIR/.start_error" ] || return 1
        if [ -s "$TMPDIR/crash_start_time" ] && pidof CrashCore >/dev/null; then
            return 0
        fi
        sleep 1
        count=$((count + 1))
    done
    return 1
}

direct_apply() (
    umask 077
    [ "$crashcore" = meta ] && [ -n "$TMPDIR" ] && [ -n "$BINDIR" ] &&
        [ -d "$CRASHDIR/configs" ] || { echo "请先配置 Mihomo。"; exit 1; }
    direct_root="$CRASHDIR/configs/direct"
    mkdir -p "$direct_root" "$TMPDIR" || exit 1
    lock="$TMPDIR/direct.lock"
    if ! mkdir "$lock" 2>/dev/null; then
        IFS= read -r owner < "$lock/owner" || exit 1
        case "$owner" in ''|*[!0-9]*) exit 1 ;; esac
        if [ -d "/proc/$owner" ]; then echo "已有更新正在运行。"; exit 1; fi
        # Serialize cleanup and recheck ownership before removing stale files.
        mkdir "$lock/reap" 2>/dev/null || exit 1
        if [ "$(cat "$lock/owner")" != "$owner" ]; then rmdir "$lock/reap"; exit 1; fi
        rm -f "$lock/download" "$lock/owner"
        rmdir "$lock/reap" && rmdir "$lock" && mkdir "$lock" || exit 1
    fi
    trap 'rm -f "$lock/download" "$lock/owner" "$direct_root/index.$$"; rmdir "$lock"' EXIT
    # $$ can identify the parent shell inside a subshell.
    read -r self rest < /proc/self/stat && echo "$self" > "$lock/owner" || exit 1
    direct_select || exit 1
    url=$1
    if [ -z "$url" ]; then
        [ -n "$direct_slot" ] && IFS= read -r url < "$direct_root/$direct_slot/url" ||
            { echo "尚未保存配置链接。"; exit 1; }
    fi
    case "$url" in
        *[[:space:]]*|*\"*|*\\*) echo "链接格式错误。"; exit 1 ;;
        https://?*) ;;
        *) echo "请输入 HTTPS 直链。"; exit 1 ;;
    esac
    core="$TMPDIR/CrashCore"
    [ -x "$core" ] || core="$BINDIR/CrashCore.raw"
    [ -x "$core" ] || { echo "请先安装 Mihomo 内核。"; exit 1; }
    next=a
    [ "$direct_slot" != a ] || next=b
    dest="$direct_root/$next"
    mkdir -p "$dest" || exit 1
    file="$dest/config.yaml"
    # Feed curl through stdin to avoid showing tokens in process arguments.
    printf 'url = "%s"\n' "$url" | curl -q -gfsSL --proto '=https' --proto-redir '=https' \
        --max-redirs 4 --connect-timeout 10 --max-time 45 --max-filesize 2097152 \
        --config - -o "$TMPDIR/direct.lock/download" 2>/dev/null ||
        { code=$?; if [ "$code" = 63 ]; then echo "配置超过 2 MiB。"; else echo "下载失败，当前配置未变。"; fi; exit 1; }
    file_tmp="$TMPDIR/direct.lock/download"
    [ "$(wc -c < "$file_tmp")" -le 2097152 ] || { echo "配置超过 2 MiB。"; exit 1; }
    [ -s "$file_tmp" ] && "$core" -t -d "$BINDIR" -f "$file_tmp" >/dev/null 2>&1 ||
        { echo "Mihomo 校验未通过，当前配置未变。"; exit 1; }
    direct_preflight "$file_tmp" || exit 1
    digest=$(sha256sum < "$file_tmp") || exit 1
    if [ -n "$direct_slot" ] && [ "$digest" = "$(sha256sum < "$core_config")" ] &&
        [ "$(cat "$direct_root/$direct_slot/url")" = "$url" ] && pidof CrashCore >/dev/null; then
        echo "配置未变。"
        exit 0
    fi
    cp "$file_tmp" "$file.new" && [ "$digest" = "$(sha256sum < "$file.new")" ] &&
        printf '%s\n' "$url" > "$dest/url.new" &&
        mv -f "$file.new" "$file" && mv -f "$dest/url.new" "$dest/url" || { echo "配置保存失败。"; exit 1; }
    running=no
    pidof CrashCore >/dev/null && running=yes
    direct_publish "$next" || exit 1
    if direct_start; then
        echo "配置已应用。"
        exit 0
    fi
    "$CRASHDIR/start.sh" stop >/dev/null 2>&1
    if [ -n "$direct_slot" ]; then
        direct_publish "$direct_slot" || { echo "恢复配置指针失败。"; exit 1; }
    else
        rm -f "$direct_root/active" || exit 1
    fi
    echo "启动失败，已恢复原配置选择。"
    if [ "$running" = yes ]; then
        direct_start || echo "原服务未能恢复，请检查启动日志。"
    fi
    exit 1
)

set_core_config() (
    echo "完整 Mihomo YAML 将直接生效，不合并本地覆写。"
    printf '粘贴 HTTPS 直链，回车更新原链接，0 返回 > '
    IFS= read -r link || exit 1
    [ "$link" = 0 ] && exit 0
    direct_apply "$link"
)

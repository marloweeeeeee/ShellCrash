# BE6500 Pro: full Mihomo profiles. Never source the URL or YAML.
direct_select() {
    direct_root="$CRASHDIR/configs/direct"
    direct_slot= previous= applied=
    if [ "$1" = apply ]; then
        [ ! -L "$direct_root/active" ] || return 1
        [ ! -e "$direct_root/active" ] || [ -f "$direct_root/active" ] || return 1
    fi
    if [ -f "$direct_root/active" ]; then
        {
            IFS= read -r direct_slot || return 1
            if [ "$1" = apply ]; then
                if IFS= read -r previous; then
                    IFS= read -r applied || return 1
                    extra=
                    if IFS= read -r extra || [ -n "$extra" ]; then return 1; fi
                    case "$applied" in ''|*[!0-9]*) return 1 ;; esac
                else
                    # Exact one-line legacy index is OK; a partial previous
                    # line is not, since it may name a protected slot.
                    [ -z "$previous" ] || return 1
                fi
            else
                IFS= read -r previous || previous=
                IFS= read -r applied || applied=
            fi
        } < "$direct_root/active"
        case "$direct_slot" in a|b|c) ;; *) return 1 ;; esac
        case "$previous" in a|b|c|'') ;; *) return 1 ;; esac
        [ "$previous" != "$direct_slot" ] || return 1
        case "$applied" in *[!0-9]*) applied= ;; esac
    fi
    # Only startup may see the in-flight profile. Reboot discards tmpfs.
    if [ "$1" = boot ] && [ -f "$TMPDIR/direct.lock/pending" ]; then
        IFS= read -r holder < "$TMPDIR/direct.lock/owner" || return 1
        case "$holder" in ''|*[!0-9]*) return 1 ;; esac
        if [ -d "/proc/$holder" ]; then
            IFS= read -r direct_slot < "$TMPDIR/direct.lock/pending" || return 1
            case "$direct_slot" in a|b|c) ;; *) return 1 ;; esac
        fi
    fi
    if [ -n "$direct_slot" ]; then
        core_config="$direct_root/$direct_slot/config.yaml"
        [ -s "$core_config" ] || return 1
    fi
    return 0
}

direct_publish() {
    index_tmp=$(mktemp "$direct_root/index.XXXXXX") || return 1
    printf '%s\n%s\n%s\n' "$1" "$direct_slot" "$(date +%s)" > "$index_tmp" &&
        mv -f "$index_tmp" "$direct_root/active"
}

# Only the inactive slot may be reclaimed. Validate every entry before
# unlinking any; .new can remain after an interrupted write.
direct_reclaim_candidate() (
    target=$1
    [ ! -L "$target" ] || exit 1
    if [ ! -d "$target" ]; then
        [ ! -e "$target" ] && mkdir "$target"
        exit $?
    fi
    for entry in "$target"/* "$target"/.[!.]* "$target"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        case "${entry##*/}" in
            config.yaml|url|config.yaml.new|url.new) ;;
            *) exit 1 ;;
        esac
        [ ! -L "$entry" ] && [ -f "$entry" ] &&
            [ "$(stat -c %h "$entry")" = 1 ] || exit 1
    done
    rm -f "$target/config.yaml" "$target/url" "$target/config.yaml.new" "$target/url.new"
)

direct_status() (
    direct_select "" || { echo '{"error":"invalid_profile"}'; exit 1; }
    running=false; rollback=false
    pidof CrashCore >/dev/null && running=true
    if [ -n "$previous" ] && [ -s "$direct_root/$previous/config.yaml" ] &&
        [ -s "$direct_root/$previous/url" ]; then rollback=true; fi
    printf '{"slot":"%s","applied_at":%s,"running":%s,"can_rollback":%s}\n' \
        "$direct_slot" "${applied:-null}" "$running" "$rollback"
)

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
    [ ! -L "$CRASHDIR/configs" ] && [ ! -L "$direct_root" ] || exit 1
    mkdir -p "$direct_root" "$TMPDIR" || exit 1
    lock="$TMPDIR/direct.lock"
    if ! mkdir "$lock" 2>/dev/null; then
        IFS= read -r owner < "$lock/owner" || exit 1
        case "$owner" in ''|*[!0-9]*) exit 1 ;; esac
        if [ -d "/proc/$owner" ]; then echo "已有更新正在运行。"; exit 1; fi
        # Serialize cleanup and recheck ownership before removing stale files.
        mkdir "$lock/reap" 2>/dev/null || exit 1
        if [ "$(cat "$lock/owner")" != "$owner" ]; then rmdir "$lock/reap"; exit 1; fi
        rm -f "$lock/pending" "$lock/download" "$lock/owner"
        rmdir "$lock/reap" && rmdir "$lock" && mkdir "$lock" || exit 1
    fi
    index_tmp= dest_tmp=
    trap 'if [ -n "$dest_tmp" ]; then rm -f "$dest_tmp/config.yaml.new" "$dest_tmp/url.new"; fi
        if [ -n "$index_tmp" ]; then rm -f "$index_tmp"; fi
        rm -f "$lock/pending" "$lock/download" "$lock/owner"; rmdir "$lock"' EXIT
    # $$ can identify the parent shell inside a subshell.
    read -r self rest < /proc/self/stat && echo "$self" > "$lock/owner" || exit 1
    direct_select apply || { echo "配置索引无法确认，未更新。"; exit 1; }
    for saved in "$direct_slot" "$previous"; do
        [ -n "$saved" ] || continue
        slot_dir="$direct_root/$saved"
        [ -d "$slot_dir" ] && [ ! -L "$slot_dir" ] || exit 1
        for entry in "$slot_dir"/* "$slot_dir"/.[!.]* "$slot_dir"/..?*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            case "${entry##*/}" in config.yaml|url) ;; *) exit 1 ;; esac
        done
        for saved_file in "$slot_dir/config.yaml" "$slot_dir/url"; do
            [ ! -L "$saved_file" ] && [ -f "$saved_file" ] && [ -s "$saved_file" ] || exit 1
        done
        saved_size=$(stat -c %s "$slot_dir/config.yaml") || exit 1
        [ "$saved_size" -le 2097152 ] || exit 1
    done
    core="$TMPDIR/CrashCore"
    [ -x "$core" ] || core="$BINDIR/CrashCore.raw"
    [ -x "$core" ] || { echo "请先安装 Mihomo 内核。"; exit 1; }
    if [ "$2" = rollback ]; then
        next=$previous
        [ -n "$next" ] && [ -s "$direct_root/$next/url" ] ||
            { echo "暂无可回退的历史配置。"; exit 1; }
        file_tmp="$direct_root/$next/config.yaml"
    else
        for next in a b c; do
            [ "$next" = "$direct_slot" ] || [ "$next" = "$previous" ] || break
        done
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
        dest="$direct_root/$next"
        file="$dest/config.yaml"
        # Feed curl through stdin to avoid showing tokens in process arguments.
        printf 'url = "%s"\n' "$url" | curl -q -gfsSL --proto '=https' --proto-redir '=https' \
            --max-redirs 4 --connect-timeout 10 --max-time 45 --max-filesize 2097152 \
            --config - -o "$TMPDIR/direct.lock/download" 2>/dev/null ||
            { code=$?; if [ "$code" = 63 ]; then echo "配置超过 2 MiB。"; else echo "下载失败，当前配置未变。"; fi; exit 1; }
        file_tmp="$TMPDIR/direct.lock/download"
    fi
    [ -s "$file_tmp" ] || { echo "配置文件为空或缺失。"; exit 1; }
    [ "$(wc -c < "$file_tmp")" -le 2097152 ] || { echo "配置超过 2 MiB。"; exit 1; }
    [ -s "$file_tmp" ] && "$core" -t -d "$BINDIR" -f "$file_tmp" >/dev/null 2>&1 ||
        { echo "Mihomo 校验未通过，当前配置未变。"; exit 1; }
    direct_preflight "$file_tmp" || exit 1
    if [ "$2" != rollback ]; then
        digest=$(sha256sum < "$file_tmp") || exit 1
        if [ -n "$direct_slot" ] && [ "$digest" = "$(sha256sum < "$core_config")" ] &&
            [ "$(cat "$direct_root/$direct_slot/url")" = "$url" ] && pidof CrashCore >/dev/null; then
            echo "配置未变。"
            exit 0
        fi
        # Unexpected state in any other unreferenced slot would make the
        # space bound false. Do not clean slots other than the chosen candidate.
        for spare in a b c; do
            case "$spare" in "$direct_slot"|"$previous"|"$next") continue ;; esac
            spare_dir="$direct_root/$spare"
            [ ! -L "$spare_dir" ] || exit 1
            [ -e "$spare_dir" ] || continue
            [ -d "$spare_dir" ] || exit 1
            for entry in "$spare_dir"/* "$spare_dir"/.[!.]* "$spare_dir"/..?*; do
                if [ -e "$entry" ] || [ -L "$entry" ]; then
                    echo "发现未索引的数据，未更新。"; exit 1
                fi
            done
        done
        direct_reclaim_candidate "$dest" || { echo "候选槽路径无法确认，未更新。"; exit 1; }
        dest_tmp=$dest
        cp "$file_tmp" "$file.new" && [ "$digest" = "$(sha256sum < "$file.new")" ] &&
            printf '%s\n' "$url" > "$dest/url.new" &&
            mv -f "$file.new" "$file" && mv -f "$dest/url.new" "$dest/url" || { echo "配置保存失败。"; exit 1; }
    fi
    running=no
    pidof CrashCore >/dev/null && running=yes
    printf '%s\n' "$next" > "$lock/pending" || exit 1
    if direct_start && direct_publish "$next"; then
        echo "配置已应用。"
        exit 0
    fi
    rm -f "$lock/pending" || exit 1
    "$CRASHDIR/start.sh" stop >/dev/null 2>&1
    echo "启动或保存失败，保留原配置。"
    if [ "$running" = yes ]; then
        direct_start || echo "原服务未能恢复，请检查启动日志。"
    fi
    exit 1
)

direct_command() (
    case "$1" in
        groups|select|measure) direct_nodes "$1" ;;
        status) direct_status ;;
        rollback) direct_apply "" rollback ;;
        refresh) direct_apply "" ;;
        apply) IFS= read -r link && [ -n "$link" ] && direct_apply "$link" ;;
        *) exit 2 ;;
    esac
)

set_core_config() (
    direct_select "" || exit 1
    if [ -n "$direct_slot" ]; then
        echo "当前使用完整 YAML，回车更新，粘贴新链接可替换。"
        [ -z "$applied" ] || date -d "@$applied" '+上次应用 %Y-%m-%d %H:%M' 2>/dev/null
        [ -z "$previous" ] || echo "输入 r 恢复上一版配置及其链接。"
    else
        echo "完整 Mihomo YAML 将直接生效，不合并本地覆写。"
    fi
    printf 'HTTPS 直链，0 返回 > '
    IFS= read -r link || exit 1
    case "$link" in
        0) exit 0 ;;
        r|R) direct_command rollback ;;
        '') direct_command refresh ;;
        *) direct_apply "$link" ;;
    esac
)
direct_nodes() (
    op=$1
    case "$db_port" in ''|*[!0-9]*) exit 1 ;; esac
    group= node=
    if [ "$op" != groups ]; then
        IFS= read -r group && IFS= read -r node || exit 1
    fi
    query_nodes() {
        { printf '%s\n%s\n' "$group" "$node"; direct_api proxies; } |
            lua "$CRASHDIR/libs/nodes.lua" "$1"
    }
    case "$op" in
        groups) query_nodes groups ;;
        select)
            [ ! -d "$TMPDIR/direct.lock" ] || exit 1
            pair=$(query_nodes select) || exit 1
            path=$(printf '%s\n' "$pair" | head -n 1)
            body=$(printf '%s\n' "$pair" | tail -n 1)
            printf 'Authorization: Bearer %s\n' "$secret" |
                curl -q -fsS --noproxy '*' --connect-timeout 1 --max-time 3 \
                -H @- -H 'Content-Type: application/json' -X PUT -d "$body" \
                "http://127.0.0.1:$db_port/proxies/$path" >/dev/null || exit 1
            [ "$(query_nodes verify)" = ok ] || exit 1
            echo '{"result":"selected"}' ;;
        measure)
            path=$(query_nodes measure) || exit 1
            probe() {
                reply=$(printf 'Authorization: Bearer %s\n' "$secret" |
                    curl -q -sS --noproxy '*' --connect-timeout 1 --max-time 6 -H @- \
                    -w '\n%{http_code}' \
                    "http://127.0.0.1:$db_port/$1?timeout=4000&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204") || exit 1
                status=$(printf '%s\n' "$reply" | tail -n 1)
            }
            probe "proxies/$path/delay"
            if [ "$status" = 404 ]; then
                path=$({ printf '%s\n%s\n' "$group" "$node"; direct_api providers/proxies; } |
                    lua "$CRASHDIR/libs/nodes.lua" provider) || exit 1
                probe "providers/proxies/$path/healthcheck"
            fi
            [ "$status" = 200 ] || exit 1
            printf '%s\n' "$reply" | sed '$d' | lua "$CRASHDIR/libs/nodes.lua" delay ;;
        *) exit 1 ;;
    esac
)

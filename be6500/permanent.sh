#!/bin/sh
# BE6500 permanent lifecycle preview 1. Managed runtime artifact, not stock/trial.
# This is a sidecar; no action is taken without an explicit subcommand.
set -u
umask 077
LC_ALL=C
export LC_ALL
fail() { printf 'permanent=refused\nreason=%s\n' "$1" >&2; return 1; }
usage() {
    printf '%s\n' 'status | service start|stop|restart | health | marker-clear | provision SNAPSHOT | stage ARCHIVE SHA256 | discard SHA256 | activate SHA256 | install | boot | rollback | upgrade SHA256 | uninstall [--purge]'
}
valid_digest() {
    case "$1" in ''|*[!0-9a-f]*) return 1 ;; esac
    [ "${#1}" -eq 64 ]
}
regular() { [ ! -L "$1" ] && [ -f "$1" ] && [ "$(stat -c %h "$1")" = 1 ]; }
canonical_dir() { [ -d "$1" ] && [ "$(readlink -f "$1")" = "$1" ]; }
private_dir() { canonical_dir "$1" && [ "$(stat -c %u:%a "$1")" = "0:700" ]; }
inode() { stat -c %d:%i "$1" 2>/dev/null; }
one_mount() {
    awk -v p="$1" -v d="${2:-}" -v fs="${3:-}" '
        $2==p {n++; if((d==""||$1==d)&&(fs==""||$3==fs)) ok++}
        END {exit !(n==1&&ok==1)}
    ' /proc/mounts
}
no_mount() { awk -v p="$1" '$2==p {n++} END {exit n!=0}' /proc/mounts; }
no_foreign_below_live() {
    # The stock core bind stays below the app mount while managed is active.
    awk -v p="$live" -v volume="${live%/*}" '
        $5=="/tmp" {ram=$3}
        $5==volume {parent=$1}
        $5==p "/CrashCore.raw" {
            cores++; device=$3; source=$4; owner=$2
            next
        }
        index($5,p "/")==1 && $5!=p "/configs/direct" {bad=1}
        END {
            if (cores && (cores!=1 || device!=ram || owner!=parent ||
                source!="/sc-maint/CrashCore.raw")) bad=1
            exit bad
        }
    ' /proc/self/mountinfo
}
prepare_stock_core() {
    [ -s "$live/CrashCore.raw" ] && return 0
    [ -s "$live/mihomo.xz" ] && regular "$home/prepare-core.sh" &&
        sh "$home/prepare-core.sh" && [ -s "$live/CrashCore.raw" ] &&
        [ -x "$live/CrashCore.raw" ]
}
owned_stage() {
    one_mount "$base" sc-trial tmpfs && regular "$base/.permanent-owner-v1" && regular "$trial/.trial" &&
        [ "$(stat -c %s "$base/.permanent-owner-v1")" = 65 ] &&
        valid_digest "$(cat "$base/.permanent-owner-v1")" &&
        cmp -s "$base/.permanent-owner-v1" "$trial/.trial"
}
owned_app() {
    owned_stage && one_mount "$live" sc-trial tmpfs &&
        [ "$live" -ef "$trial" ] && regular "$live/.permanent-managed" &&
        cmp -s "$base/.permanent-owner-v1" "$live/.permanent-managed"
}
profile_root() {
    if [ -f "$1/be6500-permanent.abi" ] && [ "$(cat "$1/be6500-permanent.abi")" = 3 ]; then
        printf '%s\n' "$state/local9"
    else
        printf '%s\n' "$state/direct"
    fi
}
owned_direct() {
    owned_app && one_mount "$live/configs/direct" ubi24:plugin ubifs &&
        [ "$live/configs/direct" -ef "$(profile_root "$live")" ]
}
storage() { sh "$home/permanent-slots.sh" "$@" >/dev/null; }
mount_guard() { sh "$home/storage-preflight.sh" --guard >/dev/null; }
owns_core() {
    pids=$(pidof CrashCore 2>/dev/null) || return 1
    case "$pids" in ''|*[!0-9]*) return 1 ;; esac
    [ "/proc/$pids/exe" -ef "$1" ]
}
core_stopped() { ! pidof CrashCore >/dev/null 2>&1; }
active_digest() { owned_app && cat "$live/.permanent-managed"; }
read_release() {
    regular "$choice" && [ "$(stat -c %s "$choice")" -le 131 ] || return 1
    {
        IFS= read -r chosen && IFS= read -r older || return 1
        trailing=
        if IFS= read -r trailing || [ -n "$trailing" ]; then return 1; fi
    } <"$choice"
    valid_digest "$chosen" && { [ -z "$older" ] || valid_digest "$older"; } && [ "$chosen" != "$older" ]
}
write_release() (
    mount_guard && private_dir "$home" || return 1
    if [ -e "$choice" ] || [ -L "$choice" ]; then
        read_release || return 1
        [ "$chosen" != "$1" ] || [ "$older" != "$2" ] || return 0
    fi
    out=$(mktemp "$home/.release.XXXXXX") || return 1
    if printf '%s\n%s\n' "$1" "$2" >"$out" && mv -f "$out" "$choice"; then return 0; fi
    rm -f "$out"
    return 1
)
sync_volume() { sync >/dev/null 2>&1; }
read_marker() {
    marker_value=none
    [ -e "$marker" ] || [ -L "$marker" ] || return 0
    regular "$marker" && [ "$(stat -c %s "$marker")" -le 8 ] || return 1
    marker_value=$(cat "$marker") || return 1
    case "$marker_value" in pending|skipped) ;; *) return 1 ;; esac
}
write_marker() {
    mount_guard && read_marker || return 1
    out=$(mktemp "$state/.interrupt.XXXXXX") || return 1
    if printf '%s\n' "$1" >"$out" && mv -f "$out" "$marker"; then sync_volume "$state"; return; fi
    rm -f "$out"
    return 1
}
clear_marker() {
    mount_guard && read_marker || return 1
    [ "$marker_value" = none ] || { rm -f "$marker" && sync_volume "$state"; }
}

acquire_profile() {
    [ -d "$runtime" ] && [ "$(readlink -f "$runtime")" = "$runtime" ] || return 1
    waits=0
    while ! mkdir "$profile_lock" 2>/dev/null; do
        canonical_dir "$profile_lock" || return 1
        [ "$waits" -lt 300 ] || return 1
        waits=$((waits + 1)); sleep 1
    done
    profile_inode=$(inode "$profile_lock") || return 1
    profile_ours=yes
    IFS=' ' read -r pid rest </proc/self/stat && printf '%s\n' "$pid" >"$profile_lock/owner"
}
release_locks() {
    if [ "$profile_ours" = yes ] && [ ! -L "$profile_lock" ] &&
       [ "$(inode "$profile_lock")" = "$profile_inode" ]; then
        rm -f "$profile_lock/owner" "$profile_lock/pending" "$profile_lock/yaml" \
            "$profile_lock/url" "$profile_lock/rendered" "$profile_lock/provider"
        rmdir "$profile_lock" 2>/dev/null || :
    fi
    if [ ! -L "$lifecycle_lock" ] && [ "$(inode "$lifecycle_lock")" = "$life_inode" ]; then
        rmdir "$lifecycle_lock" 2>/dev/null || :
    fi
    if [ -n "$trial_code" ]; then rm -f "$trial_code"; fi
}
interrupt_transition() {
    trap '' HUP INT TERM
    if [ "${transition_pending:-no}" = yes ] && [ "$profile_ours" = yes ]; then
        # No retry on an operator interruption. Leave the marker intact so
        # interrupted work cannot be silently repeated next boot.
        if return_stock_if_needed; then
            fail interrupted_stock_verified
        else
            fail interrupted_stock_recovery_incomplete
        fi
    fi
    exit 1
}
with_env() (
    CRASHDIR=$live
    for f in configs/ShellCrash.cfg configs/directories.env configs/command.env libs/get_config.sh; do
        regular "$live/$f" || exit 1
    done
    set +u
    . "$live/libs/get_config.sh" || :
    [ "$CRASHDIR" = "$live" ] && [ "$TMPDIR" = "$runtime" ] && [ "$BINDIR" = "$live" ] || exit 1
    case "$1" in
        health_probe) health_probe ;;
        stock_probe)
            netstat -lnp 2>/dev/null | awk -v d="$dns_redir_port" -v p="$mix_port" '
                /\/CrashCore/ {a=$4; sub(/^.*:/,"",a)
                    if($1~/^tcp/ && /LISTEN/) t[a]=1
                    if($1~/^udp/) u[a]=1}
                END {exit !(t[d]&&u[d]&&t[p])}
            ' ;;
        profile_init|profile_prepare|profile_commit|profile_verify)
            regular "$live/menus/6_core_config.sh" || exit 1
            . "$live/menus/6_core_config.sh" || exit 1
            "$@" ;;
        managed_start|managed_ready)
            regular "$live/menus/6_core_config.sh" || exit 1
            . "$live/menus/6_core_config.sh" || exit 1
            if [ "$1" = managed_start ]; then direct_start && direct_ready; else direct_ready; fi ;;
        capture|restore)
            [ -f "$home/permanent-selection.sh" ] || exit 0
            case "$db_port" in ''|*[!0-9]*) exit 1 ;; esac
            printf '%s\n' "${secret:-}" |
                sh "$home/permanent-selection.sh" "$1" "$db_port" "$state" ;;
        *) exit 1 ;;
    esac
)
panel_class() {
    listing=$(ubus call service list '{"name":"shellcrash-be6500-permanent-panel"}' 2>/dev/null) || return 1
    printf '%s' "$listing" | SC_PANEL_CMD="$live/panel.sh" lua -e '
        local c=require("cjson"); local ok,j=pcall(c.decode,io.read("*a"))
        if not ok or type(j)~="table" then os.exit(1) end
        local s=j["shellcrash-be6500-permanent-panel"]
        if s==nil then print("absent"); return end
        local i=type(s)=="table" and s.instances
        local p=type(i)=="table" and i.panel
        if type(p)~="table" or type(p.command)~="table" or #p.command~=2 or
           p.command[1]~="/bin/sh" or p.command[2]~=os.getenv("SC_PANEL_CMD") then os.exit(1) end
        for k in pairs(i) do if k~="panel" then os.exit(1) end end
        print("owned")
    ' 2>/dev/null
}
panel_port_clear() {
    listeners=$(netstat -lntp 2>/dev/null) || return 1
    printf '%s\n' "$listeners" | awk '$4 ~ /:9998$/ && /LISTEN/ {n++} END {exit n!=0}'
}
panel_start() {
    owned_direct && [ "$(panel_class)" = absent ] && [ -x "$live/panel.sh" ] || return 1
    ubus call service set '{"name":"shellcrash-be6500-permanent-panel","instances":{"panel":{"command":["/bin/sh","/data/other_vol/ShellCrash/panel.sh"],"respawn":["300","5","3"]}}}' >/dev/null 2>&1 || return 1
    n=0
    while [ "$n" -lt 12 ]; do
        if [ "$(panel_class)" = owned ] && netstat -lntp 2>/dev/null | awk '
            /LISTEN/ && $4 ~ /:9998$/ {n++; if(($4=="127.0.0.1:9998"||$4=="0.0.0.0:9998") && /uhttpd/) ok++}
            END {exit !(n==1&&ok==1)}
        '; then return 0; fi
        n=$((n+1)); sleep 1
    done
    return 1
}
panel_stop() {
    kind=$(panel_class) || return 1
    if [ "$kind" = absent ]; then panel_port_clear; return; fi
    [ "$kind" = owned ] && owned_app || return 1
    ubus call service delete '{"name":"shellcrash-be6500-permanent-panel"}' >/dev/null 2>&1 || return 1
    n=0
    while [ "$n" -lt 12 ]; do
        [ "$(panel_class)" = absent ] && panel_port_clear && return 0
        n=$((n+1)); sleep 1
    done
    return 1
}

# Reuse the reviewed formatter/stager, stock stop and restore from the trial
# sidecar. Do not execute its CLI or use its early seed. This file is installed
# alongside the manager from the reviewed bundle, never from a caller's tar.
load_trial() {
    regular "$home/trial.sh" && [ "$(tail -n 1 "$home/trial.sh")" = 'main "$@"' ] || return 1
    trial_code=$(mktemp /tmp/sc-perm-library.XXXXXX) || return 1
    sed '$d' "$home/trial.sh" >"$trial_code" || return 1
    . "$trial_code" || return 1
    live=/data/other_vol/ShellCrash
    base=/tmp/ShellCrash-be6500-permanent
    trial=$base/app
    shared=$base/shared
}
archive_file() {
    valid_digest "$1" && private_dir "$home/releases" && private_dir "$home/releases/$1" || return 1
    printf '%s/releases/%s/runtime.tar.gz\n' "$home" "$1"
}
archive_check() (
    f=$1 sum=$2
    regular "$f" && valid_digest "$sum" && [ "$(stat -c %s "$f")" -le 524288 ] || exit 1
    obtained=$(sha256sum <"$f") || exit 1
    [ "${obtained%% *}" = "$sum" ] || exit 1
    names=$(tar -tzf "$f") && details=$(tar -tvzf "$f") || exit 1
    printf '%s\n' "$names" | awk '
        !/^[A-Za-z0-9_.-]+(\/[A-Za-z0-9_.-]+)*$/ ||
        /(^|\/)\.{1,2}(\/|$)/ || /^(configs|providers|ruleset|yamls|ui|tools|task)(\/|$)/ ||
        /^\./ || /^CrashCore/ || seen[$0]++ {bad=1}
        END {exit !(NR>0&&NR<=200&&!bad)}
    ' || exit 1
    details_names=$(printf '%s\n' "$details" | awk '
        substr($1,1,1)!="-" || $3 !~ /^[0-9]+$/ {bad=1}
        {total+=$3; print $NF}
        END {exit bad || total>8388608}
    ') || exit 1
    [ "$names" = "$details_names" ] || exit 1
    # Some router BusyBox builds omit od. Compare the exact two bytes.
    abi_tmp=$(mktemp /tmp/sc-perm-abi.XXXXXX) || exit 1
    trap 'rm -f "$abi_tmp"' EXIT
    abi=1
    if printf '%s\n' "$names" | grep -qx 'libs/local[.]lua'; then abi=2; fi
    tar -xOzf "$f" be6500-permanent.abi >"$abi_tmp" &&
        { printf '%s\n' "$abi" | cmp -s - "$abi_tmp" ||
          { [ "$abi" = 2 ] && printf '3\n' | cmp -s - "$abi_tmp"; }; } || exit 1
    tar -xOzf "$f" be6500.version | awk '
        NR==1 {ok=$0 ~ /^[0-9]+\.[0-9]+\.[0-9]+-permanent-preview$/}
        END {exit !(NR==1&&ok)}
    '
)
stage_archive() {
    src=$1 wanted=$2
    case "$src" in /tmp/*) ;; *) return 1 ;; esac
    [ "$(readlink -f "$src")" = "$src" ] && archive_check "$src" "$wanted" || return 1
    private_dir "$home/releases" || return 1
    slot=$home/releases/$wanted
    if [ -e "$slot" ] || [ -L "$slot" ]; then
        private_dir "$slot" && archive_check "$slot/runtime.tar.gz" "$wanted"
        return
    fi
    count=0 total=0
    for item in "$home/releases"/* "$home/releases"/.[!.]* "$home/releases"/..?*; do
        [ -e "$item" ] || [ -L "$item" ] || continue
        valid_digest "${item##*/}" && private_dir "$item" && regular "$item/runtime.tar.gz" || return 1
        bytes=$(stat -c %s "$item/runtime.tar.gz") || return 1
        [ "$bytes" -le 524288 ] || return 1
        count=$((count+1)); total=$((total+bytes))
    done
    bytes=$(stat -c %s "$src") || return 1
    free=$(df -Pk "$home/releases" | awk 'END{print $4}')
    case "$free" in ''|*[!0-9]*) return 1 ;; esac
    [ "$count" -lt 3 ] && [ "$((total+bytes))" -le 1572864 ] &&
        [ "$free" -ge "$((768+(bytes+1023)/1024))" ] || return 1
    mkdir "$slot" || return 1
    if cp "$src" "$slot/archive.new" && archive_check "$slot/archive.new" "$wanted" &&
        mv -f "$slot/archive.new" "$slot/runtime.tar.gz"; then return 0; fi
    rm -f "$slot/archive.new"
    rmdir "$slot" || :
    return 1
}
discard_archive() {
    retired=$1
    retired_file=$(archive_file "$retired") || return 1
    item=${retired_file%/*}
    if [ -e "$choice" ] || [ -L "$choice" ]; then
        read_release || return 1
        [ "$retired" != "$chosen" ] && [ "$retired" != "$older" ] || return 1
    else
        chosen=
    fi
    if owned_direct; then
        [ -n "$chosen" ] && [ "$(active_digest)" = "$chosen" ] &&
            owns_core "$shared/CrashCore.raw" || return 1
    else
        verify_stock || return 1
    fi
    awk -v p="$item" '$2==p || index($2,p "/")==1 {bad=1} END {exit bad}' /proc/mounts || return 1
    for entry in "$item"/* "$item"/.[!.]* "$item"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        [ "$entry" = "$retired_file" ] || return 1
    done
    archive_check "$retired_file" "$retired" &&
        rm "$retired_file" && rmdir "$item" && sync_volume "$home"
}
program_purge_inventory() (
    private_dir "$home/releases" || exit 1
    awk -v p="$home/releases" '$2==p || index($2,p "/")==1 {bad=1} END {exit bad}' /proc/mounts || exit 1
    for item in "$home/releases"/* "$home/releases"/.[!.]* "$home/releases"/..?*; do
        [ -e "$item" ] || [ -L "$item" ] || continue
        name=${item##*/}
        valid_digest "$name" && private_dir "$item" && regular "$item/runtime.tar.gz" || exit 1
        for file in "$item"/* "$item"/.[!.]* "$item"/..?*; do
            [ -e "$file" ] || [ -L "$file" ] || continue
            [ "$file" = "$item/runtime.tar.gz" ] || exit 1
        done
        sum=$(sha256sum <"$item/runtime.tar.gz") || exit 1
        [ "${sum%% *}" = "$name" ] || exit 1
    done
    if [ -e "$choice" ] || [ -L "$choice" ]; then
        read_release || exit 1
    fi
)
program_purge() {
    program_purge_inventory || return 1
    for item in "$home/releases"/*; do
        [ -e "$item" ] || continue
        private_dir "$item" && regular "$item/runtime.tar.gz" || return 1
        rm "$item/runtime.tar.gz" && rmdir "$item" || return 1
    done
    if [ -e "$choice" ] || [ -L "$choice" ]; then
        read_release && rm "$choice" || return 1
    fi
    sync_volume "$home"
}
discard_inactive() {
    no_mount "$live" && no_mount "$live/configs/direct" || return 1
    [ -d "$base" ] || { [ ! -e "$base" ] && [ ! -L "$base" ]; return; }
    owned_stage && tmp_stage || return 1
    # A different trial uses a different root. An unexpected nested mount
    # under this base must not be detached or recursively removed.
    awk -v b="$base" -v k="$shared/CrashCore.raw" '
        index($2,b "/")==1 && $2!=k {bad=1} END {exit bad}
    ' /proc/mounts || return 1
    release_assets && umount "$base" && rmdir "$base"
}
verify_stock() {
    no_mount "$live" && no_mount "$live/configs/direct" &&
        owns_core "$live/CrashCore.raw" && [ -s "$runtime/crash_start_time" ] &&
        with_env stock_probe >/dev/null 2>&1
}
start_stock() {
    no_mount "$live" && no_mount "$live/configs/direct" && core_stopped || return 1
    prepare_stock_core && restore >/dev/null 2>&1 && verify_stock || return 1
}
return_stock_if_needed() {
    if owned_app; then
        panel_stop && detach_managed || return 1
    else
        no_mount "$live" && no_mount "$live/configs/direct" || return 1
    fi
    discard_inactive || return 1
    verify_stock || start_stock
}
# Caller holds both locks and has stopped its panel. Never force any unmount.
detach_managed() {
    owned_app && no_foreign_below_live || return 1
    if ! no_mount "$live/configs/direct"; then owned_direct || return 1; fi
    if ! core_stopped; then owns_core "$shared/CrashCore.raw" && stop_live || return 1; fi
    core_stopped || return 1
    if ! no_mount "$live/configs/direct"; then
        owned_direct && umount "$live/configs/direct" || return 1
    fi
    no_mount "$live/configs/direct" && owned_app && umount "$live" || return 1
    discard_inactive
}
# Requires the original tree visible, either running or stopped by this
# transaction. Both startup actions happen only after exclusive ownership.
start_candidate() {
    digest=$1
    file=$(archive_file "$digest") || return 1
    no_mount "$live" && no_mount "$live/configs/direct" && no_foreign_below_live &&
        archive_check "$file" "$digest" && discard_inactive || return 1
    # A failed first migration must not leak a candidate into an ABI 1 retry.
    if [ "$profile_ours" = yes ]; then rm -f "$profile_lock/pending" || return 1; fi
    prepare_stock_core && prepare "$file" >/dev/null || return 1
    prepared_inode=$(inode "$base") || return 1
    if ! printf '%s\n' "$digest" >"$base/.permanent-owner-v1"; then
        # This invocation just created the tmpfs; do not dismantle an
        # unproven previous mount, even if its path matches.
        if no_mount "$live" && one_mount "$base" sc-trial tmpfs &&
           [ "$(inode "$base")" = "$prepared_inode" ] &&
           [ "$(cat "$trial/.trial")" = "$digest" ]; then
            umount "$base" && rmdir "$base" || :
        fi
        return 1
    fi
    owned_stage && verify_keys && share_assets || return 1
    direct=$(profile_root "$trial") || return 1
    if [ "$direct" = "$state/local9" ]; then
        storage local-init || return 1
    else
        storage check || return 1
    fi
    mkdir "$trial/configs/direct" || return 1
    printf '%s\n' "$digest" >"$trial/.permanent-managed" || return 1
    if ! core_stopped; then verify_stock && stop_live || return 1; fi
    core_stopped && mount -o bind "$trial" "$live" && owned_app &&
        mount -o bind "$direct" "$live/configs/direct" && owned_direct &&
        storage bound "$live/configs/direct" && core_stopped || return 1
    if [ -e "$live/libs/local.lua" ]; then
        regular "$live/libs/local.lua" && with_env profile_init >/dev/null 2>&1 || return 1
    fi
    with_env managed_start >/dev/null 2>&1 && owns_core "$shared/CrashCore.raw" || return 1
    with_env restore >/dev/null 2>&1 || :
    if [ -e "$live/libs/local.lua" ]; then
        with_env profile_verify >/dev/null 2>&1 || return 1
        if [ -f "$profile_lock/pending" ]; then
            with_env profile_commit >/dev/null 2>&1 && rm -f "$profile_lock/pending" || return 1
        fi
    fi
    if ! panel_start; then printf 'panel=unavailable_routing_healthy\n' >&2; fi
    return 0
}

# The only flash-side boot hook edit. Preserve unrelated lines; refuse
# duplicate/similar markers and an unverified existing owner.
edit_hook() {
    change=$1
    if [ -e "$hook" ] || [ -L "$hook" ]; then
        regular "$hook" && [ "$(stat -c %u "$hook")" = 0 ] || return 1
        if [ -s "$hook" ]; then
            # A sentinel prevents command substitution from stripping the LF.
            last_byte=$(tail -c 1 "$hook" && printf x) || return 1
            [ "$last_byte" = "$(printf '\nx')" ] || return 1
        fi
        hook_mode=$(stat -c %a "$hook") && hook_group=$(stat -c %g "$hook") &&
            before_hook=$(sha256sum <"$hook") || return 1
        source_hook=$hook
    else
        [ "$change" = remove ] && return 0
        hook_mode=700 hook_group=0 before_hook=
        source_hook=/dev/null
    fi
    out=$(mktemp "${hook%/*}/.sc-perm-hook.XXXXXX") || return 1
    if awk -v mode="$change" -v line="$hook_line" '
        $0==line {n++; if(mode=="add") print; next}
        /SC_BE6500_PERMANENT_V1/ {bad=1}
        {print}
        END {if (bad||n>1) exit 1; if(mode=="add"&&n==0) print line}
    ' "$source_hook" >"$out" &&
       chmod "$hook_mode" "$out" && chgrp "$hook_group" "$out"; then
        if [ "$source_hook" = "$hook" ]; then
            if regular "$hook" && [ "$(sha256sum <"$hook")" = "$before_hook" ]; then
                if cmp -s "$out" "$hook"; then rm -f "$out"; return 0; fi
                mv -f "$out" "$hook" && sync_volume "${hook%/*}" && return 0
            fi
        elif [ ! -e "$hook" ] && [ ! -L "$hook" ]; then
            mv -T -n "$out" "$hook" && [ ! -e "$out" ] && sync_volume "${hook%/*}" && return 0
        fi
    fi
    rm -f "$out"
    return 1
}
show_status() {
    if owned_direct; then live_mode=managed; elif no_mount "$live"; then live_mode=stock_path_visible; else live_mode=unverified_mount; fi
    printf 'permanent=%s\n' "$live_mode"
    if [ "$live_mode" = managed ]; then
        case "$(panel_class)" in owned) printf 'panel=registered\n' ;; *) printf 'panel=unavailable_or_unverified\n' ;; esac
    fi
    if mount_guard && read_marker; then printf 'last_interruption=%s\n' "$marker_value"; else printf 'last_interruption=unknown\n'; fi
    if read_release; then printf 'selected_release=%s\nprevious_release=%s\n' "$chosen" "$older"; fi
    if private_dir "$boot_once" && regular "$boot_once/result"; then
        awk 'NR<=12 && /^[a-z_]+=[a-z0-9_]+$/ {print "boot_"$0}' "$boot_once/result"
    fi
}
prune_releases() (
    read_release && [ -n "$older" ] || return 0
    for dir in "$home/releases"/*; do
        id=${dir##*/}
        valid_digest "$id" || continue
        [ "$id" != "$chosen" ] && [ "$id" != "$older" ] || continue
        discard_archive "$id" || echo "cleanup_skipped=$id" >&2
    done
)
transition_from_stock() {
    requested=$1
    verify_stock && [ "$(panel_class)" = absent ] && panel_port_clear &&
        archive_check "$(archive_file "$requested")" "$requested" &&
        acquire_profile && write_marker pending || return 1
    transition_pending=yes
    with_env capture >/dev/null 2>&1 || :
    if start_candidate "$requested" && write_release "$requested" "$previous_choice"; then
        clear_marker || printf 'marker=retained_automatic_retry_will_skip\n' >&2
        printf 'permanent=managed\n'
        return 0
    fi
    if return_stock_if_needed; then
        clear_marker || :
        fail candidate_failed_stock_verified
    else
        fail activation_and_stock_recovery_incomplete
    fi
}
upgrade() {
    requested=$1
    owned_direct && read_release && [ "$(active_digest)" = "$chosen" ] &&
        [ "$chosen" != "$requested" ] && storage bound "$live/configs/direct" &&
        archive_check "$(archive_file "$requested")" "$requested" &&
        archive_check "$(archive_file "$chosen")" "$chosen" || return 1
    last_good=$chosen
    panel_stop && acquire_profile && write_marker pending || return 1
    transition_pending=yes
    with_env capture >/dev/null 2>&1 || :
    detach_managed || { fail old_managed_stop_incomplete; return 1; }
    if start_candidate "$requested" && write_release "$requested" "$last_good"; then
        clear_marker || printf 'marker=retained_automatic_retry_will_skip\n' >&2
        prune_releases
        printf 'permanent=upgrade_healthy\n'
        return 0
    fi
    # Clear only our failed candidate and give the verified prior build one
    # attempt. The same persisted slot index is not rewritten by this swap.
    if (if owned_app; then panel_stop && detach_managed; else discard_inactive; fi) &&
       core_stopped && start_candidate "$last_good"; then
        clear_marker || :
        fail upgrade_failed_previous_managed_verified
    elif return_stock_if_needed; then
        clear_marker || :
        fail upgrade_failed_stock_verified
    else
        fail upgrade_recovery_incomplete
    fi
}
boot_flow() {
    mount_guard && read_marker && read_release || return 1
    if [ "$marker_value" = pending ]; then
        write_marker skipped || return 1
        printf 'permanent=automatic_attempt_skipped_once\n'; return 0
    fi
    # The stock S19 service starts first. The background hook waits
    # only for its verified ready state, never substitutes for it.
    waits=0
    while ! verify_stock; do
        [ "$waits" -lt 90 ] || return 1
        waits=$((waits + 1)); sleep 1
    done
    previous_choice=$older
    transition_from_stock "$chosen"
}
boot_start() {
    if ! mkdir "$boot_once" 2>/dev/null; then
        private_dir "$boot_once" || return 1
        return 0
    fi
    boot_result=0
    boot_flow >"$boot_once/result" 2>&1 || boot_result=$?
    cat "$boot_once/result"
    return "$boot_result"
}
rollback_or_uninstall() {
    action=$1
    # A deliberate return to stock must remain stock on next boot.
    edit_hook remove || return 1
    if owned_app; then
        panel_stop && acquire_profile || return 1
        transition_pending=yes
        return_stock_if_needed || return 1
    else
        verify_stock || return 1
    fi
    clear_marker || return 1
    if [ "$action" = uninstall ] && [ "${2:-}" = --purge ]; then
        verify_stock && program_purge_inventory && storage purge ||
            { fail config_purge_refused_stock_verified; return 1; }
        program_purge || { fail config_purged_program_purge_incomplete_stock_verified; return 1; }
        printf 'permanent=owned_state_and_program_purged_stock_verified\n'
    else
        printf 'permanent=stock_verified_data_preserved\n'
    fi
}
# Invoked by managed cron only. Never use provider readiness or WAN traffic
# as a liveness signal. Unknown observations break the streak.
health_probe() {
    case "$db_port:$dns_redir_port:$mix_port" in *[!0-9:]*|:*|*::*|*:) return 1 ;; esac
    # Any HTTP response (including 401) proves the controller is responding.
    if ! health_http; then
        case "$health_rc" in 7|28|52|56) echo controller; return 0 ;; *) return 1 ;; esac
    fi
    sockets=$(netstat -lnp 2>/dev/null) || return 1
    printf '%s\n' "$sockets" | awk -v pid="$pids" -v d="$dns_redir_port" -v m="$mix_port" '
      $NF == pid "/CrashCore" {
        a=$4; sub(/^.*:/,"",a)
        if ($1~/^tcp/ && /LISTEN/ && a==m) mix=1
        if (a==d && ($1~/^udp/ || ($1~/^tcp/ && /LISTEN/))) dns=1
      }
      END {if(!mix) exit 1; print dns ? "ok" : "dns"}'
}
health_http() {
    curl -q -s --noproxy '*' --max-time 2 -o /dev/null "http://127.0.0.1:$db_port/version" ||
        { health_rc=$?; return 1; }
}
health_now() { read -r up rest </proc/uptime && echo "${up%%.*}"; }
health_event() (
    owned_app || exit 0
    event="$live/configs/.last-health"
    printf '%s %s %s\n' "$(date +%s)" "$reason" "$1" >"$event.new" && mv -f "$event.new" "$event"
)
# run() holds the lifecycle lock. Do not detach the panel or switch releases.
# Manual stop is scoped to the current tmpfs. Only publish it after exit.
managed_service() {
    requested_service=$1
    owned_direct && read_release && [ "$(active_digest)" = "$chosen" ] &&
        [ ! -e "$base/.health-stop" ] && regular "$live/start.sh" || return 1
    [ ! -e "$profile_lock" ] && [ ! -L "$profile_lock" ] || return 75
    case "$requested_service" in
        start) core_stopped || return 1 ;;
        stop|restart) owns_core "$shared/CrashCore.raw" || return 1 ;;
        *) return 2 ;;
    esac
    if [ "$requested_service" != stop ]; then
        storage bound "$live/configs/direct" || return 1
    fi
    acquire_profile || return 1
    # No second stop on stale start requests. Never stop a foreign core.
    if [ "$requested_service" != start ]; then
        owns_core "$shared/CrashCore.raw" && stop_live && core_stopped || return 1
        rm -f "$runtime/crash_start_time" || return 1
        if [ "$requested_service" = stop ]; then
            mkdir "$base/.service-stopped" || return 1
            return 0
        fi
    fi
    core_stopped || return 1
    if [ -e "$base/.service-stopped" ]; then
        rmdir "$base/.service-stopped" || return 1
    fi
    # direct_start waits for this launch's afstart marker. managed_start
    # also verifies the controller, listeners, tunnel and providers.
    if with_env managed_start >/dev/null 2>&1 && owns_core "$shared/CrashCore.raw" &&
        [ "$(with_env health_probe)" = ok ]; then
        return 0
    fi
    # Keep the panel reachable for retry. Do not leave a half-ready core
    # forwarding traffic after a failed health probe.
    if owns_core "$shared/CrashCore.raw" || core_stopped; then
        stop_live && core_stopped && rm -f "$runtime/crash_start_time" || return 1
    fi
    return 1
}

health_tick() {
    [ ! -e "$base/.service-stopped" ] || return 0
    [ ! -e "$base/.health-stop" ] && [ ! -d "$profile_lock" ] && [ -s "$runtime/crash_start_time" ] &&
        owned_direct && owns_core "$shared/CrashCore.raw" || return 0
    hp=$pids
    hf=$base/.health
    now=$(health_now) || return 1
    prev=0 count=0 last=0 older_at=0 prior=none
    if [ -f "$hf" ]; then
        read -r prev count last older_at prior <"$hf" || return 1
        [ "$((now-prev))" -ge 150 ] || return 0
        [ "$((now-prev))" -le 270 ] || count=0
    fi
    reason=$(with_env health_probe) || reason=unknown
    case "$reason" in
        controller|dns)
            [ "$prior" = "$hp-$reason" ] || count=0
            count=$((count+1)) ;;
        *) count=0 ;;
    esac
    if [ "$count" -lt 3 ]; then
        printf '%s\n' "$now $count $last $older_at $hp-$reason" >"$hf"
        return
    fi
    [ ! -d "$profile_lock" ] && owns_core "$shared/CrashCore.raw" && [ "$hp" = "$pids" ] &&
        read_release && [ "$(active_digest)" = "$chosen" ] && acquire_profile &&
        [ "$(with_env health_probe)" = "$reason" ] && storage bound "$live/configs/direct" && write_marker pending || return 1
    transition_pending=yes
    if [ "$older_at" = 0 ] || [ "$((now-older_at))" -ge 1800 ]; then
        printf '%s\n' "$now 0 $now $last none" >"$hf" || return 1
        health_event restarting || :
        logger -t sc-health "restart: $reason" || :
        if with_env managed_start >/dev/null 2>&1 && owns_core "$shared/CrashCore.raw" &&
            [ "$(with_env health_probe)" = ok ]; then
            health_event recovered || :
            with_env restore >/dev/null 2>&1 || :
            transition_pending=no
            clear_marker
            return
        fi
    fi
    health_event fallback || :
    : >"$base/.health-stop"
    logger -t sc-health "falling back to stock: $reason" || :
    if return_stock_if_needed; then
        transition_pending=no
        clear_marker
    else
        logger -t sc-health 'stock recovery incomplete' || :
        return 1
    fi
}

# Caller owns both locks. Keep readiness checks and stock fallback.
# The current configuration stays authoritative until commit.
profile_launch() {
    core_stopped && with_env managed_start >/dev/null 2>&1 &&
        owns_core "$shared/CrashCore.raw" &&
        [ "$(with_env health_probe)" = ok ] || return 1
    with_env restore >/dev/null 2>&1 || :
    with_env profile_verify >/dev/null 2>&1
}
managed_profile() {
    owned_direct && read_release && [ "$(active_digest)" = "$chosen" ] &&
        regular "$live/libs/local.lua" && regular "$live/start.sh" &&
        storage bound "$live/configs/direct" || return 22
    [ ! -e "$base/.service-stopped" ] && [ ! -e "$base/.health-stop" ] &&
        owns_core "$shared/CrashCore.raw" || return 26
    [ ! -e "$profile_lock" ] && acquire_profile || return 75
    with_env profile_prepare "$1" "$2" >/dev/null 2>&1 || return $?
    with_env capture >/dev/null 2>&1 || return 23
    write_marker pending || return 22
    transition_pending=yes
    if owns_core "$shared/CrashCore.raw" && stop_live && profile_launch &&
        with_env profile_commit >/dev/null 2>&1; then
        transition_pending=no
        clear_marker || return 23
        return 0
    fi
    if rm -f "$profile_lock/pending" &&
       { core_stopped || { owns_core "$shared/CrashCore.raw" && stop_live; }; } &&
       profile_launch; then
        transition_pending=no
        clear_marker || :
        return 28
    fi
    if return_stock_if_needed; then
        transition_pending=no
        clear_marker || :
    fi
    return 29
}

# Runs in a separate procd job, never inside the panel being stopped.
# While stock is active a disposable, upload-only CGI has the same LAN gate.
rescue_close() {
    if [ -n "${rescue_pid:-}" ]; then
        kill "$rescue_pid" 2>/dev/null || :
        wait "$rescue_pid" 2>/dev/null || :
        rescue_pid=
    fi
}
rescue_cleanup() {
    rescue_close
    if [ -n "${rescue:-}" ] && private_dir "$rescue" && [ "$(inode "$rescue")" = "$rescue_id" ]; then
        rm -f "$rescue/web/cgi-bin/profile" "$rescue/web/index.html" "$rescue/local.lua" \
            "$rescue/guard" "$rescue/body" "$rescue/out" "$rescue/accepted"
        rmdir "$rescue/busy" 2>/dev/null || :
        rmdir "$rescue/web/cgi-bin" "$rescue/web" "$rescue" 2>/dev/null || :
    fi
}
retire() {
    # Let the requesting CGI flush its 202 response before stopping uhttpd.
    sleep 2
    owned_direct && read_release && [ "$(active_digest)" = "$chosen" ] &&
        [ "$(profile_root "$live")" = "$state/local9" ] &&
        storage bound "$live/configs/direct" || return 1
    if [ "$1" = stock ]; then rollback_or_uninstall rollback; return; fi
    core_stopped && private_dir "$base/.service-stopped" && command -v uhttpd >/dev/null || return 1
    rescue=$(mktemp -d /tmp/sc-upload.XXXXXX) || return 1
    rescue_id=$(inode "$rescue") || return 1
    trap 'rescue_cleanup; release_locks' EXIT
    dir9=$state/local9
    mkdir -p "$rescue/web/cgi-bin" &&
        cp "$live/web/cgi-bin/profile" "$rescue/web/cgi-bin/profile" &&
        chmod 700 "$rescue/web/cgi-bin/profile" &&
        cp "$live/libs/local.lua" "$rescue/local.lua" &&
        cp "$dir9/config.yaml" "$rescue/guard" || return 1
    cat >"$rescue/web/index.html" <<'PAGE' || return 1
<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
<title>恢复家庭网络</title><style>body{background:#12261e;color:#faf6e7;font:17px/1.6 system-ui;margin:12vh auto;max-width:28em;padding:24px}input,button{display:block;margin:20px 0;padding:12px;max-width:90%}button{background:#faf6e7;color:#12261e;border:0;border-radius:12px}</style>
<h2>原版已接管</h2><p id="info">本地配置已删除。临时上传入口开放 10 分钟，请使用之前下载的模板。上传成功后将尝试重新接管。</p>
<input type=file accept=".yaml,.yml" id="file"><button id="send">上传并启用</button>
<script>
const send=document.querySelector('#send'),info=document.querySelector('#info');
send.onclick=async()=>{
 const f=document.querySelector('#file').files[0];
 if(!f||!f.size||f.size>262144){info.textContent='请选择不超过 256 KiB 的 YAML 文件。';return}
 send.disabled=true;
 try{
 const r=await fetch('/cgi-bin/profile?upload-config',{method:'POST',headers:{'Content-Type':'application/x-shellcrash'},body:f});
 if(r.status===202){info.textContent='已提交，请稍后刷新确认。若无法访问，请检查原版服务和接管状态。';return}
 info.textContent='未接受该配置，请检查模板。'
 }catch{info.textContent='入口已关闭或连接中断，请核实服务状态。'}
 send.disabled=false
}
</script>
PAGE
    rollback_or_uninstall rollback && verify_stock && mount_guard &&
        private_dir "$dir9" && regular "$dir9/config.yaml" &&
        cmp -s "$dir9/config.yaml" "$rescue/guard" || return 1
    transition_pending=no
    # Do not hold the old core lock through another activation.
    if [ -d "$profile_lock" ]; then
        [ "$(inode "$profile_lock")" = "$profile_inode" ] &&
            rm -f "$profile_lock/owner" && rmdir "$profile_lock" || return 1
    fi
    profile_ours=no
    (set -C; echo 1 >"$dir9/deleted") && sync &&
        rm "$dir9/config.yaml" && rm -f "$dir9/config.yaml.new" && sync || return 1
    uhttpd -f -p 0.0.0.0:9998 -h "$rescue/web" -c /dev/null -x /cgi-bin -t 30 -T 30 &
    rescue_pid=$!
    remaining=600
    while [ "$remaining" -gt 0 ] && kill -0 "$rescue_pid" 2>/dev/null; do
        if regular "$rescue/accepted"; then
            sleep 2
            rescue_close
            previous_choice=$older
            transition_from_stock "$chosen" && edit_hook add
            return
        fi
        remaining=$((remaining-1))
        sleep 1
    done
}

run() {
    rescue= rescue_pid= rescue_id=
    action=${1:-}
    case "$action" in
        retire)
            [ "$#" = 2 ] || return 2
            case "$2" in stock|delete) ;; *) return 2 ;; esac ;;
        service)
            [ "$#" = 2 ] || return 2
            case "$2" in start|stop|restart) ;; *) return 2 ;; esac ;;
        upload-config|set-subscription)
            [ "$#" = 2 ] || return 2
            case "$2" in ''|*[!0-9]*|0*) return 2 ;; esac
            [ "${#2}" -le 6 ] && [ "$2" -le 262144 ] || return 2 ;;
        provision|activate|upgrade|discard) [ "$#" = 2 ] || { usage; return 2; } ;;
        stage) [ "$#" = 3 ] || { usage; return 2; } ;;
        uninstall)
            [ "$#" = 1 ] || { [ "$#" = 2 ] && [ "$2" = --purge ]; } || { usage; return 2; } ;;
        status|health|marker-clear|install|boot|rollback) [ "$#" = 1 ] || { usage; return 2; } ;;
        *) usage; return 2 ;;
    esac
    [ "$(id -u)" = 0 ] && [ "$(uname -m)" = aarch64 ] || { fail target_router_only; return 1; }
    home=/data/shellcrash-be6500
    state=/data/userdisk/shellcrash-be6500/state
    direct=$state/direct
    hook=/data/auto_start.sh
    hook_line='/bin/sh /data/shellcrash-be6500/permanent.sh boot >/dev/null 2>&1 & # SC_BE6500_PERMANENT_V1'
    runtime=/tmp/ShellCrash
    marker=$state/interrupted
    choice=$home/selected-release
    boot_once=/tmp/sc-perm-boot.once
    lifecycle_lock=/tmp/sc-trial.lock
    profile_lock=$runtime/direct.lock
    profile_ours=no trial_code= profile_inode= life_inode= transition_pending=no
    live=/data/other_vol/ShellCrash
    base=/tmp/ShellCrash-be6500-permanent
    trial=$base/app shared=$base/shared
    [ "$(readlink -f "$0")" = "$home/permanent.sh" ] && private_dir "$home" &&
        canonical_dir "$live" && one_mount /tmp '' tmpfs || { fail unverified_installation_paths; return 1; }
    if [ "$action" = status ]; then show_status; return; fi
    mkdir "$lifecycle_lock" 2>/dev/null || { case "$action" in service|upload-config|set-subscription) return 75;; esac; fail lifecycle_busy; return 1; }
    life_inode=$(inode "$lifecycle_lock") || return 1
    trap release_locks EXIT
    trap interrupt_transition HUP INT TERM
    load_trial || { fail reviewed_trial_library_unavailable; return 1; }
    case "$action" in
        upload-config|set-subscription) managed_profile "$1" "$2" ;;
        retire) retire "$2" ;;
        service) managed_service "$2" ;;
        health) health_tick ;;
        provision)
            case "$2" in /tmp/*|"$state/snapshot") ;; *) return 1 ;; esac
            [ "$(readlink -f "$2")" = "$2" ] && verify_stock && storage import "$2" ;;
        stage) stage_archive "$2" "$3" ;;
        discard) discard_archive "$2" || { fail retired_archive_unverified_or_protected; return 1; } ;;
        marker-clear) clear_marker ;;
        activate)
            valid_digest "$2" || return 1
            previous_choice=
            if [ -e "$choice" ] || [ -L "$choice" ]; then
                read_release || return 1
                [ "$chosen" = "$2" ] && previous_choice=$older || previous_choice=$chosen
            fi
            transition_from_stock "$2" && prune_releases ;;
        install)
            owned_direct && read_release && [ "$(active_digest)" = "$chosen" ] &&
                owns_core "$shared/CrashCore.raw" && with_env managed_ready >/dev/null 2>&1 &&
                storage bound "$live/configs/direct" && edit_hook add || return 1
            if [ "$(panel_class)" != owned ]; then printf 'panel=unavailable_routing_healthy\n' >&2; fi ;;
        boot) boot_start ;;
        rollback|uninstall) rollback_or_uninstall "$action" "${2:-}" ;;
        upgrade) valid_digest "$2" && upgrade "$2" ;;
    esac
}
run "$@"

#!/bin/sh
# Development-only synthetic rehearsal: no service start, router or install.
set -eu
umask 077
LC_ALL=C
export LC_ALL

die() { printf 'offline_rehearsal=refused\nreason=%s\n' "$1"; exit 1; }
usage() {
    printf '%s\n' "Usage: $0 --synthetic-rehearsal SNAPSHOT_DIR TRUSTED_STATIC_AMD64_CORE CORE_SHA256" >&2
    exit 2
}
[ "$#" -eq 4 ] && [ "$1" = --synthetic-rehearsal ] || usage
[ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ] || die amd64_linux_dev_only
[ "$(id -u)" != 0 ] || die run_as_unprivileged_dev_user
snapshot=$2 core=$3 expected=$4
case "$expected" in ''|*[!0-9a-f]*) die invalid_core_checksum ;; esac
[ "${#expected}" -eq 64 ] || die invalid_core_checksum
[ -f "$core" ] && [ -x "$core" ] && [ "$(readlink -f "$core")" = "$core" ] || die trusted_validator_unavailable
size=$(stat -c %s "$core") || die trusted_validator_unavailable
[ "$size" -gt 0 ] && [ "$size" -le 67108864 ] || die validator_size_exceeds_bound
core_digest=$(sha256sum <"$core") || die cannot_read_validator
[ "${core_digest%% *}" = "$expected" ] || die validator_checksum_mismatch
script=$(readlink -f "$0") || die verifier_unavailable
verifier=${script%/*}/trial-profile-verify.sh
[ -f "$verifier" ] && [ ! -L "$verifier" ] || die verifier_unavailable
/bin/sh "$verifier" --verify "$snapshot" >/dev/null 2>&1 || die source_snapshot_refused
seal_line=$(sha256sum <"$snapshot/INTEGRITY") || die source_snapshot_refused
initial_seal=${seal_line%% *}

# Deliberately require dev-host tools rather than attempting a router fallback.
unshare_bin=/usr/bin/unshare
mount_bin=/usr/bin/mount
timeout_bin=/usr/bin/timeout
chroot_bin=/usr/sbin/chroot
env_bin=/usr/bin/env
for tool in "$unshare_bin" "$mount_bin" "$timeout_bin" "$chroot_bin" "$env_bin"; do
    [ -x "$tool" ] || die isolation_tool_unavailable
done
outer_user=$(readlink /proc/self/ns/user) || die isolation_unavailable
outer_mount=$(readlink /proc/self/ns/mnt) || die isolation_unavailable
outer_net=$(readlink /proc/self/ns/net) || die isolation_unavailable
outer_pid=$(readlink /proc/self/ns/pid) || die isolation_unavailable
work=$(mktemp -d /tmp/sc-offline-rehearsal.XXXXXX) || die rehearsal_directory_unavailable
trap 'rmdir "$work" 2>/dev/null || :' EXIT
trap 'exit 1' HUP INT TERM

# This worker has no external direct entry point. No candidate bytes or core
# execute before we have distinct namespaces and a verified private tmpfs.
if "$unshare_bin" -Urnmpf --kill-child=SIGKILL --propagation private /bin/sh -eu -s -- \
    "$work" "$snapshot" "$core" "$expected" "$verifier" "$outer_user" "$outer_mount" "$outer_net" "$outer_pid" \
    "$mount_bin" "$timeout_bin" "$chroot_bin" "$env_bin" "$initial_seal" 2>/dev/null <<'WORKER'
umask 077
fail() { printf 'isolated_result=refused\nreason=%s\n' "$1"; exit 1; }
work=$1 snapshot=$2 core=$3 expected=$4 verifier=$5
old_user=$6 old_mount=$7 old_net=$8 old_pid=$9
shift 9
mount_bin=$1 timeout_bin=$2 chroot_bin=$3 env_bin=$4 initial_seal=$5
new_user=$(readlink /proc/self/ns/user) || fail namespace_identity_unavailable
new_mount=$(readlink /proc/self/ns/mnt) || fail namespace_identity_unavailable
new_net=$(readlink /proc/self/ns/net) || fail namespace_identity_unavailable
new_pid=$(readlink /proc/self/ns/pid) || fail namespace_identity_unavailable
[ "$new_user" != "$old_user" ] && [ "$new_mount" != "$old_mount" ] &&
    [ "$new_net" != "$old_net" ] && [ "$new_pid" != "$old_pid" ] ||
    fail namespace_not_separate
awk -F: 'NR>2 {gsub(/^[ \t]+|[ \t]+$/, "", $1); if($1=="lo") n++; else bad=1}
    END {exit !(n==1 && !bad)}' /proc/net/dev &&
    awk 'NR>1 {bad=1} END {exit bad}' /proc/net/route || fail sandbox_network_not_empty
"$mount_bin" -t tmpfs -o size=80m,mode=0700,nosuid,nodev sc-offline-check "$work" || fail private_tmpfs_unavailable
awk -v path="$work" '$2==path {n++; if($1=="sc-offline-check" && $3=="tmpfs" && $4 ~ /^rw(,|$)/) ok++}
    END {exit !(n==1 && ok==1)}' /proc/mounts || fail private_tmpfs_unverified
[ "$(stat -c %a "$work")" = 700 ] || fail private_tmpfs_not_private
# A child PID namespace and chroot have no application socket, proc, host
# libraries, data, home, or external network. Do not mount anything in jail.
copy=$work/snapshot
jail=$work/jail
mkdir "$copy" "$jail" "$jail/work" || fail isolation_layout_failed
{
    IFS= read -r active && IFS= read -r previous || fail copy_index_read_failed
} <"$snapshot/active"
case "$active" in a|b|c) ;; *) fail copy_index_changed ;; esac
case "$previous" in a|b|c|'') ;; *) fail copy_index_changed ;; esac
[ "$active" != "$previous" ] || fail copy_index_changed
copy_file() {
    [ ! -L "$1" ] && [ -f "$1" ] && [ "$(stat -c %h "$1")" = 1 ] || return 1
    bytes=$(stat -c %s "$1") || return 1
    [ "$bytes" -ge 1 ] && [ "$bytes" -le "$3" ] && cp "$1" "$2" &&
        chmod 600 "$2" && cmp -s "$1" "$2"
}
copy_file "$snapshot/active" "$copy/active" 32 &&
    copy_file "$snapshot/INTEGRITY" "$copy/INTEGRITY" 128 || fail snapshot_copy_failed
for s in "$active" "$previous"; do
    [ -n "$s" ] || continue
    [ -d "$snapshot/$s" ] && [ ! -L "$snapshot/$s" ] && mkdir "$copy/$s" &&
        copy_file "$snapshot/$s/config.yaml" "$copy/$s/config.yaml" 2097152 &&
        copy_file "$snapshot/$s/url" "$copy/$s/url" 4096 || fail snapshot_copy_failed
done
seal_line=$(sha256sum <"$copy/INTEGRITY") || fail copied_snapshot_refused
[ "${seal_line%% *}" = "$initial_seal" ] &&
    /bin/sh "$verifier" --verify "$copy" >/dev/null 2>&1 || fail copied_snapshot_refused
copy_file "$core" "$jail/mihomo" 67108864 || fail validator_copy_failed
sum=$(sha256sum <"$jail/mihomo") || fail validator_copy_failed
[ "${sum%% *}" = "$expected" ] && chmod 700 "$jail/mihomo" || fail copied_validator_unverified
checked=0
for s in "$active" "$previous"; do
    [ -n "$s" ] || continue
    # This is the ONLY core execution path. Send YAML on stdin. Never execute
    # the core outside this chroot/netns (not even for version or help).
    "$timeout_bin" -k 2 20 "$env_bin" -i HOME=/work TMPDIR=/work \
        "$chroot_bin" "$jail" /mihomo -t -f - -d /work \
        <"$copy/$s/config.yaml" >/dev/null 2>&1 || fail offline_validator_refused
    checked=$((checked + 1))
done
printf 'isolated_result=validated\nprofiles_checked=%s\n' "$checked"
WORKER
then
    rmdir "$work" 2>/dev/null || die rehearsal_directory_not_cleaned
    trap - EXIT
    printf '%s\n' 'offline_rehearsal=passed_synthetic' 'rehearsal_cleanup=complete' 'restore_performed=no' 'runtime_readiness=not_checked'
else
    die isolated_check_not_completed
fi

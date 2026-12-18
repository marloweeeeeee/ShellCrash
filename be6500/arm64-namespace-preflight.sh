#!/bin/sh
# Read-only namespace feature probe. Never mounts, launches Mihomo or starts services.
set -eu
LC_ALL=C
export LC_ALL
usage() {
    printf '%s\n' "Usage: $0 --arm64 BUSYBOX | --dev-amd64 BUSYBOX TRUSTED_BINARY_SHA256" >&2
    exit 2
}
fail() { printf 'namespace_preflight=refused\nreason=%s\n' "$1"; exit 1; }
case "${1:-}" in
    --arm64)
        [ "$#" -eq 2 ] || usage
        arch=aarch64 scope=arm64_kernel_only
        # Debian trixie busybox-static arm64 1:1.37.0-6+b9; see README chain.
        expected=7d93682be37cf6ed46699f6fff546b80bf133cf8ec342c2d04bc23387f78bc34 ;;
    --dev-amd64)
        [ "$#" -eq 3 ] || usage
        arch=x86_64 scope=amd64_development_kernel_only
        expected=$3 ;;
    *) usage ;;
esac
[ "$(uname -s)" = Linux ] && [ "$(uname -m)" = "$arch" ] || fail wrong_host_architecture
case "$expected" in ''|*[!0-9a-f]*) fail invalid_expected_digest ;; esac
[ "${#expected}" -eq 64 ] || fail invalid_expected_digest
bb=$2
[ -f "$bb" ] && [ -x "$bb" ] && [ "$(readlink -f "$bb")" = "$bb" ] || fail verifier_not_canonical_executable
sum=$(sha256sum <"$bb") || fail verifier_checksum_unavailable
[ "${sum%% *}" = "$expected" ] || fail verifier_checksum_mismatch
applets=$("$bb" --list 2>/dev/null) || fail verifier_applet_list_unavailable
for name in ash awk readlink unshare; do
    printf '%s\n' "$applets" | grep -Fxq "$name" || fail verifier_applet_unavailable
done
outer_user=$(readlink /proc/self/ns/user) || fail parent_namespace_unavailable
outer_mount=$(readlink /proc/self/ns/mnt) || fail parent_namespace_unavailable
outer_net=$(readlink /proc/self/ns/net) || fail parent_namespace_unavailable
outer_pid=$(readlink /proc/self/ns/pid) || fail parent_namespace_unavailable
printf 'scope=%s\n' "$scope"
# -f makes ash the child in the new PID namespace. Do not pass -m:
# BusyBox 1.37 can call mount even with --propagation unchanged.
if "$bb" unshare -Urnpf "$bb" ash -eu -s -- \
    "$bb" "$outer_user" "$outer_mount" "$outer_net" "$outer_pid" 2>/dev/null <<'WORKER'
fail() { printf 'child_namespace_check=refused\nreason=%s\n' "$1"; exit 1; }
bb=$1 old_user=$2 old_mount=$3 old_net=$4 old_pid=$5
new_user=$("$bb" readlink /proc/self/ns/user) || fail child_namespace_unavailable
new_mount=$("$bb" readlink /proc/self/ns/mnt) || fail child_namespace_unavailable
new_net=$("$bb" readlink /proc/self/ns/net) || fail child_namespace_unavailable
new_pid=$("$bb" readlink /proc/self/ns/pid) || fail child_namespace_unavailable
[ "$new_user" != "$old_user" ] && [ "$new_net" != "$old_net" ] &&
    [ "$new_pid" != "$old_pid" ] || fail namespace_not_separate
[ "$new_mount" = "$old_mount" ] || fail mount_namespace_unexpectedly_changed
"$bb" awk -F: 'NR>2 {gsub(/^[ \t]+|[ \t]+$/, "", $1); if($1=="lo") n++; else bad=1}
    END {exit !(n==1 && !bad)}' /proc/net/dev &&
    "$bb" awk 'NR>1 {bad=1} END {exit bad}' /proc/net/route || fail network_namespace_not_empty
if [ -r /proc/net/ipv6_route ]; then
    "$bb" awk '$NF!="lo" {bad=1} END {exit bad}' /proc/net/ipv6_route || fail unexpected_ipv6_route
fi
printf '%s\n' 'user_namespace=separate' 'mount_namespace=unchanged_not_tested' 'pid_namespace=separate' 'net_namespace=separate' 'external_interfaces_and_routes=absent'
WORKER
then
    printf '%s\n' 'namespace_preflight=passed' 'tmpfs_chroot_and_core=not_tested' 'services_changed=no'
else
    fail namespace_check_not_completed
fi

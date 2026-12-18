#!/bin/sh
# Read-only size and mount inventory. This script never authorizes installation.
set -eu
LC_ALL=C
export LC_ALL
mount_table=/proc/mounts
mode=live
guard=no
usage() {
    printf '%s\n' "Usage: $0 CANONICAL_MOUNT_PATH | --guard" >&2
    exit 2
}
reject() {
    printf 'storage_result=rejected\nreason=%s\nboot_mount_timing=not_observed\n' "$1"
    exit 2
}
case "${1:-}" in
    --guard)
        [ "$#" -eq 1 ] || usage
        guard=yes
        set -- /data/userdisk ;;
    --guard-fixture)
        [ "$#" -eq 3 ] || usage
        guard=yes
        mode=fixture
        mount_table=$2
        shift 2 ;;
    --fixture)
        [ "$#" -eq 4 ] || usage
        mode=fixture
        mount_table=$2
        fixture_available=$3
        shift 3 ;;
esac
[ "$#" -eq 1 ] || usage
target=$1
printf 'mode=%s\n' "$mode"
# Reject ambiguous syntax and risky roots; no pathname is ever inferred from df.
case "$target" in
    /) reject "filesystem_root" ;;
    /*) ;;
    *) reject "mount_path_must_be_absolute" ;;
esac
case "$target" in
    *[!A-Za-z0-9_./-]*|*/|*//*|*/./*|*/../*|*/.|*/..) reject "mount_path_not_canonical" ;;
esac
case "$mode:$target" in
    live:/data|live:/data/other|live:/data/other/*|live:/data/other_vol|live:/data/other_vol/*|live:/tmp|live:/tmp/*)
        reject "excluded_project_storage" ;;
esac
[ -d "$target" ] || reject "mount_directory_missing"
actual=$(readlink -f "$target") || reject "cannot_resolve_mount_path"
[ "$actual" = "$target" ] || reject "provide_canonical_mount_path_not_an_alias"
base="$target/shellcrash-be6500"
# Read the target identity and its subtree from the same mount-table read.
record=$(awk -v p="$target" -v b="$base" '
    $2==p {
        n++; source=$1; fs=$3; count=split($4, opt, ",")
        for(i=1;i<=count;i++) {
            if(opt[i]=="ro") ro++
            if(opt[i]=="rw") rw++
        }
    }
    $2==b || index($2,b "/")==1 {nested=1}
    END {
        if(n != 1 || source=="" || fs=="" || ro+rw != 1) exit 1
        print source, fs, ro ? "ro" : "rw", nested ? "yes" : "no"
    }
' "$mount_table") || reject "no_unique_exact_mount_record"
IFS=' ' read -r device fs access nested <<EOF
$record
EOF
printf 'filesystem=%s\nmount_access=%s\n' "$fs" "$access"
[ "$access" = rw ] || reject "mount_reports_read_only"
if [ "$guard" = yes ]; then
    [ "$device" = ubi24:plugin ] || reject "unexpected_mount_source"
    [ "$fs" = ubifs ] || reject "unexpected_mount_filesystem"
else
    case "$fs" in
        ubifs|ext4|f2fs|btrfs|xfs) ;;
        *) reject "unverified_persistent_filesystem_type" ;;
    esac
fi
# Do not accept an override or traverse a symlink in the proposed write path.
[ "$nested" = no ] || reject "unexpected_nested_mount_below_state_root"
[ ! -L "$base" ] || reject "state_root_is_symlink"
[ ! -e "$base" ] || [ -d "$base" ] || reject "state_root_is_not_directory"
if [ "$guard" = yes ]; then
    [ ! -L "$base/state" ] || reject "state_directory_is_symlink"
    [ ! -e "$base/state" ] || [ -d "$base/state" ] || reject "state_directory_is_not_directory"
    if [ "$mode" = live ]; then
        printf 'mount_guard=current_mount_identity_matches\n'
    else
        printf 'mount_guard=fixture_mount_identity_matches\n'
    fi
    printf '%s\n' 'boot_mount_timing=not_observed' 'filesystem_health=not_validated' 'installation_approval=not_assessed'
    exit 0
fi
report_size() {
    label=$1; source=$2
    if [ -L "$source" ]; then
        printf '%s=not_counted_symlink\n' "$label"
    elif [ -d "$source" ]; then
        if blocks=$(du -skx "$source" 2>/dev/null); then
            size=$(printf '%s\n' "$blocks" | awk 'NR==1 && $1 ~ /^[0-9]+$/ {v=$1} END {if(v=="")exit 1; print v}') || size=unknown
        else
            size=unknown
        fi
        printf '%s=%s\n' "$label" "$size"
    elif [ -e "$source" ]; then
        printf '%s=not_counted_not_directory\n' "$label"
    else
        printf '%s=absent\n' "$label"
    fi
}
report_size existing_candidate_profile_tree_allocated_kib "$base/state"
report_size existing_candidate_archive_tree_allocated_kib "$base/packages"
report_size existing_candidate_cache_tree_allocated_kib "$base/runtime-cache"
legacy=/data/other_vol/ShellCrash
# Fixed known cache trees only, no profile data from stock. Never follow links.
if [ "$mode" = live ] && [ -d "$legacy" ] && [ "$(readlink -f "$legacy")" = "$legacy" ]; then
    report_size existing_stock_provider_cache_allocated_kib "$legacy/providers"
    report_size existing_stock_rule_cache_allocated_kib "$legacy/ruleset"
fi
if [ "$mode" = fixture ]; then
    available=$fixture_available
else
    available=$(df -Pk "$target" 2>/dev/null | awk '
        END {if(NF < 6 || $4 !~ /^[0-9]+$/) exit 1; print $4}
    ') || reject "cannot_read_df_available_blocks"
fi
case "$available" in ''|*[!0-9]*) reject "invalid_df_available_blocks";; esac
# Current and previous slots plus the candidate, at up to 2 MiB each.
# v0.4.3 reclaims the unused slot before copying. This counts file bytes only:
# UBIFS free blocks may recover later than unlink, and overhead is separate.
peak_kib=6144
headroom=$(awk -v n="$available" -v p="$peak_kib" 'BEGIN {printf "%.0f", n-p}')
printf 'df_available_kib=%s\nprofile_only_peak_kib=%s\nheadroom_before_overhead_kib=%s\n' "$available" "$peak_kib" "$headroom"
printf '%s\n' 'not_in_profile_peak=archives,metadata,reservation,urls,cache,filesystem_reclaim_delay'
printf '%s\n' 'boot_mount_timing=not_observed' 'filesystem_health=not_validated' 'installation_approval=not_assessed'
awk -v n="$available" -v p="$peak_kib" 'BEGIN {exit !(n<=p)}' && {
    printf 'storage_result=insufficient_reported_headroom_for_full_budget\n'
    exit 3
}
printf 'storage_result=inventory_only_pending_mount_timing_and_storage_validation\n'

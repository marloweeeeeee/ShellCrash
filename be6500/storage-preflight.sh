#!/bin/sh
# Read-only size and mount inventory. This script never authorizes installation.
set -eu
LC_ALL=C
export LC_ALL
mount_table=/proc/mounts
mode=live
guard=no
state_candidate=no
# v0.4.3: current, previous, and new candidate, at up to 2 MiB each.
peak_kib=6144
usage() {
    printf '%s\n' "Usage: $0 CANONICAL_MOUNT_PATH | --guard | --state-candidate ARCHIVE_SHA256 EXTRA_RESERVE_KIB" >&2
    exit 2
}
reject() {
    printf 'storage_result=rejected\nreason=%s\nboot_mount_timing=not_observed\n' "$1"
    exit 2
}
reported_available_blocks() {
    if [ "$mode" = fixture ]; then
        printf '%s\n' "$fixture_available"
    else
        df -Pk "$target" 2>/dev/null | awk '
            END {if(NF < 6 || $4 !~ /^[0-9]+$/) exit 1; print $4}
        '
    fi
}
case "${1:-}" in
    --state-candidate)
        [ "$#" -eq 3 ] || usage
        guard=yes
        state_candidate=yes
        expected_digest=$2
        reserve_kib=$3
        trial_base=/tmp/ShellCrash-be6500-trial
        visible=/data/other_vol/ShellCrash
        set -- /data/userdisk ;;
    --state-candidate-fixture)
        [ "$#" -eq 8 ] || usage
        guard=yes
        state_candidate=yes
        mode=fixture
        mount_table=$2
        expected_digest=$3
        reserve_kib=$4
        trial_base=$5
        visible=$6
        fixture_available=$7
        shift 7 ;;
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
    if [ "$state_candidate" = no ]; then
        printf '%s\n' 'boot_mount_timing=not_observed' 'filesystem_health=not_validated' 'installation_approval=not_assessed'
        exit 0
    fi
fi

if [ "$state_candidate" = yes ]; then
    # The first pilot checks an intentionally pre-created EMPTY directory.
    # This mode does not choose it for the running service or write a marker.
    case "$expected_digest" in ''|*[!0-9a-f]*) reject "invalid_archive_digest" ;; esac
    [ "${#expected_digest}" -eq 64 ] || reject "invalid_archive_digest"
    case "$reserve_kib" in ''|0*|*[!0-9]*) reject "invalid_explicit_reserve" ;; esac
    [ "${#reserve_kib}" -le 8 ] || reject "invalid_explicit_reserve"
    trial_app="$trial_base/app"
    for path in "$trial_base" "$trial_app" "$visible"; do
        [ -d "$path" ] && [ "$(readlink -f "$path")" = "$path" ] || reject "trial_path_missing_or_linked"
    done
    # An exact private tmpfs record and open live bind are required. Checking
    # `-ef` in addition prevents a replacement at either preferred path.
    awk -v t="$trial_base" -v l="$visible" '
        $2==t || $2==l {
            if($2==t) a++;
            if($2==l) b++;
            if($1!="sc-trial" || $3!="tmpfs") bad=1
            n=split($4,f,","); rw=0; ro=0
            for(i=1;i<=n;i++) {if(f[i]=="rw") rw++; if(f[i]=="ro") ro++}
            if(rw!=1 || ro!=0) bad=1
        }
        END {exit !(a==1 && b==1 && !bad)}
    ' "$mount_table" || reject "active_trial_mounts_not_confirmed"
    [ "$visible" -ef "$trial_app" ] || reject "active_trial_identity_mismatch"
    uid=$(id -u) || reject "cannot_read_identity"
    [ "$mode" = fixture ] || [ "$uid" = 0 ] || reject "requires_local_root"
    [ "$(stat -c %u:%a "$trial_base")" = "$uid:700" ] || reject "trial_root_not_private"
    trial_marker="$trial_app/.trial"
    [ ! -L "$trial_marker" ] && [ -f "$trial_marker" ] &&
        [ "$(stat -c %s "$trial_marker")" = 65 ] &&
        [ "$(cat "$trial_marker")" = "$expected_digest" ] || reject "trial_digest_marker_mismatch"
    state="$base/state"
    [ -d "$state" ] || reject "state_directory_not_precreated"
    [ "$(stat -c %u:%a "$base")" = "$uid:700" ] || reject "state_parent_not_private"
    [ "$(stat -c %u:%a "$state")" = "$uid:700" ] || reject "state_directory_not_private"
    for entry in "$state"/* "$state"/.[!.]* "$state"/..?*; do
        if [ -e "$entry" ] || [ -L "$entry" ]; then reject "state_directory_not_empty"; fi
    done
    available=$(reported_available_blocks) || reject "cannot_read_df_available_blocks"
    case "$available" in ''|*[!0-9]*) reject "invalid_df_available_blocks" ;; esac
    printf 'df_available_kib=%s\nprofile_only_peak_kib=%s\nexplicit_reserve_kib=%s\n' "$available" "$peak_kib" "$reserve_kib"
    awk -v n="$available" -v p="$peak_kib" -v r="$reserve_kib" 'BEGIN {exit !(n>=p+r)}' ||
        reject "insufficient_reported_headroom_for_reserve"
    if [ "$mode" = live ]; then
        printf '%s\n' 'state_candidate=checks_match_at_time_of_probe'
    else
        printf '%s\n' 'state_candidate=fixture_checks_match'
    fi
    printf '%s\n' 'trial_service_health=not_verified' 'boot_mount_timing=not_observed' 'filesystem_health=not_validated' 'installation_approval=not_assessed'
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
available=$(reported_available_blocks) || reject "cannot_read_df_available_blocks"
case "$available" in ''|*[!0-9]*) reject "invalid_df_available_blocks";; esac
# This is a file-byte budget only; UBIFS free blocks may lag unlink.
headroom=$(awk -v n="$available" -v p="$peak_kib" 'BEGIN {printf "%.0f", n-p}')
printf 'df_available_kib=%s\nprofile_only_peak_kib=%s\nheadroom_before_overhead_kib=%s\n' "$available" "$peak_kib" "$headroom"
printf '%s\n' 'not_in_profile_peak=archives,metadata,reservation,urls,cache,filesystem_reclaim_delay'
printf '%s\n' 'boot_mount_timing=not_observed' 'filesystem_health=not_validated' 'installation_approval=not_assessed'
awk -v n="$available" -v p="$peak_kib" 'BEGIN {exit !(n<=p)}' && {
    printf 'storage_result=insufficient_reported_headroom_for_full_budget\n'
    exit 3
}
printf 'storage_result=inventory_only_pending_mount_timing_and_storage_validation\n'

#!/bin/sh
# Offline structural/integrity check, with no service or filesystem changes.
set -eu
LC_ALL=C
export LC_ALL
die() { printf 'snapshot_integrity=refused\nreason=%s\n' "$1" >&2; exit 1; }
usage() {
    printf '%s\n' "Usage: $0 --verify CANONICAL_SNAPSHOT_DIRECTORY" >&2
    exit 2
}
[ "$#" -eq 2 ] || usage
op=$1
case "$op" in --verify|--seal-input) ;; *) usage ;; esac
root=$2
case "$root" in /) die invalid_snapshot_path ;; /*) ;; *) die invalid_snapshot_path ;; esac
[ -d "$root" ] && [ "$(readlink -f "$root")" = "$root" ] || die missing_or_linked_snapshot
regular() {
    [ ! -L "$1" ] && [ -f "$1" ] && [ -s "$1" ] && [ "$(stat -c %h "$1")" = 1 ]
}
bounded() {
    length=$(stat -c %s "$1") || return 1
    [ "$length" -ge 1 ] && [ "$length" -le "$2" ]
}
include_file() {
    full=$root/$1
    sum=$(sha256sum <"$full") || return 1
    sum=${sum%% *}
    case "$sum" in ''|*[!0-9a-f]*) return 1 ;; esac
    [ "${#sum}" -eq 64 ] || return 1
    printf '%s %s\n' "$sum" "$1"
}

index=$root/active
regular "$index" && bounded "$index" 32 || die invalid_index
{
    IFS= read -r current && IFS= read -r previous && IFS= read -r stamp || die invalid_index
    extra=
    if IFS= read -r extra || [ -n "$extra" ]; then die invalid_index; fi
} < "$index"
case "$current" in a|b|c) ;; *) die invalid_index ;; esac
case "$previous" in a|b|c|'') ;; *) die invalid_index ;; esac
case "$stamp" in ''|*[!0-9]*) die invalid_index ;; esac
[ "$current" != "$previous" ] || die invalid_index
seal_path=$root/INTEGRITY
if [ "$op" = --verify ]; then
    regular "$seal_path" && bounded "$seal_path" 128 || die missing_or_invalid_integrity_seal
else
    [ ! -e "$seal_path" ] && [ ! -L "$seal_path" ] || die integrity_seal_already_exists
fi
for entry in "$root"/* "$root"/.[!.]* "$root"/..?*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    case "${entry##*/}" in active|INTEGRITY|"$current"|"$previous") ;; *) die unexpected_snapshot_entry ;; esac
done
# Strict allowlist: only committed slots, only their config and URL. No restore
# data is interpreted; even a perfectly sealed YAML still needs core checks.
for slot in "$current" "$previous"; do
    [ -n "$slot" ] || continue
    dir=$root/$slot
    [ -d "$dir" ] && [ ! -L "$dir" ] || die missing_or_linked_slot
    for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        case "${entry##*/}" in config.yaml|url) ;; *) die unexpected_slot_entry ;; esac
    done
    regular "$dir/config.yaml" && bounded "$dir/config.yaml" 2097152 &&
        regular "$dir/url" && bounded "$dir/url" 4096 || die missing_or_invalid_slot_file
done
records=$(
    include_file active || exit 1
    for slot in "$current" "$previous"; do
        [ -n "$slot" ] || continue
        include_file "$slot/config.yaml" && include_file "$slot/url" || exit 1
    done
) || die checksum_failed
# Retain only the aggregate digest, not individual URL/YAML fingerprints.
version=shellcrash-trial-snapshot-v1
sum=$(printf '%s\n%s\n' "$version" "$records" | sha256sum) || die checksum_failed
seal="$version ${sum%% *}"
if [ "$op" = --seal-input ]; then
    printf '%s\n' "$seal"
else
    printf '%s\n' "$seal" | cmp -s - "$seal_path" || die checksum_mismatch
    printf '%s\n' 'snapshot_integrity=matches_local_seal' 'snapshot_authenticity=not_verified' 'core_readiness=not_checked' 'restore_performed=no'
fi

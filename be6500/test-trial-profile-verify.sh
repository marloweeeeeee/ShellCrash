#!/bin/sh
set -eu
script=${1:-./trial-profile-verify.sh}
shell=${TEST_SHELL:-sh}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf '%s\n' 'stock must remain unchanged' >"$work/stock"
for mode in valid single absent unsealed same_yaml same_url same_index invalid_index             missing_previous extra_root extra_slot symlink_root symlink_slot symlink_file             hardlink_file invalid_seal symlink_seal oversized; do
    dir=$work/$mode
    mkdir -p "$dir/a"
    printf 'a\n\n100\n' >"$dir/active"
    printf 'PRIVATE_TEST_YAML_NOBODY_PRINTS=%s\n' a >"$dir/a/config.yaml"
    printf 'https://example.org/?PRIVATE_TEST_TOKEN_NOBODY_PRINTS=%s\n' a >"$dir/a/url"
    if [ "$mode" != single ]; then
        mkdir "$dir/b"
        printf 'a\nb\n100\n' >"$dir/active"
        printf 'PRIVATE_TEST_YAML_NOBODY_PRINTS=%s\n' b >"$dir/b/config.yaml"
        printf 'https://example.org/?PRIVATE_TEST_TOKEN_NOBODY_PRINTS=%s\n' b >"$dir/b/url"
    fi
    seal=$($shell "$script" --seal-input "$dir")
    printf '%s\n' "$seal" >"$dir/INTEGRITY"
    expected=checksum_mismatch
    case "$mode" in
        absent) dir=$work/no-snapshot; expected=missing_or_linked_snapshot ;;
        unsealed) rm "$dir/INTEGRITY"; expected=missing_or_invalid_integrity_seal ;;
        same_yaml) sed 's/=a/=z/' "$dir/a/config.yaml" >"$dir/edited"; mv "$dir/edited" "$dir/a/config.yaml" ;;
        same_url) sed 's/=b/=z/' "$dir/b/url" >"$dir/edited"; mv "$dir/edited" "$dir/b/url" ;;
        same_index) printf 'a\nb\n101\n' >"$dir/active" ;;
        invalid_index) printf 'a\n../stock\n100\n' >"$dir/active"; expected=invalid_index ;;
        missing_previous)
            rm "$dir/b/config.yaml" "$dir/b/url"; rmdir "$dir/b"; expected=missing_or_linked_slot ;;
        extra_root) touch "$dir/.extra"; expected=unexpected_snapshot_entry ;;
        extra_slot) touch "$dir/a/.extra"; expected=unexpected_slot_entry ;;
        symlink_root) ln -s "$dir" "$work/alias"; dir=$work/alias; expected=missing_or_linked_snapshot ;;
        symlink_slot) mv "$dir/b" "$work/second"; ln -s "$work/second" "$dir/b"; expected=missing_or_linked_slot ;;
        symlink_file) rm "$dir/a/config.yaml"; ln -s "$work/stock" "$dir/a/config.yaml"; expected=missing_or_invalid_slot_file ;;
        hardlink_file) rm "$dir/a/config.yaml"; ln "$work/stock" "$dir/a/config.yaml"; expected=missing_or_invalid_slot_file ;;
        invalid_seal) printf 'invalid\n' >"$dir/INTEGRITY" ;;
        symlink_seal) rm "$dir/INTEGRITY"; ln -s "$work/stock" "$dir/INTEGRITY"; expected=missing_or_invalid_integrity_seal ;;
        oversized) dd if=/dev/zero of="$dir/a/config.yaml" bs=2097153 count=1 2>/dev/null; expected=missing_or_invalid_slot_file ;;
    esac
    set +e
    out=$($shell "$script" --verify "$dir" 2>&1)
    status=$?
    set -e
    case "$mode" in
        valid|single)
            [ "$status" = 0 ] || { printf '%s %s\n' "$mode" "$out"; exit 1; }
            printf '%s\n' "$out" | grep -Fx 'snapshot_integrity=matches_local_seal' >/dev/null
            printf '%s\n' "$out" | grep -Fx 'core_readiness=not_checked' >/dev/null
            printf '%s\n' "$out" | grep -Fx 'restore_performed=no' >/dev/null ;;
        *)
            [ "$status" = 1 ] || { printf '%s %s\n' "$mode" "$out"; exit 1; }
            printf '%s\n' "$out" | grep -Fx "reason=$expected" >/dev/null ;;
    esac
    if printf '%s\n' "$out" | grep -F NOBODY_PRINTS >/dev/null; then exit 1; fi
    grep -Fx 'stock must remain unchanged' "$work/stock" >/dev/null
done
[ ! -e "$work/no-snapshot" ]
printf '%s\n' '18 offline snapshot checks passed'

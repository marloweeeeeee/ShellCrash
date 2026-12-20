#!/bin/sh
# BE6500 Pro persistent direct profile slots. Does not start or mount anything.
# Caller serializes lifecycle and profile operations before invoking this helper.
set -eu
umask 077
LC_ALL=C
export LC_ALL
volume=/data/userdisk
state=$volume/shellcrash-be6500/state
slots=$state/direct
live=/data/other_vol/ShellCrash/configs/direct
download=/tmp/ShellCrash/direct.lock/download
mounts=/proc/mounts
lifecycle_lock=/tmp/sc-trial.lock
selection_lock=/tmp/sc-perm-selection.lock
min_free=512
metadata_kib=32

deny() { printf 'persistent_slots=refused\nreason=%s\n' "$1" >&2; exit 1; }
usage() {
    printf '%s\n' 'Usage: permanent-slots.sh check | import SEALED_SNAPSHOT | purge | bound LIVE_DIRECT | before-write LIVE_DIRECT DOWNLOADED_YAML URL_BYTES SLOT | before-index LIVE_DIRECT' >&2
    exit 2
}
identity() { stat -c %d:%i "$1" 2>/dev/null; }
canonical() { [ "$(readlink -f "$1" 2>/dev/null)" = "$1" ]; }
directory() {
    [ -d "$1" ] && [ ! -L "$1" ] && canonical "$1" &&
        [ "$(stat -c %u:%a "$1" 2>/dev/null)" = "$uid:700" ]
}
file_size() {
    [ ! -L "$1" ] && [ -f "$1" ] &&
        [ "$(stat -c %u:%a:%h "$1" 2>/dev/null)" = "$uid:600:1" ] || return 1
    measured=$(stat -c %s "$1" 2>/dev/null) || return 1
    [ "$measured" -ge "${3:-1}" ] && [ "$measured" -le "$2" ] || return 1
    printf '%s\n' "$measured"
}
volume_guard() {
    [ -f "$verifier" ] && [ ! -L "$verifier" ] &&
        [ -f "$mount_guard" ] && [ ! -L "$mount_guard" ] &&
        /bin/sh "$mount_guard" --guard >/dev/null 2>&1
}
available() {
    df -Pk "$volume" 2>/dev/null | awk '
        END {if(NF < 6 || $4 !~ /^[0-9]+$/ || length($4)>12) exit 1; print $4}
    '
}
budget() {
    # Already-allocated slots are already debited by df. Never credit the
    # space of a candidate that we might later delete (UBIFS reclaim can lag).
    # Round each new file independently; retain extra room for metadata and
    # journal/GC work rather than assuming the nominal free space is exact.
    budget_free=$(available) || deny cannot_measure_available_space
    budget_required=$((min_free + metadata_kib + 2 * $1))
    [ "$budget_free" -ge "$budget_required" ] || deny insufficient_persistent_headroom
    printf 'available_kib=%s\nrequired_kib=%s\nprotected_payload_kib=%s\n' \
        "$budget_free" "$budget_required" "${protected_kib:-0}"
}
kib() { printf '%s\n' "$(( ($1 + 1023) / 1024 ))"; }
read_index() {
    idx=$1
    file_size "$idx" 32 >/dev/null || deny invalid_active_index
    {
        IFS= read -r current && IFS= read -r previous && IFS= read -r stamp || deny invalid_active_index
        rest=
        if IFS= read -r rest || [ -n "$rest" ]; then deny invalid_active_index; fi
    } <"$idx"
    case "$current" in a|b|c) ;; *) deny invalid_active_index ;; esac
    case "$previous" in a|b|c|'') ;; *) deny invalid_active_index ;; esac
    case "$stamp" in ''|*[!0-9]*) deny invalid_active_index ;; esac
    [ "$current" != "$previous" ] || deny invalid_active_index
}
validate_slots() {
    directory "$slots" || deny invalid_slots_directory
    [ "$(stat -c %d "$slots")" = "$(stat -c %d "$volume")" ] || deny slots_on_other_device
    read_index "$slots/active"
    protected_kib=1
    for si in a b c; do
        sd=$slots/$si
        if [ "$si" = "$current" ] || [ "$si" = "$previous" ]; then
            directory "$sd" || deny invalid_protected_slot
            yb=$(file_size "$sd/config.yaml" 2097152) || deny invalid_protected_yaml
            ub=$(file_size "$sd/url" 4096) || deny invalid_protected_url
            protected_kib=$((protected_kib + $(kib "$yb") + $(kib "$ub")))
            for f in "$sd"/* "$sd"/.[!.]* "$sd"/..?*; do
                [ -e "$f" ] || [ -L "$f" ] || continue
                case "${f##*/}" in config.yaml|url) ;; *) deny unexpected_protected_file ;; esac
            done
        elif [ -e "$sd" ] || [ -L "$sd" ]; then
            directory "$sd" || deny invalid_candidate_slot
            # A killed writer can leave an incomplete .new in the spare.
            # It cannot be a link, device, or entry outside the known schema.
            for f in "$sd"/* "$sd"/.[!.]* "$sd"/..?*; do
                [ -e "$f" ] || [ -L "$f" ] || continue
                case "${f##*/}" in
                    config.yaml|config.yaml.new) file_size "$f" 2097152 0 >/dev/null || deny invalid_candidate_file ;;
                    url|url.new) file_size "$f" 4096 0 >/dev/null || deny invalid_candidate_file ;;
                    *) deny unexpected_candidate_file ;;
                esac
            done
        fi
    done
    for f in "$slots"/* "$slots"/.[!.]* "$slots"/..?*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        case "${f##*/}" in
            a|b|c|active) ;;
            # Left by a killed index writer, not referenced by readers.
            index.[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9])
                file_size "$f" 32 0 >/dev/null || deny invalid_unpublished_index ;;
            # A same-volume snapshot can be adopted by one atomic rename;
            # its original integrity record is never used as a live index.
            INTEGRITY) file_size "$f" 128 >/dev/null || deny invalid_original_integrity_record ;;
            *) deny unexpected_slots_root_entry ;;
        esac
    done
}
bind_guard() {
    [ "$1" = "$live" ] && directory "$live" && [ "$live" -ef "$slots" ] &&
        awk -v p="$live" '
            $2==p {
                n++
                if($1!="ubi24:plugin" || $3!="ubifs") bad=1
                count=split($4,opt,",")
                for(i=1;i<=count;i++) { if(opt[i]=="rw") rw++; if(opt[i]=="ro") ro++ }
            }
            index($2,p "/")==1 {bad=1}
            END {exit !(n==1 && rw==1 && !ro && !bad)}
        ' "$mounts"
}
copy_exact() {
    cp "$1" "$2" && chmod 600 "$2" && cmp -s "$1" "$2"
}
clean_stage() {
    [ -n "${stage:-}" ] && [ -n "${stage_id:-}" ] &&
        [ "$(identity "$stage")" = "$stage_id" ] &&
        [ "$(identity "$state")" = "$state_id" ] && directory "$stage" || return 0
    for s in a b c; do
        if directory "$stage/$s"; then
            rm -f "$stage/$s/config.yaml" "$stage/$s/url"
            rmdir "$stage/$s" || :
        fi
    done
    rm -f "$stage/active" "$stage/INTEGRITY"
    rmdir "$stage" || :
}
import_slots() {
    source=$1
    case "$source" in /tmp/*|"$state/snapshot") ;; *) deny import_source_outside_reviewed_paths ;; esac
    directory "$source" || deny import_source_not_private
    [ ! -e "$slots" ] && [ ! -L "$slots" ] || deny existing_slots_never_overwritten
    awk -v p="$live" '$2==p || index($2,p "/")==1 {bad=1} END {exit bad}' "$mounts" ||
        deny cannot_import_over_live_slots
    /bin/sh "$verifier" --verify "$source" >/dev/null 2>&1 || deny import_snapshot_not_sealed
    file_size "$source/INTEGRITY" 128 >/dev/null || deny import_snapshot_not_private
    read_index "$source/active"
    protected_kib=1
    for s in "$current" "$previous"; do
        [ -n "$s" ] || continue
        directory "$source/$s" || deny import_source_not_private
        yb=$(file_size "$source/$s/config.yaml" 2097152) || deny import_source_not_private
        ub=$(file_size "$source/$s/url" 4096) || deny import_source_not_private
        protected_kib=$((protected_kib + $(kib "$yb") + $(kib "$ub")))
    done
    parent=$volume/shellcrash-be6500
    if [ ! -e "$parent" ]; then mkdir -m 700 "$parent" || deny state_create_failed; fi
    directory "$parent" || deny state_not_private
    if [ ! -e "$state" ]; then mkdir -m 700 "$state" || deny state_create_failed; fi
    directory "$state" || deny state_not_private
    state_id=$(identity "$state") || deny cannot_identify_state
    case "$source" in
        "$state/snapshot")
            # Already on this volume; renaming avoids a second profile copy.
            stage=$source
            budget 0 ;;
        *)
            budget "$((protected_kib + 1))"
            stage=$(mktemp -d "$state/.direct-import.XXXXXX") || deny cannot_stage_import
            stage_id=$(identity "$stage") || deny cannot_identify_stage
            trap clean_stage EXIT
            trap 'exit 1' INT HUP TERM
            for s in "$current" "$previous"; do
                [ -n "$s" ] || continue
                mkdir -m 700 "$stage/$s" &&
                    copy_exact "$source/$s/config.yaml" "$stage/$s/config.yaml" &&
                    copy_exact "$source/$s/url" "$stage/$s/url" || deny import_copy_failed
            done
            copy_exact "$source/active" "$stage/active" &&
                copy_exact "$source/INTEGRITY" "$stage/INTEGRITY" || deny import_copy_failed ;;
    esac
    /bin/sh "$verifier" --verify "$stage" >/dev/null 2>&1 || deny import_stage_integrity_mismatch
    id=$(identity "$stage") || deny cannot_identify_stage
    [ "${id%%:*}" = "${state_id%%:*}" ] && volume_guard &&
        [ "$(identity "$state")" = "$state_id" ] && directory "$stage" &&
        [ "$(identity "$stage")" = "$id" ] || deny import_storage_changed
    # No force, no directory nesting. BusyBox versions that cannot provide
    # this rename semantics fail closed before modifying the destination.
    sync || deny import_sync_failed
    mv -T -n "$stage" "$slots" && [ ! -e "$stage" ] &&
        [ "$(identity "$slots")" = "$id" ] || deny import_publish_failed
    # The historical seal can remain after interruption without becoming the
    # runtime authority. Normal completion removes it; only one copy exists.
    volume_guard && [ "$(identity "$slots")" = "$id" ] || deny import_storage_changed
    rm -f "$slots/INTEGRITY" && sync || deny import_cleanup_failed
    printf '%s\n' 'persistent_slots=imported'
}
purge_idle() {
    directory "$lifecycle_lock" &&
        [ ! -e "$selection_lock" ] && [ ! -L "$selection_lock" ] &&
        awk -v p="$live" -v base="${live%/configs/direct}" '
            $2==p || index($2,p "/")==1 || $2==base {bad=1}
            END {exit bad}
        ' "$mounts"
}

purge_slot_inventory() {
    # No valid active index is needed to remove our files after returning
    # to stock. This also makes an interrupted deletion retryable.
    directory "$slots" || deny unsafe_slot_purge_path
    [ "$(stat -c %d "$slots")" = "$(stat -c %d "$volume")" ] || deny slots_on_other_device
    for item in "$slots"/* "$slots"/.[!.]* "$slots"/..?*; do
        [ -e "$item" ] || [ -L "$item" ] || continue
        case "${item##*/}" in
            active|index.[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9])
                file_size "$item" 32 0 >/dev/null || deny unsafe_index_purge_path ;;
            INTEGRITY) file_size "$item" 128 0 >/dev/null || deny unsafe_seal_purge_path ;;
            a|b|c)
                directory "$item" || deny unsafe_slot_purge_path
                for member in "$item"/* "$item"/.[!.]* "$item"/..?*; do
                    [ -e "$member" ] || [ -L "$member" ] || continue
                    case "${member##*/}" in
                        config.yaml|config.yaml.new) max=2097152 ;;
                        url|url.new) max=4096 ;;
                        *) deny unknown_slot_entry_purge_refused ;;
                    esac
                    file_size "$member" "$max" 0 >/dev/null || deny unsafe_slot_file_purge_path
                done ;;
            *) deny unknown_slots_root_entry_purge_refused ;;
        esac
    done
}

purge_metadata() {
    # Only these exact names are owned by the selection and lifecycle
    # modules. Leave snapshots, caller input and unrelated entries alone.
    for item in "$state/pins.v1" "$state/pins.v1.new" "$state/groups.v1" "$state/.groups.v1.next" "$state/interrupted" \
        "$state"/.interrupt.[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9]; do
        [ -e "$item" ] || [ -L "$item" ] || continue
        case "${item##*/}" in pins.v1|pins.v1.new|groups.v1|.groups.v1.next) max=16384 ;; *) max=8 ;; esac
        file_size "$item" "$max" 0 >/dev/null || deny unsafe_state_metadata_purge_path
        if [ "$1" = delete ]; then rm -f "$item" || deny partial_purge_retry; fi
    done
}

purge_profiles() (
    dir=$state/${2:-profiles}
    if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then exit 0; fi
    directory "$dir" && [ "$(stat -c %d "$dir")" = "$(stat -c %d "$state")" ] &&
        awk -v p="$dir" '$2==p || index($2,p "/")==1 {bad=1} END{exit bad}' "$mounts" ||
        deny unsafe_profiles_directory
    for member in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        [ -e "$member" ] || [ -L "$member" ] || continue
        case "${member##*/}" in
            config.yaml|config.yaml.new|private.json|private.json.new) [ "$dir" = "$state/local9" ] || deny unexpected_file; limit=262144 ;;
            subscription.url|subscription.url.new) [ "$dir" = "$state/local9" ] || deny unexpected_file; limit=4096 ;;
            deleted) [ "$dir" = "$state/local9" ] || deny unexpected_file; limit=2 ;;
            active|active.new) limit=2 ;;
            [ab].yaml|[ab].yaml.new) limit=262144 ;;
            [ab].url|[ab].url.new) limit=4096 ;;
            *) deny unknown_profile_member ;;
        esac
        file_size "$member" "$limit" 0 >/dev/null || deny unsafe_profile_member
        if [ "$1" = delete ]; then rm -f "$member" || deny partial_purge_retry; fi
    done
    if [ "$1" = delete ]; then rmdir "$dir" || deny partial_purge_retry; fi
)

purge_slots() {
    purge_idle || deny purge_requires_lifecycle_lock_and_no_live_bind
    if [ ! -e "$state" ] && [ ! -L "$state" ]; then
        printf '%s\n' 'persistent_slots=already_purged'
        return
    fi
    directory "$volume/shellcrash-be6500" && directory "$state" || deny state_not_private
    state_id=$(identity "$state") || deny cannot_identify_state
    sid=
    if [ -e "$slots" ] || [ -L "$slots" ]; then
        sid=$(identity "$slots") || deny unsafe_slot_purge_path
        purge_slot_inventory
    fi
    purge_profiles inventory local9 || exit 1
    purge_profiles inventory || exit 1
    purge_metadata inventory
    # Preflight every managed directory and candidate entry before deletion;
    # do not replace unrelated files or cross unexpected bind mounts.
    volume_guard && purge_idle && directory "$state" && [ "$(identity "$state")" = "$state_id" ] ||
        deny purge_storage_changed
    if [ -n "$sid" ]; then
        directory "$slots" && [ "$(identity "$slots")" = "$sid" ] || deny purge_storage_changed
        for item in "$slots"/* "$slots"/.[!.]* "$slots"/..?*; do
            [ -e "$item" ] || [ -L "$item" ] || continue
            case "${item##*/}" in
                a|b|c)
                    directory "$item" &&
                        rm -f "$item/config.yaml" "$item/config.yaml.new" "$item/url" "$item/url.new" &&
                        rmdir "$item" || deny partial_purge_retry ;;
                active|INTEGRITY|index.[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9])
                    rm -f "$item" || deny partial_purge_retry ;;
                *) deny purge_storage_changed ;;
            esac
        done
        rmdir "$slots" || deny partial_purge_retry
    fi
    purge_profiles delete local9 || exit 1
    purge_profiles delete || exit 1
    purge_metadata delete
    sync || deny partial_purge_retry
    printf '%s\n' 'persistent_slots=purged'
}

main() {
    case "${1:-}" in
        check|local-init|purge) [ "$#" -eq 1 ] || usage ;;
        import|bound|before-index) [ "$#" -eq 2 ] || usage ;;
        before-write) [ "$#" -eq 5 ] || usage ;;
        *) usage ;;
    esac
    uid=$(id -u) || deny cannot_read_identity
    [ "$uid" = 0 ] && [ "$(uname -m)" = aarch64 ] || deny router_root_only
    volume_guard || deny unexpected_userdisk_mount
    case "$1" in
        import) import_slots "$2"; return ;;
        purge) purge_slots; return ;;
    esac
    directory "$volume/shellcrash-be6500" && directory "$state" || deny state_not_private
    local_dir=$state/local9
    case "$1" in
        local-init)
            if [ ! -e "$local_dir" ]; then mkdir -m 700 "$local_dir" || deny local_create; fi ;;
        bound|before-index)
            if [ "$live" -ef "$local_dir" ]; then
                slots=$local_dir
                bind_guard "$2" || deny persistent_bind_not_verified
            fi ;;
    esac
    if [ "$1" = local-init ] || [ "$slots" = "$local_dir" ]; then
        directory "$local_dir" && [ "$(stat -c %d "$local_dir")" = "$(stat -c %d "$volume")" ] ||
            deny invalid_local_dir
        if [ ! -e "$local_dir/config.yaml" ]; then
            # Only a first conversion needs the source slots.
            [ ! -L "$local_dir/config.yaml" ] || deny unsafe_local_config
            if [ -e "$local_dir/deleted" ] || [ -L "$local_dir/deleted" ]; then
                file_size "$local_dir/deleted" 2 >/dev/null &&
                    file_size "$local_dir/subscription.url" 4096 >/dev/null &&
                    file_size "$local_dir/private.json" 262144 >/dev/null || deny invalid_deleted_state
            else
                slots=$state/direct
                validate_slots
            fi
        else
            file_size "$local_dir/config.yaml" 262144 >/dev/null &&
                file_size "$local_dir/subscription.url" 4096 >/dev/null &&
                file_size "$local_dir/private.json" 262144 >/dev/null || deny invalid_local_state
        fi
        budget 1
        return
    fi
    validate_slots
    case "$1" in
        check) : ;; # No requirement to have a bind before the manager makes it.
        *) bind_guard "$2" || deny persistent_bind_not_verified ;;
    esac
    case "$1" in
        before-write)
            case "$5" in a|b|c) ;; *) deny invalid_candidate_slot ;; esac
            [ "$5" != "$current" ] && [ "$5" != "$previous" ] || deny writes_to_protected_slot_refused
            [ "$3" = "$download" ] && canonical "$3" || deny candidate_not_in_update_tmpfs
            yb=$(file_size "$3" 2097152) || deny invalid_candidate_yaml
            case "$4" in ''|*[!0-9]*|0*) deny invalid_candidate_url_size ;; esac
            [ "${#4}" -le 4 ] && [ "$4" -le 4096 ] || deny invalid_candidate_url_size
            budget "$(( $(kib "$yb") + $(kib "$4") + 1 ))" ;;
        check|before-index) budget 1 ;;
    esac
    printf '%s\n' 'persistent_slots=verified'
}
script=$(readlink -f "$0") || deny cannot_find_helper_directory
mount_guard=${script%/*}/storage-preflight.sh
verifier=${script%/*}/trial-profile-verify.sh
main "$@"

#!/bin/sh
# Requires a static Mihomo binary with independently checked provenance + SHA.
# All inputs here are synthetic; the script does not access real router data.
set -eu
[ "$#" -eq 3 ] || {
    printf '%s\n' "Usage: $0 REHEARSAL_SCRIPT TRUSTED_STATIC_AMD64_CORE CORE_SHA256" >&2
    exit 2
}
script=$(readlink -f "$1")
core=$2
sha=$3
shell=${TEST_SHELL:-sh}
verifier=${script%/*}/trial-profile-verify.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf 'synthetic-stock-must-not-change\n' >"$work/stock"
for mode in one two bad_active bad_previous asset_missing tampered missing_core wrong_core_sha broken_executable; do
    snapshot=$work/$mode
    mkdir -p "$snapshot/a"
    printf 'mode: rule\nlog-level: error\nrules:\n  - MATCH,DIRECT\n' >"$snapshot/a/config.yaml"
    printf 'https://fixture.invalid/a?DO_NOT_PRINT_SYNTHETIC_URL=1\n' >"$snapshot/a/url"
    printf 'a\n\n100\n' >"$snapshot/active"
    case "$mode" in
        two|bad_previous)
            mkdir "$snapshot/b"
            cp "$snapshot/a/config.yaml" "$snapshot/b/config.yaml"
            printf 'https://fixture.invalid/b?DO_NOT_PRINT_SYNTHETIC_URL=2\n' >"$snapshot/b/url"
            printf 'a\nb\n100\n' >"$snapshot/active" ;;
    esac
    case "$mode" in
        bad_active) printf 'DO_NOT_PRINT_SYNTHETIC_YAML: [\n' >"$snapshot/a/config.yaml" ;;
        bad_previous) printf 'DO_NOT_PRINT_SYNTHETIC_YAML: [\n' >"$snapshot/b/config.yaml" ;;
        asset_missing)
            cat >"$snapshot/a/config.yaml" <<'YAML'
mode: rule
geodata-mode: true
geox-url:
  geosite: https://fixture.invalid/unavailable-geosite.dat
rules:
  - GEOSITE,cn,DIRECT
  - MATCH,DIRECT
YAML
            ;;
    esac
    seal=$($shell "$verifier" --seal-input "$snapshot")
    printf '%s\n' "$seal" >"$snapshot/INTEGRITY"
    run_core=$core run_sha=$sha
    case "$mode" in
        tampered) printf '%s\n' 'change after sealing' >"$snapshot/a/config.yaml" ;;
        missing_core) run_core=$work/absent ;;
        wrong_core_sha) run_sha=$(printf '%064d' 1) ;;
        broken_executable)
            # The reviewed checksum alone does not verify that chroot can run
            # this candidate. Its absent interpreter must fail closed.
            run_core=$work/broken
            printf '#!/nonexistent-synthetic-interpreter\n' >"$run_core"
            chmod 700 "$run_core"
            sum=$(sha256sum <"$run_core")
            run_sha=${sum%% *} ;;
    esac
    content_sha=$(sha256sum "$snapshot/active" "$snapshot/INTEGRITY" "$snapshot/a/config.yaml" "$snapshot/a/url")
    set +e
    out=$($shell "$script" --synthetic-rehearsal "$snapshot" "$run_core" "$run_sha" 2>&1)
    status=$?
    set -e
    case "$mode" in
        one|two)
            [ "$status" = 0 ] || { printf '%s: %s\n' "$mode" "$out"; exit 1; }
            if [ "$mode" = one ]; then count=1; else count=2; fi
            printf '%s\n' "$out" | grep -Fx "profiles_checked=$count" >/dev/null
            printf '%s\n' "$out" | grep -Fx 'offline_rehearsal=passed_synthetic' >/dev/null
            printf '%s\n' "$out" | grep -Fx 'rehearsal_cleanup=complete' >/dev/null
            printf '%s\n' "$out" | grep -Fx 'restore_performed=no' >/dev/null
            printf '%s\n' "$out" | grep -Fx 'runtime_readiness=not_checked' >/dev/null ;;
        *)
            [ "$status" != 0 ] || { printf '%s unexpectedly passed\n' "$mode"; exit 1; }
            case "$mode" in
                tampered) reason=source_snapshot_refused ;;
                missing_core) reason=trusted_validator_unavailable ;;
                wrong_core_sha) reason=validator_checksum_mismatch ;;
                *) reason=offline_validator_refused ;;
            esac
            printf '%s\n' "$out" | grep -Fx "reason=$reason" >/dev/null ;;
    esac
    if printf '%s\n' "$out" | grep -F 'DO_NOT_PRINT_SYNTHETIC' >/dev/null; then exit 1; fi
    [ "$content_sha" = "$(sha256sum "$snapshot/active" "$snapshot/INTEGRITY" "$snapshot/a/config.yaml" "$snapshot/a/url")" ]
    grep -Fx 'synthetic-stock-must-not-change' "$work/stock" >/dev/null
done
set +e
out=$($shell "$script" 2>&1)
status=$?
set -e
[ "$status" = 2 ]
printf '%s\n' "$out" | grep -F 'Usage:' >/dev/null
printf '%s\n' '9 isolated rehearsal checks passed; default only shows usage'

# A disposable user namespace maps this process to UID 0, proving the entry
# point refuses root without a root process on the host.
set +e
out=$(/usr/bin/unshare -Ur $shell "$script" --synthetic-rehearsal "$work/one" "$core" "$sha" 2>&1)
status=$?
set -e
[ "$status" = 1 ]
printf '%s\n' "$out" | grep -Fx 'reason=run_as_unprivileged_dev_user' >/dev/null
printf '%s\n' 'root refusal passed'

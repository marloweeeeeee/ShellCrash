#!/bin/sh
# Local signed amd64 BusyBox exercises the same applets on the dev host only.
set -eu
[ "$#" -eq 3 ] || {
    printf '%s\n' "Usage: $0 PROBE_SCRIPT TRUSTED_AMD64_BUSYBOX TRUSTED_BINARY_SHA256" >&2
    exit 2
}
script=$(readlink -f "$1")
trusted=$2
expected=$3
shell=${TEST_SHELL:-sh}
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
export TEST_NAMESPACE_BUSYBOX=$trusted
cat >"$dir/passthrough" <<'WRAPPER'
#!/bin/sh
# Deliberately skip unshare only to test that the probe detects missing isolation.
if [ "$1" = unshare ]; then shift 2; exec "$@"; fi
exec "$TEST_NAMESPACE_BUSYBOX" "$@"
WRAPPER
chmod 700 "$dir/passthrough"
sum=$(sha256sum <"$dir/passthrough")
fake_sha=${sum%% *}

expect() {
    want=$1 pattern=$2
    shift 2
    set +e
    out=$($shell "$script" "$@" 2>&1)
    actual=$?
    set -e
    [ "$actual" = "$want" ] || { printf '%s\n' "$out"; exit 1; }
    if [ "$want" = 2 ]; then
        printf '%s\n' "$out" | grep -F "$pattern" >/dev/null
    else
        printf '%s\n' "$out" | grep -Fx "$pattern" >/dev/null
    fi
}
expect 2 Usage:
expect 1 'reason=wrong_host_architecture' --arm64 "$trusted"
expect 1 'reason=invalid_expected_digest' --dev-amd64 "$trusted" no
expect 1 'reason=verifier_checksum_mismatch' --dev-amd64 "$trusted" "$(printf '%064d' 1)"
ln -s "$trusted" "$dir/alias"
expect 1 'reason=verifier_not_canonical_executable' --dev-amd64 "$dir/alias" "$expected"
expect 1 'reason=namespace_not_separate' --dev-amd64 "$dir/passthrough" "$fake_sha"
expect 0 'namespace_preflight=passed' --dev-amd64 "$trusted" "$expected"
for line in scope=amd64_development_kernel_only mount_namespace=unchanged_not_tested \
            user_namespace=separate net_namespace=separate pid_namespace=separate \
            external_interfaces_and_routes=absent tmpfs_chroot_and_core=not_tested; do
    printf '%s\n' "$out" | grep -Fx "$line" >/dev/null
done
printf '%s\n' '7 namespace checks passed on amd64 development kernel'

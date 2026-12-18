#!/bin/sh
# Only the managed service uses this command; exec preserves procd's PID.
# GOMEMLIMIT is a Go runtime target, not an RSS cap.
: "${GOMEMLIMIT:=96MiB}"
export GOMEMLIMIT
exec /tmp/ShellCrash/CrashCore -d /data/other_vol/ShellCrash -f /tmp/ShellCrash/config.yaml

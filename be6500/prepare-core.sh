#!/bin/sh
set -e
core=/data/other_vol/ShellCrash/CrashCore.raw
archive=/data/other_vol/ShellCrash/mihomo.xz
[ -s "$core" ] && exit 0
[ -s "$archive" ] || exit 1
umask 077
mkdir -p /tmp/sc-maint
xz -dc "$archive" > /tmp/sc-maint/core.new
chmod 755 /tmp/sc-maint/core.new
mv /tmp/sc-maint/core.new /tmp/sc-maint/CrashCore.raw
mount -o bind /tmp/sc-maint/CrashCore.raw "$core"

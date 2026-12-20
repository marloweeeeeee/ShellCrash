#!/bin/sh
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed -e '$d' -e "s|/proc/self/mountinfo|$work/mountinfo|g" permanent.sh >"$work/lib"
. "$work/lib"
live=$work/other_vol/ShellCrash
home=$work/manager
mkdir -p "$live" "$home"
cat >"$work/mountinfo" <<END
17 1 0:17 / /tmp rw - tmpfs tmpfs rw
49 1 0:28 / $work/other_vol rw - ubifs ubi28_0 rw
END
no_foreign_below_live
printf 'original\n' >"$live/CrashCore.raw"
prepare_stock_core
: >"$live/CrashCore.raw"
if prepare_stock_core; then exit 1; fi
printf 'compressed\n' >"$live/mihomo.xz"
export live
cat >"$home/prepare-core.sh" <<'END'
printf 'decoded\n' >"$live/CrashCore.raw"
chmod 755 "$live/CrashCore.raw"
END
prepare_stock_core
grep -qx decoded "$live/CrashCore.raw"
echo 'exit 1' >"$home/prepare-core.sh"
prepare_stock_core
core_record="50 49 0:17 /sc-maint/CrashCore.raw $live/CrashCore.raw rw - tmpfs tmpfs rw"
echo "$core_record" >>"$work/mountinfo"
no_foreign_below_live
cat >>"$work/mountinfo" <<END
51 49 0:31 /app $live rw - tmpfs sc-trial rw
52 51 0:27 /state/local9 $live/configs/direct rw - ubifs ubi24:plugin rw
END
no_foreign_below_live
cp "$work/mountinfo" "$work/valid"
for change in 's/50 49/50 51/' 's/50 49 0:17/50 49 0:32/' 's/sc-maint/foreign/'; do
    sed "$change" "$work/valid" >"$work/mountinfo"
    if no_foreign_below_live; then exit 1; fi
done
cp "$work/valid" "$work/mountinfo"
echo "$core_record" >>"$work/mountinfo"
if no_foreign_below_live; then exit 1; fi
echo "compressed core tests passed"

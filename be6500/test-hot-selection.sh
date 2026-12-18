#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/libs" "$tmp/configs"
cp panel-v2/nodes.lua panel-v2/web_save.sh panel-v2/web_restore.sh "$tmp/libs"
cd "$tmp"
CRASHDIR=$PWD db_port=9999 secret=synthetic
. ./libs/web_save.sh
. ./libs/web_restore.sh
curl() {
    IFS= read -r auth
    [ "$auth" = 'Authorization: Bearer synthetic' ] || return 1
    for arg do last=$arg; done
    case "$last" in
        */proxies) cat current ;;
        */proxies/A%20%26%20B) printf '%s\n' "$@" >>requests ;;
        *) return 1 ;;
    esac
}
cat >current <<'JSON'
{"proxies":{"A & B":{"type":"Selector","all":["x","y, z"],"now":"y, z"},"same":{"type":"Selector","all":["a"],"now":"a"},"hidden":{"hidden":true,"type":"Selector","all":["a"],"now":"a"}}}
JSON
web_save
if grep -q hidden configs/web_save; then exit 1; fi
ino=$(stat -c %i configs/web_save)
web_save
[ "$(stat -c %i configs/web_save)" = "$ino" ]
web_restore
[ ! -f requests ]
sed -i 's/"now":"y, z"/"now":"x"/' current
web_restore
grep -Fx '{"name":"y, z"}' requests
rm requests
sed -i 's/"x","y, z"/"x"/' current
web_restore
[ ! -f requests ]
echo bad >current
if web_save 2>/dev/null; then exit 1; fi
[ "$(stat -c %i configs/web_save)" = "$ino" ]
echo 'hot selection OK'

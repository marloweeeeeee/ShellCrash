#!/bin/sh
# Start in the foreground only. SSH disconnection closes this session.
set -eu
cd "$(dirname "$0")"
[ -s configs/ShellCrash.cfg ] && [ -x web/cgi-bin/profile ] || { echo "请先完成试装"; exit 1; }
command -v uhttpd >/dev/null || { echo "缺少 uhttpd"; exit 1; }
echo 'http://127.0.0.1:9998/   Ctrl+C 关闭'
exec uhttpd -f -p 127.0.0.1:9998 -h "$PWD/web" -c /dev/null -x /cgi-bin -t 420 -T 420

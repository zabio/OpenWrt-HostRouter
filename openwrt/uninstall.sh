#!/bin/sh
set -eu
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || exit 1
command -v cmp >/dev/null || { echo "Install cmp or inspect the three files manually." >&2; exit 1; }
cmp -s host-uplink /usr/sbin/host-uplink && cmp -s host-uplink.init /etc/init.d/host-uplink &&
    [ "$(readlink /www/host-uplink.txt)" = /tmp/host-uplink/state ] || {
        echo "Files differ from this release. Review them manually." >&2; exit 1;
    }
/etc/init.d/host-uplink stop
/etc/init.d/host-uplink disable
rm -f /www/host-uplink.txt /usr/sbin/host-uplink /etc/init.d/host-uplink /tmp/host-uplink/state
echo "Status service removed. Guest network and proxy settings were left in place."

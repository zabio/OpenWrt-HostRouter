#!/bin/sh
# Installs only the status service, without editing UCI, firewall or Open-Box.
set -eu
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo "Run from the guest console as root." >&2; exit 1; }
[ -d /www ] && [ -x /sbin/procd ] && [ -x /etc/rc.common ] || { echo "OpenWrt with procd and uhttpd required." >&2; exit 1; }
[ "$(uci -q get network.uplink.device)" = eth2 ] && [ "$(uci -q get network.uplink.proto)" = dhcp ] || {
    echo "Configure network.uplink on eth2 with DHCP before installing." >&2; exit 1;
}
[ "$(uci -q get network.wan.defaultroute)" = 0 ] || {
    echo "Disable the default route on the NAT interface first." >&2; exit 1;
}
for tool in wget ip ifup; do command -v "$tool" >/dev/null || exit 1; done
for src in host-uplink host-uplink.init; do [ -f "$src" ] && sh -n "$src" || exit 1; done
for path in /usr/sbin/host-uplink /etc/init.d/host-uplink /www/host-uplink.txt; do
    if [ -e "$path" ] || [ -L "$path" ]; then
        echo "Existing file: $path. Check it, then uninstall before reinstalling." >&2
        exit 1
    fi
done
umask 022
trap 'if [ -x /etc/init.d/host-uplink ]; then /etc/init.d/host-uplink stop || :; /etc/init.d/host-uplink disable || :; fi; rm -f /www/host-uplink.txt /etc/init.d/host-uplink /usr/sbin/host-uplink' EXIT
cp host-uplink /usr/sbin/host-uplink
cp host-uplink.init /etc/init.d/host-uplink
chmod 0755 /usr/sbin/host-uplink /etc/init.d/host-uplink
ln -s /tmp/host-uplink/state /www/host-uplink.txt
/etc/init.d/host-uplink enable
/etc/init.d/host-uplink start
trap - EXIT
echo 'Installed. Check /tmp/host-uplink/state and verify that HTTP is restricted to the host-only LAN.'

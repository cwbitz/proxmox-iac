#!/bin/sh
# Device-side dead-man switch for a PVE host network change.
#
# Usage: host-network-guard <seconds>
#
# Restores /root/interfaces.pre-host-network and reloads unless
# /root/host-network-keep exists when the timer expires, so a wrong
# /etc/network/interfaces heals itself without console access.
set -u

delay="${1:-600}"
backup="/root/interfaces.pre-host-network"

sleep "$delay"

if [ -f /root/host-network-keep ]; then
    rm -f /root/host-network-keep /usr/local/sbin/host-network-guard
    exit 0
fi

if [ -f "$backup" ]; then
    cp "$backup" /etc/network/interfaces
    ifreload -a >/dev/null 2>&1
    logger -t host-network-guard "restored the previous interfaces file after $delay s"
else
    logger -t host-network-guard "no backup; nothing to restore"
fi

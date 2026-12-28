#!/usr/bin/env bash

set -euo pipefail
if [[ -n "$QBT_USER" ]]; then
    QBT_UID="$(id -u "$QBT_USER" 2>/dev/null || echo 0)"
fi

log() {
    echo "[pia-disconnect] $*"
}

[ ! -f /run/pia/dns ] || ip route del "$(cat /run/pia/dns)/32" dev "$INTERFACE" 2>/dev/null || true
ip route flush table "$TABLE" 2>/dev/null || true
if [[ -n "$QBT_USER" ]]; then
    ip rule del uidrange "$QBT_UID-$QBT_UID" to 127.0.0.0/8 table main priority 50 2>/dev/null || true
    ip rule del uidrange "$QBT_UID-$QBT_UID" table "$TABLE" priority 100 2>/dev/null || true
    ip -6 rule del uidrange "$QBT_UID-$QBT_UID" to ::1/128 table main priority 50 2>/dev/null || true
    ip -6 rule del uidrange "$QBT_UID-$QBT_UID" unreachable priority 100 2>/dev/null || true
fi
ip link del dev "$INTERFACE" 2>/dev/null || true
log "Interface $INTERFACE removed"

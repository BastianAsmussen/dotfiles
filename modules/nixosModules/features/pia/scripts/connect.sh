#!/usr/bin/env bash

set -euo pipefail

PIA_USER="$(cat "$PIA_USERNAME_FILE")"
PIA_PASS="$(cat "$PIA_PASSWORD_FILE")"
if [[ -n "$QBT_USER" ]]; then
    QBT_UID="$(id -u "$QBT_USER")"
fi

log() {
    echo "[pia-connect] $*"
}

if [[ -n "$QBT_USER" ]]; then
    ip rule del uidrange "$QBT_UID-$QBT_UID" to 127.0.0.0/8 table main priority 50 2>/dev/null || true
    ip rule del uidrange "$QBT_UID-$QBT_UID" table "$TABLE" priority 100 2>/dev/null || true
fi
ip route flush table "$TABLE" 2>/dev/null || true
if [[ -n "$QBT_USER" ]]; then
    ip -6 rule del uidrange "$QBT_UID-$QBT_UID" to ::1/128 table main priority 50 2>/dev/null || true
    ip -6 rule del uidrange "$QBT_UID-$QBT_UID" unreachable priority 100 2>/dev/null || true
fi

log "Acquiring PIA token..."
TOKEN="$(curl -s --max-time 30 --retry 5 --retry-delay 2 \
    -X POST "https://www.privateinternetaccess.com/api/client/v2/token" \
    --data-urlencode "username=$PIA_USER" \
    --data-urlencode "password=$PIA_PASS" |
    jq -r '.token')"
[ -n "$TOKEN" ] && [ "$TOKEN" != "null" ] || {
    echo "Failed to acquire PIA token" >&2; exit 1
}

log "Fetching server list..."
SERVERS="$(curl -s --max-time 30 --retry 5 --retry-delay 2 \
    "https://serverlist.piaservers.net/vpninfo/servers/v6" | head -1)"
read -r WG_HOSTNAME WG_IP <<< \
    "$(printf '%s' "$SERVERS" | jq -r ".regions[] | select(.id == \"$REGION\") | [.servers.wg[0].cn, .servers.wg[0].ip] | @tsv")"
[ -n "$WG_HOSTNAME" ] && [ "$WG_HOSTNAME" != "null" ] || {
    echo "Region '$REGION' not found in server list" >&2; exit 1
}
log "Server: $WG_HOSTNAME ($WG_IP)"

PRIVKEY="$(wg genkey)"
PUBKEY="$(printf '%s' "$PRIVKEY" | wg pubkey)"

log "Registering WireGuard key with PIA..."
WG_INFO="$(curl -sG --max-time 30 \
    --connect-to "$WG_HOSTNAME::$WG_IP:" \
    --cacert "$CA_CERT" \
    "https://$WG_HOSTNAME:1337/addKey" \
    --data-urlencode "pt=$TOKEN" \
    --data-urlencode "pubkey=$PUBKEY")"
[ "$(printf '%s' "$WG_INFO" | jq -r '.status')" = "OK" ] || {
    echo "addKey failed: $WG_INFO" >&2; exit 1
}

read -r PEER_IP SERVER_KEY SERVER_PORT VPN_GW VPN_DNS <<< \
    "$(printf '%s' "$WG_INFO" | jq -r '[.peer_ip, .server_key, .server_port, .server_vip, (.dns_servers[0] // "")] | @tsv')"
[ -n "$VPN_DNS" ] || {
    echo "PIA returned no DNS server" >&2; exit 1
}
log "Peer IP: $PEER_IP, Gateway: $VPN_GW"

ip link del dev "$INTERFACE" 2>/dev/null || true
ip link add dev "$INTERFACE" type wireguard
ip link set "$INTERFACE" mtu 1420
wg set "$INTERFACE" \
    private-key <(printf '%s' "$PRIVKEY") \
    fwmark "$TABLE" \
    peer "$SERVER_KEY" \
    endpoint "$WG_IP:$SERVER_PORT" \
    allowed-ips "0.0.0.0/0" \
    persistent-keepalive 25
ip addr add "$PEER_IP/32" dev "$INTERFACE"
ip link set up dev "$INTERFACE"
ip route add "$VPN_GW" dev "$INTERFACE"
log "Interface $INTERFACE up"

ip route add "$VPN_DNS/32" dev "$INTERFACE"
printf '%s' "$VPN_DNS" >"$STATE_DIR/dns"
printf 'nameserver %s\n' "$VPN_DNS" >"$STATE_DIR/resolv.conf"
log "DNS via PIA: $VPN_DNS"

if [[ -n "$QBT_USER" ]]; then
    ip rule add uidrange "$QBT_UID-$QBT_UID" to 127.0.0.0/8 table main priority 50
    ip rule add uidrange "$QBT_UID-$QBT_UID" table "$TABLE" priority 100
fi
ip route add default dev "$INTERFACE" table "$TABLE"
if [[ -n "$QBT_USER" ]]; then
    ip -6 rule add uidrange "$QBT_UID-$QBT_UID" to ::1/128 table main priority 50
    ip -6 rule add uidrange "$QBT_UID-$QBT_UID" unreachable priority 100
    log "Kill switch active (UID $QBT_UID via $INTERFACE)"
fi

if [[ -n "$QBT_USER" ]]; then
    # Try the validated hostname before an insecure VPN_GW fallback.
    pf_api() {
        local path="$1"
        shift
        curl -sG --max-time 30 --interface "$INTERFACE" \
            --connect-to "$WG_HOSTNAME::$VPN_GW:" --cacert "$CA_CERT" \
            "https://$WG_HOSTNAME:19999/$path" "$@" 2>/dev/null ||
            curl -sG --max-time 30 --interface "$INTERFACE" --insecure \
                "https://$VPN_GW:19999/$path" "$@"
    }

    log "Requesting port forwarding signature..."
    PF_RESPONSE="$(pf_api getSignature --data-urlencode "token=$TOKEN")"
    [ "$(printf '%s' "$PF_RESPONSE" | jq -r '.status')" = "OK" ] || {
        echo "getSignature failed: $PF_RESPONSE" >&2; exit 1
    }

    read -r PF_PAYLOAD PF_SIGNATURE PF_PORT <<< \
        "$(printf '%s' "$PF_RESPONSE" | jq -r '[.payload, .signature, (.payload | @base64d | fromjson | .port | tostring)] | @tsv')"

    printf '%s' "$PF_PAYLOAD" >"$STATE_DIR/payload"
    printf '%s' "$PF_SIGNATURE" >"$STATE_DIR/signature"
    printf '%s' "$VPN_GW" >"$STATE_DIR/gateway"
    printf '%s' "$WG_HOSTNAME" >"$STATE_DIR/hostname"
    printf '%s' "$PF_PORT" >"$STATE_DIR/port"

    BIND_RESPONSE="$(pf_api bindPort --data-urlencode "payload=$PF_PAYLOAD" --data-urlencode "signature=$PF_SIGNATURE")"
    [ "$(printf '%s' "$BIND_RESPONSE" | jq -r '.status')" = "OK" ] || {
        echo "bindPort failed: $BIND_RESPONSE" >&2; exit 1
    }

    log "VPN active. Port forwarding on port $PF_PORT."
fi

#!/usr/bin/env bash

set -euo pipefail

PF_PAYLOAD="$(cat "$STATE_DIR/payload")"
PF_SIGNATURE="$(cat "$STATE_DIR/signature")"
VPN_GW="$(cat "$STATE_DIR/gateway")"
PORT="$(cat "$STATE_DIR/port")"

RESPONSE="$(curl -sG --max-time 30 \
    --interface "$INTERFACE" \
    --insecure \
    "https://$VPN_GW:19999/bindPort" \
    --data-urlencode "payload=$PF_PAYLOAD" \
    --data-urlencode "signature=$PF_SIGNATURE")"
STATUS="$(printf '%s' "$RESPONSE" | jq -r '.status')"
[ "$STATUS" = "OK" ] || {
    echo "bindPort failed: $RESPONSE" >&2; exit 1
}
echo "[pia-port-forward] Port $PORT lease renewed"

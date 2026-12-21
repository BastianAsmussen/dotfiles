#!/usr/bin/env bash

set -euo pipefail

PORT="$(cat "$STATE_DIR/port")"
QBT_PASS="$(cat "$QBT_PASSWORD_FILE")"
COOKIE_JAR="$(mktemp -t pia-sync-cookies.XXXXXX)"
trap 'rm -f "$COOKIE_JAR"' EXIT

login() {
    curl -sS -o /dev/null -w "%{http_code}" \
        -c "$COOKIE_JAR" \
        -H "Referer: $BASE_URL" \
        --data-urlencode "username=$QBT_USERNAME" \
        --data-urlencode "password=$QBT_PASS" \
        "$BASE_URL/api/v2/auth/login"
}

for attempt in {1..60}; do
    status="$(login 2>/dev/null || true)"
    case "$status" in
        200 | 204) break ;;
    esac
    if [ "$attempt" -eq 60 ]; then
        echo "qBittorrent WebUI authentication failed (HTTP $status)" >&2
        exit 1
    fi
    sleep 1
done

STATUS="$(curl -sS -o /dev/null -w "%{http_code}" -X POST \
    -b "$COOKIE_JAR" \
    -H "Referer: $BASE_URL" \
    --data-urlencode "json={\"listen_port\": $PORT}" \
    "$BASE_URL/api/v2/app/setPreferences")"
case "$STATUS" in
    200) echo "[pia-sync-port] Set qBittorrent listen port to $PORT" ;;
    *)
        echo "Failed to set listen port (HTTP $STATUS)" >&2; exit 1
        ;;
esac

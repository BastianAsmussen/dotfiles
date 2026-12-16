#!/usr/bin/env bash
# usage: jev-choose "<state>" "<question>" value=description [value=description ...]
# Prints "<value> <confidence>", or "unsure" on low confidence or any failure.
# Key: $JEV_API_KEY, else the file named by $JEV_API_KEY_FILE.
# $JEV_JQ_DIR holds request.jq and answer.jq; defaults to this script's directory.

set -euo pipefail

if (($# < 3)); then
  echo 'usage: jev-choose "<state>" "<question>" value=description ...' >&2
  exit 2
fi

: "${JEV_URL:=https://api.cheaperinference.com/v1/decisions}"
: "${JEV_MODEL:=jev-1.14.0}"
: "${JEV_MIN_CONF:=0.7}"
: "${JEV_JQ_DIR:=$(dirname "$0")}"

_choose() {
  local state=$1 question=$2 key=${JEV_API_KEY:-}
  shift 2

  if [[ -z $key && -r ${JEV_API_KEY_FILE:-} ]]; then
    key=$(<"$JEV_API_KEY_FILE")
  fi
  [[ -n $key ]] || return 1

  jq -n -f "$JEV_JQ_DIR/request.jq" \
    --arg model "$JEV_MODEL" --arg state "${state:0:4000}" --arg question "$question" \
    --args "$@" |
    curl -sS --fail -m 5 "$JEV_URL" \
      -H @<(printf 'Authorization: Bearer %s' "$key") \
      -H 'Content-Type: application/json' --data-binary @- |
    jq -er -f "$JEV_JQ_DIR/answer.jq" --argjson min "$JEV_MIN_CONF"
}

_choose "$@" 2>/dev/null || echo unsure

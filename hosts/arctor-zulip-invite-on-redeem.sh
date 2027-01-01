#!/usr/bin/env bash
#
# zulip-invite-on-redeem -- the guildhall --on-redeem-cmd hook
# (inferguild #573).
#
# The hall execs this directly (no shell), past the grant's commit,
# as:
#
#     zulip-invite-on-redeem --member NAME --email EMAIL --code CODE
#
# It sends a Zulip invitation to EMAIL. The hall runs it best-effort,
# exactly once per redeem: a non-zero exit is logged and never fails
# the redeem (the membership is already committed). Any retries a
# deployment wants belong here, not in the hall.
#
# NixOS wraps this with curl + jq on PATH. Config defaults are baked
# in below (overridable by env); the API key is read at runtime from
# the agenix secret at ZULIP_KEY_FILE.
set -euo pipefail

ZULIP_SITE="${ZULIP_SITE:-https://zulip.inferguild.org}"
ZULIP_EMAIL="${ZULIP_EMAIL:-chrism@inferguild.org}"
ZULIP_KEY_FILE="${ZULIP_KEY_FILE:-/run/agenix/zulip-guildhall-api-key}"

member=""
code=""
invitee=""
while [ $# -gt 0 ]; do
  case "$1" in
    --member) member="${2:?--member needs a value}"; shift 2 ;;
    --email) invitee="${2:?--email needs a value}"; shift 2 ;;
    --code) code="${2:?--code needs a value}"; shift 2 ;;
    *) echo "zulip-invite-on-redeem: unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [ -z "$invitee" ]; then
  echo "no --email given; nothing to invite" >&2
  exit 2
fi
if [ ! -r "$ZULIP_KEY_FILE" ]; then
  echo "cannot read the Zulip API key file: $ZULIP_KEY_FILE" >&2
  exit 1
fi
api_key="$(cat "$ZULIP_KEY_FILE")"

# stream_ids=[] + include_realm_default_subscriptions=true: the new
# member lands in the realm's default channels. invite_as defaults to
# Member (400); the invite link expires on the server's default.
if ! resp="$(curl -sS --max-time 30 -X POST "$ZULIP_SITE/api/v1/invites" \
  -u "$ZULIP_EMAIL:$api_key" \
  --data-urlencode "invitee_emails=$invitee" \
  --data-urlencode "stream_ids=[]" \
  --data-urlencode "include_realm_default_subscriptions=true")"; then
  echo "could not reach Zulip at $ZULIP_SITE" >&2
  exit 1
fi

result="$(printf '%s' "$resp" | jq -r '.result')"
case "$result" in
  success)
    echo "invited $invitee to $ZULIP_SITE (member=$member code=$code)"
    ;;
  error)
    # "Already has an account." means the person is already in Zulip
    # -- the outcome we wanted, so this is success, not failure.
    if printf '%s' "$resp" |
      jq -e --arg e "$invitee" \
        '(.errors // []) | any(.[0] == $e and (.[1] // "" | test("Already has an account")))' \
        >/dev/null 2>&1; then
      echo "$invitee already has a Zulip account -- nothing to send (member=$member)"
      exit 0
    fi
    echo "Zulip invite failed for $invitee: $(printf '%s' "$resp" | jq -r '.code + ": " + .msg')" >&2
    exit 1
    ;;
  *)
    echo "unexpected Zulip response: $resp" >&2
    exit 1
    ;;
esac
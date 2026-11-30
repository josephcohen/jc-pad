#!/bin/bash
# The feedback queue, for working it from the command line (see selfdrive/PLAYBOOK.md).
# Talks to five token-gated database functions and the feedback-media server function, which
# hands out a ten-minute link to an item's screen recording. The token can do nothing else.
#
#   queue.sh list                                   actionable items as JSON (with their tasks)
#   queue.sh count                                  how many there are
#   queue.sh status <feedback-id> <status> [note]   new|planned|in_progress|needs_input|done|wont_do
#   queue.sh task <feedback-id> <title> [status]    add a task (todo|doing|done|skipped); prints its id
#   queue.sh task-status <task-id> <status> [commit] [detail]
#   queue.sh media <feedback-id> <out.mp4>          download the item's screen recording (has_media)
set -euo pipefail

ENV_FILE="${JCPAD_RUNNER_ENV:-$HOME/.config/jcpad/runner.env}"
if [ -f "$ENV_FILE" ]; then
  # A local file sets SUPABASE_URL, SUPABASE_KEY and RUNNER_TOKEN.
  # shellcheck disable=SC1090
  . "$ENV_FILE"
else
  # In the cloud: the environment may be shared with other projects, so JC Pad reads only
  # JCPAD_-prefixed names and never the generic SUPABASE_URL / RUNNER_TOKEN. The URL and the
  # publishable key are public (they ship in the app); the owner fills in the defaults below
  # once the project exists (supabase/README.md).
  SUPABASE_URL="${JCPAD_SUPABASE_URL:-https://REPLACE_WITH_REF.supabase.co}"
  SUPABASE_KEY="${JCPAD_SUPABASE_KEY:-REPLACE_WITH_PUBLISHABLE_KEY}"
  RUNNER_TOKEN="${JCPAD_RUNNER_TOKEN:-}"
  [ -n "$RUNNER_TOKEN" ] || { echo "No $ENV_FILE and no JCPAD_RUNNER_TOKEN in the environment (see selfdrive/PLAYBOOK.md, Setup)" >&2; exit 2; }
fi
: "${SUPABASE_URL:?}" "${SUPABASE_KEY:?}" "${RUNNER_TOKEN:?}"
case "$SUPABASE_URL$SUPABASE_KEY" in
  *REPLACE_WITH_*) echo "queue: set JCPAD_SUPABASE_URL and JCPAD_SUPABASE_KEY, or fill in the defaults in $0 (supabase/README.md)" >&2; exit 2 ;;
esac
SUPABASE_URL="${SUPABASE_URL%/}"

rpc() { # rpc <function> <json-body>
  local out code
  out=$(curl -sS -w '\n%{http_code}' -X POST "$SUPABASE_URL/rest/v1/rpc/$1" \
    -H "apikey: $SUPABASE_KEY" -H 'Content-Type: application/json' --data "$2")
  code=${out##*$'\n'}
  out=${out%$'\n'*}
  if [ "$code" -ge 300 ]; then echo "queue: $1 failed ($code): $out" >&2; return 1; fi
  printf '%s\n' "$out"
}

json() { python3 -c 'import json,sys; print(json.dumps(dict(zip(sys.argv[1::2], [None if v == "" else v for v in sys.argv[2::2]]))))' "$@"; }

case "${1:-}" in
  list) rpc runner_queue "$(json p_token "$RUNNER_TOKEN")" ;;
  count) out=$(rpc runner_queue "$(json p_token "$RUNNER_TOKEN")") && python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])))' "$out" ;;
  status) rpc runner_update_feedback "$(json p_token "$RUNNER_TOKEN" p_id "${2:?id}" p_status "${3:?status}" p_resolution "${4:-}")" >/dev/null ;;
  task) rpc runner_add_task "$(json p_token "$RUNNER_TOKEN" p_feedback "${2:?id}" p_title "${3:?title}" p_status "${4:-todo}")" | tr -d '"' ;;
  task-status) rpc runner_update_task "$(json p_token "$RUNNER_TOKEN" p_id "${2:?id}" p_status "${3:?status}" p_commit "${4:-}" p_detail "${5:-}")" >/dev/null ;;
  media)
    link=$(curl -sS -X POST "$SUPABASE_URL/functions/v1/feedback-media" -H "apikey: $SUPABASE_KEY" \
      -H 'Content-Type: application/json' --data "$(json token "$RUNNER_TOKEN" id "${2:?id}")")
    url=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d.get("url") or ""); sys.exit(0 if d.get("url") else print("queue: media: " + d.get("message", sys.argv[1]), file=sys.stderr) or 1)' "$link")
    mkdir -p "$(dirname "${3:?out file}")"
    curl -sS --fail -o "$3" "$url" ;;
  *) sed -n '2,12p' "$0" >&2; exit 2 ;;
esac

#!/usr/bin/env bash
# Selfdrive queue CLI for ec-pad.
# The agent's sole interface to the feedback queue: six verbs, one project-scoped runner token.
set -euo pipefail

BACKEND="hub"
API_BASE="${SELFDRIVE_API_BASE:-http://im-hq-tv-1:7420}"
SUPABASE_ANON_KEY="${SELFDRIVE_SUPABASE_ANON_KEY:-YOUR_SUPABASE_ANON_KEY}"
TOKEN_VAR="EC_PAD_RUNNER_TOKEN"
TOKEN="${!TOKEN_VAR:-}"

if [ -z "$TOKEN" ]; then
  echo "error: set $TOKEN_VAR in the environment (project-specific runner token)" >&2
  exit 1
fi

cmd="${1:-}"
shift || true

py_json() {
  python3 -c 'import json, sys; print(json.dumps(dict(zip(sys.argv[1::2], sys.argv[2::2]))))' "$@"
}

hub_post() {
  local endpoint="$1"
  local body="$2"
  curl -fsS -X POST "${API_BASE%/}${endpoint}" \
    -H "Authorization: Bearer ${TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$body"
}

supa_rpc() {
  local fn="$1"
  local body="$2"
  curl -fsS -X POST "${API_BASE%/}/rest/v1/rpc/${fn}" \
    -H "apikey: ${SUPABASE_ANON_KEY}" \
    -H "Authorization: Bearer ${SUPABASE_ANON_KEY}" \
    -H "Content-Type: application/json" \
    -d "$body"
}

case "$cmd" in
  count)
    if [ "$BACKEND" = "hub" ]; then
      curl -fsS "${API_BASE%/}/v1/runner/queue" -H "Authorization: Bearer ${TOKEN}" \
        | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])'
    else
      supa_rpc "runner_queue" "$(py_json p_token "$TOKEN")" \
        | python3 -c 'import json,sys; d=json.load(sys.stdin); print(len(d) if isinstance(d,list) else 0)'
    fi
    ;;

  list)
    if [ "$BACKEND" = "hub" ]; then
      curl -fsS "${API_BASE%/}/v1/runner/queue" -H "Authorization: Bearer ${TOKEN}" \
        | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["items"], indent=2))'
    else
      supa_rpc "runner_queue" "$(py_json p_token "$TOKEN")" \
        | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin), indent=2))'
    fi
    ;;

  status)
    fid="${1:?usage: queue.sh status <feedback-id> <status> [note]}"
    st="${2:?usage: queue.sh status <feedback-id> <status> [note]}"
    note="${3-}"
    if [ "$BACKEND" = "hub" ]; then
      if [ "$#" -ge 3 ]; then
        body="$(py_json feedback_id "$fid" status "$st" resolution "$note")"
      else
        body="$(py_json feedback_id "$fid" status "$st")"
      fi
      hub_post "/v1/runner/feedback/status" "$body"
    else
      supa_rpc "runner_update_feedback" "$(py_json p_token "$TOKEN" p_feedback_id "$fid" p_status "$st" p_resolution "$note")"
    fi
    ;;

  task)
    fid="${1:?usage: queue.sh task <feedback-id> <title> [status]}"
    title="${2:?usage: queue.sh task <feedback-id> <title> [status]}"
    tst="${3:-todo}"
    if [ "$BACKEND" = "hub" ]; then
      hub_post "/v1/runner/tasks" "$(py_json feedback_id "$fid" title "$title" status "$tst")"
    else
      supa_rpc "runner_add_task" "$(py_json p_token "$TOKEN" p_feedback_id "$fid" p_title "$title" p_status "$tst")"
    fi
    ;;

  task-status)
    tid="${1:?usage: queue.sh task-status <task-id> <status> [commit] [detail]}"
    tst="${2:?usage: queue.sh task-status <task-id> <status> [commit] [detail]}"
    cref="${3-}"
    detail="${4-}"
    if [ "$BACKEND" = "hub" ]; then
      body="$(python3 -c '
import json, sys
d = {"task_id": sys.argv[1], "status": sys.argv[2]}
if len(sys.argv) > 3 and sys.argv[3] != "": d["commit_ref"] = sys.argv[3]
if len(sys.argv) > 4 and sys.argv[4] != "": d["detail"] = sys.argv[4]
print(json.dumps(d))
' "$tid" "$tst" "$cref" "$detail")"
      hub_post "/v1/runner/tasks/status" "$body"
    else
      supa_rpc "runner_update_task" "$(py_json p_token "$TOKEN" p_task_id "$tid" p_status "$tst" p_commit_ref "$cref" p_detail "$detail")"
    fi
    ;;

  media)
    fid="${1:?usage: queue.sh media <feedback-id> <out.mp4>}"
    out="${2:?usage: queue.sh media <feedback-id> <out.mp4>}"
    if [ "$BACKEND" = "hub" ]; then
      signed_url="$(hub_post "/v1/runner/media-url" "$(py_json feedback_id "$fid")" \
        | python3 -c 'import json,sys; print(json.load(sys.stdin)["url"])')"
    else
      signed_url="$(curl -fsS -X POST "${API_BASE%/}/functions/v1/selfdrive-media" \
        -H "apikey: ${SUPABASE_ANON_KEY}" \
        -H "Authorization: Bearer ${SUPABASE_ANON_KEY}" \
        -H "Content-Type: application/json" \
        -d "$(py_json token "$TOKEN" feedback_id "$fid")" \
        | python3 -c 'import json,sys; print(json.load(sys.stdin)["url"])')"
    fi
    mkdir -p "$(dirname "$out")"
    curl -fsSL "$signed_url" -o "$out"
    echo "downloaded $out"
    ;;

  *)
    cat >&2 <<'USAGE'
usage:
  queue.sh count
  queue.sh list
  queue.sh status <feedback-id> <status> [note]
  queue.sh task <feedback-id> <title> [status]
  queue.sh task-status <task-id> <status> [commit] [detail]
  queue.sh media <feedback-id> <out.mp4>
USAGE
    exit 2
    ;;
esac

#!/bin/bash
# Data retention guard for unattended shipping: refuse to ship a migration that removes
# data. Compares migrations against a base commit and fails if a new or changed one
# drops or empties anything, or drops a policy on a table that holds the owner's data.
# A human can still apply such a migration from their own machine.
#
#   migration-guard.sh <base-commit>
set -euo pipefail
cd "$(dirname "$0")/.."
BASE="${1:?base commit}"
BAD=0
while IFS= read -r f; do
  [ -f "$f" ] || { echo "Migration removed: $f" >&2; BAD=1; continue; }
  # Comments don't count.
  if sed -e 's/--.*$//' "$f" | grep -inE '\b(drop[[:space:]]+(table|column|schema|database)|truncate|delete[[:space:]]+from|drop[[:space:]]+policy.*(read_later|captures|feedback|feedback_tasks|app_keys|runner_tokens|storage\.objects))\b|alter[[:space:]]+table.*[[:space:]]drop[[:space:]]' >&2; then
    echo "^ $f removes data or a column; not shipping it unattended." >&2; BAD=1
  fi
done < <(git diff --name-only "$BASE" HEAD -- supabase/migrations)
exit $BAD

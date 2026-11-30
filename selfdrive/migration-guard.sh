#!/usr/bin/env bash
# Blocks destructive SQL statements in new or modified migrations since the `shipped` tag.
# Humans who intentionally need a destructive migration can apply it manually from their machine
# with SELFDRIVE_ALLOW_DESTRUCTIVE=1 (never set this in automated runners or CI).
set -euo pipefail

if [ "${SELFDRIVE_ALLOW_DESTRUCTIVE:-0}" = "1" ]; then
  echo "migration-guard: manual override active (SELFDRIVE_ALLOW_DESTRUCTIVE=1)"
  exit 0
fi

BASE_REF="${1:-}"
if [ -z "$BASE_REF" ]; then
  if git rev-parse --verify --quiet refs/tags/shipped >/dev/null 2>&1; then
    BASE_REF="shipped"
  elif git rev-parse --verify --quiet HEAD~1 >/dev/null 2>&1; then
    BASE_REF="HEAD~1"
  else
    BASE_REF=""
  fi
fi

files=()
if [ -n "$BASE_REF" ]; then
  while IFS= read -r f; do
    [ -n "$f" ] && files+=("$f")
  done < <(git diff --name-only --diff-filter=AM "$BASE_REF" -- '*.sql' 'supabase/migrations/*.sql' 'migrations/*.sql' 2>/dev/null || true)
fi

# Also inspect any untracked SQL migration files in working tree
while IFS= read -r f; do
  [ -n "$f" ] && files+=("$f")
done < <(git ls-files --others --exclude-standard -- 'supabase/migrations/*.sql' 'migrations/*.sql' 2>/dev/null || true)

if [ "${#files[@]}" -eq 0 ]; then
  echo "migration-guard: no changed SQL migrations"
  exit 0
fi

failed=0
for f in "${files[@]}"; do
  [ -f "$f" ] || continue
  # Strip single-line SQL comments (-- ...) and block comments (/* ... */) before scanning
  cleaned="$(python3 -c '
import re, sys
txt = open(sys.argv[1], "r", encoding="utf-8", errors="replace").read()
txt = re.sub(r"/\*.*?\*/", " ", txt, flags=re.S)
txt = re.sub(r"--[^\n]*", " ", txt)
print(txt)
' "$f")"

  # Check destructive patterns (case-insensitive)
  if grep -Eiq '\b(drop[[:space:]]+(table|column|schema|database|policy)|truncate[[:space:]]+(table[[:space:]]+)?[a-z0-9_."]+|delete[[:space:]]+from[[:space:]]+[a-z0-9_."]+|alter[[:space:]]+table[[:space:]]+[a-z0-9_."]+[[:space:]]+drop[[:space:]]+(column|constraint))\b' <<<"$cleaned"; then
    echo "migration-guard: BLOCKED destructive SQL in $f:" >&2
    grep -Ein '\b(drop[[:space:]]+(table|column|schema|database|policy)|truncate[[:space:]]+(table[[:space:]]+)?[a-z0-9_."]+|delete[[:space:]]+from[[:space:]]+[a-z0-9_."]+|alter[[:space:]]+table[[:space:]]+[a-z0-9_."]+[[:space:]]+drop[[:space:]]+(column|constraint))\b' <<<"$cleaned" >&2 || true
    failed=1
  fi
done

if [ "$failed" -ne 0 ]; then
  echo "migration-guard: destructive migrations cannot ship unattended. Apply manually from your own machine." >&2
  exit 1
fi

echo "migration-guard: passed (${#files[@]} migration file(s) checked)"

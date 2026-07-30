#!/usr/bin/env bash
# gather-secret-candidates.sh — regex GATHERS. It never decides.
#
# CONTRACT
#   input   : $1 = scan root (default '.')
#   output  : candidates.jsonl in $PWD; `count` on $GITHUB_OUTPUT
#   exit    : 0 always (finding candidates is not a failure — adjudication is)
#   when    : CI secrets job, and hooks/pre-commit
#
# WHY IT DOES NOT DECIDE (ZFC)
#   The predecessor matched five regexes and failed the build on a hit. That is
#   a pattern making a judgement call — the canonical ZFC violation, sitting
#   twenty lines beneath a header citing ZFC. It also scanned only `src/`.
#
#   Regex has high recall and no judgement: it cannot tell a live credential
#   from a placeholder, a test fixture, a variable NAME, or documentation. So
#   this stage is deliberately noisy and defers every verdict to
#   adjudicate-secrets.sh, where a model reads each hit in context.
#
#   Cost is bounded by design: zero candidates → zero model calls, which is the
#   overwhelmingly common case.
set -euo pipefail

ROOT="${1:-.}"
OUT="${PWD}/candidates.jsonl"
: > "$OUT"

# Deliberately broad. False positives are cheap here and get adjudicated;
# false NEGATIVES are unrecoverable once a repo is public.
PATTERNS=(
  'AKIA[0-9A-Z]{16}'                       # AWS access key id
  'sk-ant-[A-Za-z0-9_-]{16,}'              # Anthropic
  'sk-[A-Za-z0-9]{32,}'                    # OpenAI-style
  'gh[pousr]_[A-Za-z0-9]{20,}'             # GitHub tokens
  'xox[baprs]-[A-Za-z0-9-]{10,}'           # Slack
  'AIza[0-9A-Za-z_-]{35}'                  # Google API
  '-----BEGIN [A-Z ]*PRIVATE KEY-----'     # PEM
  'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.'  # JWT
  '(password|passwd|secret|token|api_?key)[[:space:]]*[:=][[:space:]]*['"'"'"][^'"'"'"[:space:]]{8,}'
)

EXCLUDES=(
  --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=target
  --exclude-dir=.venv --exclude-dir=venv --exclude-dir=dist --exclude-dir=build
  --exclude-dir=vendor --exclude-dir=.mypy_cache --exclude-dir=__pycache__
  --exclude=candidates.jsonl --exclude=*.lock --exclude=*.min.js
)

count=0
for pat in "${PATTERNS[@]}"; do
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    file="${line%%:*}"; rest="${line#*:}"
    lineno="${rest%%:*}"; text="${rest#*:}"
    # Truncate: enough context to judge, never enough to leak a whole key.
    snippet="$(printf '%s' "$text" | cut -c1-160)"
    python3 - "$file" "$lineno" "$snippet" "$pat" >> "$OUT" <<'PY'
import json, sys
print(json.dumps({"file": sys.argv[1], "line": int(sys.argv[2]),
                  "snippet": sys.argv[3], "pattern": sys.argv[4]}))
PY
    count=$((count + 1))
  done < <(grep -rnE "${EXCLUDES[@]}" -- "$pat" "$ROOT" 2>/dev/null || true)
done

echo "gathered $count candidate(s) -> $OUT"
[ -n "${GITHUB_OUTPUT:-}" ] && echo "count=$count" >> "$GITHUB_OUTPUT"
exit 0

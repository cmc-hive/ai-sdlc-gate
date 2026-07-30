#!/usr/bin/env bash
# adjudicate-secrets.sh — a model JUDGES what regex only gathered.
#
# CONTRACT
#   input   : $1 = candidates.jsonl from gather-secret-candidates.sh
#   env     : ANTHROPIC_API_KEY (required when candidates exist)
#   output  : verdict table on stdout + $GITHUB_STEP_SUMMARY
#   exit    : 0 all candidates benign; 1 a live credential (or cannot adjudicate)
#   when    : CI secrets job, only when count > 0
#
# FAIL CLOSED
#   No API key + candidates present = EXIT 1. Not a warning. The alternative is
#   a gate that goes green because its adjudicator was missing, which is worse
#   than having no gate at all: it manufactures false confidence.
set -euo pipefail

FILE="${1:-candidates.jsonl}"
[ -s "$FILE" ] || { echo "no candidates — nothing to adjudicate"; exit 0; }
N=$(wc -l < "$FILE" | tr -d ' ')

if [ -z "${ANTHROPIC_API_KEY:-}" ]; then
  echo "::error::$N secret candidate(s) found but ANTHROPIC_API_KEY is unset."
  echo "Cannot adjudicate, so this gate fails closed. Set the secret, or"
  echo "resolve the candidates by hand. Candidates:"
  cut -c1-200 "$FILE"
  exit 1
fi

python3 - "$FILE" <<'PY'
import json, os, sys, urllib.request

cands = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]

SYSTEM = """You adjudicate potential secret leaks in source code.

For each candidate decide exactly one verdict:
  live_credential - a real, usable secret. BLOCKS the build.
  placeholder     - example/dummy/redacted value (sk-ant-test, XXXX, <your-key>)
  variable_name   - the NAME of an env var or field, not a value
  test_fixture    - synthetic value in a test or fixture
  documentation   - prose describing a credential format
  false_positive  - the pattern matched something unrelated

Judge the SNIPPET IN CONTEXT. A regex cannot tell these apart; that is the
entire reason you are here. Be decisive. When genuinely ambiguous, prefer
live_credential - a false block costs minutes, a false pass is permanent."""

schema = {
    "name": "verdicts",
    "input_schema": {
        "type": "object",
        "properties": {
            "verdicts": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": {
                        "index": {"type": "integer"},
                        "verdict": {"type": "string", "enum": [
                            "live_credential", "placeholder", "variable_name",
                            "test_fixture", "documentation", "false_positive"]},
                        "reason": {"type": "string"},
                    },
                    "required": ["index", "verdict", "reason"],
                },
            }
        },
        "required": ["verdicts"],
    },
    "description": "One verdict per candidate, by index.",
}

listing = "\n".join(
    f"[{i}] {c['file']}:{c['line']}  {c['snippet']}" for i, c in enumerate(cands))

req = urllib.request.Request(
    "https://api.anthropic.com/v1/messages",
    data=json.dumps({
        "model": "claude-sonnet-5",
        "max_tokens": 4096,
        "system": SYSTEM,
        "tools": [schema],
        "tool_choice": {"type": "tool", "name": "verdicts"},
        "messages": [{"role": "user",
                      "content": f"Adjudicate these {len(cands)} candidates:\n\n{listing}"}],
    }).encode(),
    headers={"content-type": "application/json",
             "x-api-key": os.environ["ANTHROPIC_API_KEY"],
             "anthropic-version": "2023-06-01"})

try:
    body = json.loads(urllib.request.urlopen(req, timeout=120).read())
except Exception as exc:
    # Structured, not prose-parsed: an adjudicator we cannot reach fails closed.
    print(f"::error::adjudication call failed ({exc}); failing closed")
    sys.exit(1)

verdicts = {}
for block in body.get("content", []):
    if block.get("type") == "tool_use":
        for v in block["input"]["verdicts"]:
            verdicts[v["index"]] = v

blocking = []
lines = ["| file:line | verdict | why |", "|---|---|---|"]
for i, c in enumerate(cands):
    v = verdicts.get(i, {"verdict": "live_credential",
                         "reason": "no verdict returned — failing closed"})
    lines.append(f"| `{c['file']}:{c['line']}` | {v['verdict']} | {v['reason']} |")
    if v["verdict"] == "live_credential":
        blocking.append((c, v))

table = "\n".join(lines)
print(table)
if (summary := os.environ.get("GITHUB_STEP_SUMMARY")):
    with open(summary, "a") as f:
        f.write("### Secret adjudication\n\n" + table + "\n")

if blocking:
    for c, v in blocking:
        print(f"::error file={c['file']},line={c['line']}::live credential: {v['reason']}")
    sys.exit(1)
print(f"adjudicated {len(cands)} candidate(s): none are live credentials")
PY

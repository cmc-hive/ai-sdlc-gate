#!/usr/bin/env python3
"""review.py — Sheriff's contextual review: find, then adversarially verify.

CONTRACT
    env     : ANTHROPIC_API_KEY, GH_TOKEN, REPO, PR_NUMBER,
              SKEPTICS (default 3), MAX_DIFF_BYTES (default 100000)
    output  : a PR review (APPROVE or REQUEST_CHANGES) + step summary
    exit    : 0 review posted (approve OR request-changes); 1 could not review
    when    : sheriff.yml, after the deterministic gate is green

DESIGN
    Two stages, and the second is what makes findings trustworthy:

      1. FIND   one reviewer pass over the diff, returning STRUCTURED findings
                via a forced tool call. Never `VERDICT: APPROVE` parsed out of
                prose — that is keyword-matching model output, the canonical
                ZFC violation, and it breaks the moment phrasing drifts.

      2. VERIFY N independent skeptics per finding, each prompted to REFUTE it,
                each blind to the others. Majority-refuted findings are dropped.
                One pass reliably produces plausible-but-wrong findings; the
                cheapest fix is disagreement.

    Cost is proportional to FINDINGS, not files. A clean diff produces one call
    and stops — which is the common case, and why this is not slow.

    Risk tiering: docs-only diffs skip entirely; small diffs use the cheap
    model. Only substantial diffs pay for the expensive one.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor

API = "https://api.anthropic.com/v1/messages"
CHEAP, STRONG = "claude-haiku-4-5-20251001", "claude-sonnet-5"
DOC_SUFFIXES = (".md", ".txt", ".rst", ".adoc")


def call(model: str, system: str, user: str, tool: dict) -> dict:
    req = urllib.request.Request(
        API,
        data=json.dumps({
            "model": model, "max_tokens": 4096, "system": system,
            "tools": [tool], "tool_choice": {"type": "tool", "name": tool["name"]},
            "messages": [{"role": "user", "content": user}],
        }).encode(),
        headers={"content-type": "application/json",
                 "x-api-key": os.environ["ANTHROPIC_API_KEY"],
                 "anthropic-version": "2023-06-01"})
    body = json.loads(urllib.request.urlopen(req, timeout=180).read())
    for block in body.get("content", []):
        if block.get("type") == "tool_use":
            return block["input"]
    raise RuntimeError("model returned no tool_use block")


FIND_TOOL = {
    "name": "findings",
    "description": "Real defects only. An empty list is a valid, common answer.",
    "input_schema": {
        "type": "object",
        "properties": {
            "summary": {"type": "string"},
            "findings": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": {
                        "file": {"type": "string"},
                        "line": {"type": "integer"},
                        "severity": {"type": "string",
                                     "enum": ["blocking", "should-fix", "nit"]},
                        "claim": {"type": "string"},
                        "failure_scenario": {"type": "string"},
                    },
                    "required": ["file", "line", "severity", "claim",
                                 "failure_scenario"],
                },
            },
        },
        "required": ["summary", "findings"],
    },
}

REFUTE_TOOL = {
    "name": "refutation",
    "description": "Try to refute the finding. Default to refuted when unsure.",
    "input_schema": {
        "type": "object",
        "properties": {
            "refuted": {"type": "boolean"},
            "reason": {"type": "string"},
        },
        "required": ["refuted", "reason"],
    },
}

FIND_SYSTEM = """You review a pull request diff for real defects.

Report ONLY defects you can name a concrete failure for: given these inputs or
this state, this specific wrong thing happens. Style opinions, speculation, and
"consider maybe" are not findings.

Look for: logic errors, unhandled errors, race conditions, resource leaks,
injection (SQL/command/path), authz mistakes, and violations of conventions
stated in the repo's CLAUDE.md or AGENTS.md when present.

An empty findings list is a perfectly good answer and the most common one.
Do not manufacture findings to look thorough."""

REFUTE_SYSTEM = """You are a skeptic. Your job is to REFUTE the finding below.

Read the diff. Decide whether the claimed failure can actually occur in this
code. Common reasons a finding is wrong: the guard exists elsewhere in the
diff, the input cannot reach that path, the API does not behave as claimed, or
the reviewer misread control flow.

Set refuted=true unless the failure scenario clearly holds. A false block wastes
a person's afternoon; be rigorous, not agreeable."""


def gh(path: str, method: str = "GET", **kw) -> str:
    cmd = ["gh", "api", "-X", method, path]
    for k, v in kw.items():
        cmd += ["-f", f"{k}={v}"]
    return subprocess.run(cmd, capture_output=True, text=True, check=True).stdout


def main() -> int:
    repo, pr = os.environ["REPO"], os.environ["PR_NUMBER"]
    n_skeptics = int(os.environ.get("SKEPTICS", "3"))
    max_bytes = int(os.environ.get("MAX_DIFF_BYTES", "100000"))

    diff = subprocess.run(
        ["gh", "api", f"repos/{repo}/pulls/{pr}",
         "-H", "Accept: application/vnd.github.v3.diff"],
        capture_output=True, text=True, check=True).stdout
    files = json.loads(gh(f"repos/{repo}/pulls/{pr}/files?per_page=100"))
    names = [f["filename"] for f in files]

    if names and all(n.endswith(DOC_SUFFIXES) for n in names):
        print("docs-only diff — skipping review")
        gh(f"repos/{repo}/pulls/{pr}/reviews", "POST",
           event="APPROVE", body="Sheriff: docs-only change, no code review needed.")
        return 0

    truncated = len(diff) > max_bytes
    diff = diff[:max_bytes]
    model = CHEAP if len(diff) < 20000 else STRONG

    conventions = ""
    for path in ("CLAUDE.md", "AGENTS.md"):
        if os.path.isfile(path):
            conventions += f"\n## {path}\n{open(path).read()[:6000]}\n"

    user = (f"Review this diff{' (truncated)' if truncated else ''}."
            f"{conventions}\n\n```diff\n{diff}\n```")
    try:
        found = call(model, FIND_SYSTEM, user, FIND_TOOL)
    except Exception as exc:
        print(f"::error::review call failed: {exc}")
        return 1

    findings = found.get("findings", [])
    print(f"reviewer ({model}) returned {len(findings)} finding(s)")

    # Verify only what was found. No findings -> no skeptic cost at all.
    survivors = []
    if findings:
        def verify(f):
            prompt = (f"Finding: {f['claim']}\nAt: {f['file']}:{f['line']}\n"
                      f"Claimed failure: {f['failure_scenario']}\n\n"
                      f"```diff\n{diff}\n```")
            votes = []
            for _ in range(n_skeptics):
                try:
                    votes.append(call(CHEAP, REFUTE_SYSTEM, prompt, REFUTE_TOOL))
                except Exception:
                    votes.append({"refuted": True, "reason": "skeptic errored"})
            refuted = sum(1 for v in votes if v.get("refuted"))
            return f, refuted, votes

        with ThreadPoolExecutor(max_workers=4) as ex:
            for f, refuted, votes in ex.map(verify, findings):
                if refuted < (n_skeptics // 2 + 1):
                    survivors.append(f)
                else:
                    print(f"  dropped (refuted {refuted}/{n_skeptics}): {f['claim'][:70]}")

    blocking = [f for f in survivors if f["severity"] == "blocking"]
    lines = [f"**Sheriff** — {found.get('summary', '').strip()}", ""]
    if survivors:
        lines.append(f"{len(survivors)} finding(s) survived "
                     f"{n_skeptics}-way adversarial verification:\n")
        for f in survivors:
            lines.append(f"- **{f['severity']}** `{f['file']}:{f['line']}` — "
                         f"{f['claim']}\n  <sub>{f['failure_scenario']}</sub>")
    else:
        lines.append("No findings survived verification.")
    if len(findings) > len(survivors):
        lines.append(f"\n<sub>{len(findings) - len(survivors)} initial finding(s) "
                     f"were refuted by a majority of independent skeptics.</sub>")
    body = "\n".join(lines)

    gh(f"repos/{repo}/pulls/{pr}/reviews", "POST",
       event="REQUEST_CHANGES" if blocking else "APPROVE", body=body)
    if (s := os.environ.get("GITHUB_STEP_SUMMARY")):
        open(s, "a").write(body + "\n")
    print(body)
    return 0


if __name__ == "__main__":
    sys.exit(main())

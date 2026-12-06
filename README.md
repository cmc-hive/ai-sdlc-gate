# ai-sdlc-gate

**A two-layer PR gate for repos where most of the code is written by agents.**
Deterministic checks block first; a model reviews second, and only what
survives adversarial verification is ever reported.

> CI is a thin, deterministic receipt printer. Intelligence lives in the model.
> — the principle this is built on ([Yegge, ZFC](https://steve-yegge.medium.com/zero-framework-cognition-a-way-to-build-resilient-ai-applications-56b090ed3e69))

Drop-in for any repo via `workflow_call`; the consuming repo commits five lines.

---

## The two layers

| | Layer 1 — **Gate** | Layer 2 — **Sheriff** |
|---|---|---|
| Runs | every PR and push to `main` | after Gate is green |
| Does | tests · lint · secret sweep | contextual review of the diff |
| Decides with | code | a model |
| Fails | closed | closed |
| Budget | <90s warm | <3 min, usually far less |

Sheriff never runs on code that does not compile, so no model call is ever
spent on a diff the compiler could have rejected.

## Install

In the consuming repo, `.github/workflows/gate.yml`:

```yaml
jobs:
  gate:                                    # the job MUST be named `gate`
    uses: justakeyboardbetweenus/ai-sdlc-gate/.github/workflows/gate.yml@v1
    secrets:
      ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}

  sheriff:
    needs: gate
    uses: justakeyboardbetweenus/ai-sdlc-gate/.github/workflows/sheriff.yml@v1
    secrets:
      ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}
    with:
      reviewers-team: engineering
```

Then the local half, once per clone:

```bash
git clone https://github.com/justakeyboardbetweenus/ai-sdlc-gate ~/tools/ai-sdlc-gate
~/tools/ai-sdlc-gate/hooks/install.sh .
```

> **The job must be named `gate`.** With a reusable workflow the status check
> takes the *caller's* job name. If your branch protection requires a check
> called `gate`, renaming this job silently removes that protection.

Python, Node, Rust and Go are auto-detected. Override with `test-command` /
`lint-command` when your repo knows better than a heuristic.

## Why it is not slow

Full-fidelity discipline usually costs wall-clock. The resolution is
architectural rather than a compromise.

**Move prevention local.** Emanuel's stack blocks a destructive command at the
moment of action, in milliseconds. A PR gate cannot do that, and in a repo
where dozens of agents commit, PR-time is very late. So the cheap deterministic
checks live in `pre-commit` (<1s, staged files only) and CI keeps only what
genuinely needs a clean environment.

**Parallel, not sequential.** The predecessor ran six checks as sequential
steps in a single job — the slowest possible arrangement. Wall-clock here is
the slowest single check, not the sum.

**Cost scales with findings, not files.** Adversarial verification spawns N
skeptics *per finding*. A clean diff produces one model call and stops, which
is the common case.

**Risk tiering.** Docs-only diffs skip review entirely. Small diffs use a cheap
model; only substantial ones pay for the strong one.

Plus `concurrency: cancel-in-progress`, so a superseded commit's run dies
rather than finishing to tell you about code nobody has any more.

## What it does that the usual gate does not

| | Typical gate | Here |
|---|---|---|
| Tests | often absent | **required**; no test command is a hard failure |
| Lint | `\|\| true`, advisory | **blocking** |
| Secrets | regex decides | regex **gathers**, a model **judges** in context |
| Scope | `src/` | whole repo, full history available |
| Verdict | `VERDICT: APPROVE` parsed from prose | structured tool call |
| Findings | one model pass | N skeptics per finding, majority to block |
| Authorization | a hardcoded username | a GitHub **team** |
| Missing adjudicator | passes | **fails closed** |

The secret sweep matters most. Five regexes deciding what a secret is, is a
pattern making a judgement call — the canonical ZFC violation, and in the
predecessor it sat twenty lines below a header citing ZFC. Regex has high
recall and no judgement: it cannot distinguish a live credential from
`sk-ant-test`, a variable name, or a fixture. So candidates are gathered
noisily and every verdict is deferred to a model that reads them in context.

Real evidence for the gap: an audit of a meeting-assistant repo surfaced a
client's call ID, five named attendees, and a staff-versus-customer split. No
regex would have flagged any of it.

## Fail closed, always

If secret candidates exist and no adjudicator is reachable, the build **fails**.
It does not warn. A gate that goes green because its adjudicator was missing is
worse than no gate: it manufactures confidence nobody checked.

The same applies to `skip-tests`. It exists, and using it writes a warning into
the run summary saying the gate verified only that the code parses.

## Contents

| Path | What |
|---|---|
| `.github/workflows/gate.yml` | Layer 1, reusable |
| `.github/workflows/sheriff.yml` | Layer 2, reusable |
| `scripts/detect-stack.sh` | language + test/lint detection |
| `scripts/gather-secret-candidates.sh` | regex sweep — gathers, never decides |
| `scripts/adjudicate-secrets.sh` | model verdict per candidate |
| `scripts/review.py` | find → adversarially verify → post |
| `hooks/` | `pre-commit`, `pre-push`, `install.sh` |
| `examples/caller.yml` | what a consuming repo commits |
| `SELF-TEST.md` | runnable validation |

Every script carries a contract: input, output, exit codes, when it runs.

## Credits

The two-layer split and its framing come from an earlier in-house gate. The
discipline behind the fixes is [Jeffrey
Emanuel](https://github.com/Dicklesworthstone)'s — gates block rather than warn,
prevention beats detection, evidence crosses every boundary — and the
regex-gathers-model-judges rule is Steve Yegge's Zero Framework Cognition.

## License

MIT with AI-Lab Rider. See [LICENSE](LICENSE).

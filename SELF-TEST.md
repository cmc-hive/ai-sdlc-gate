# SELF-TEST

Run from the repo root. Exits non-zero on the first real failure.

```bash
./scripts/self-test.sh
```

<!-- scripts/self-test.sh is generated from the block below. Keep them in sync. -->

```bash
set -euo pipefail
fail=0
ok()  { printf '  ✓ %s\n' "$1"; }
bad() { printf '  ✗ %s\n' "$1"; fail=1; }

echo "structure"
for f in README.md LICENSE SELF-TEST.md \
         .github/workflows/gate.yml .github/workflows/sheriff.yml \
         scripts/detect-stack.sh scripts/gather-secret-candidates.sh \
         scripts/adjudicate-secrets.sh scripts/review.py \
         hooks/pre-commit hooks/pre-push hooks/install.sh examples/caller.yml; do
  [ -f "$f" ] && ok "$f" || bad "missing $f"
done

echo "shell syntax"
for f in scripts/*.sh hooks/pre-commit hooks/pre-push hooks/install.sh; do
  bash -n "$f" 2>/dev/null && ok "$f parses" || bad "$f has a syntax error"
done

echo "python syntax"
python3 -m py_compile scripts/review.py 2>/dev/null \
  && ok "review.py compiles" || bad "review.py has a syntax error"

echo "yaml well-formed"
python3 - <<'PY' || fail=1
import sys
try:
    import yaml
except ImportError:
    print("  ~ pyyaml absent — skipping YAML parse"); sys.exit(0)
for p in (".github/workflows/gate.yml", ".github/workflows/sheriff.yml",
          "examples/caller.yml"):
    try:
        d = yaml.safe_load(open(p))
        assert "jobs" in d, f"{p} has no jobs"
        print(f"  ✓ {p}")
    except Exception as e:
        print(f"  ✗ {p}: {e}"); sys.exit(1)
PY

# Negative checks must ignore comments and docstrings. This file documents the
# anti-patterns it forbids, so a naive grep flags its own prose — and a
# self-test that cries wolf about its own documentation teaches people to
# ignore red, which is worse than having no test.
code_only() {
  python3 - "$1" <<'PY'
import io, sys, tokenize
p = sys.argv[1]
src = open(p, encoding="utf-8").read()
if p.endswith(".py"):
    out, prev = [], None
    try:
        for tok in tokenize.generate_tokens(io.StringIO(src).readline):
            if tok.type == tokenize.COMMENT:
                continue
            # a bare string statement is a docstring
            if tok.type == tokenize.STRING and prev in (None, tokenize.NEWLINE,
                                                        tokenize.INDENT,
                                                        tokenize.DEDENT):
                prev = tok.type
                continue
            out.append(tok.string)
            if tok.type not in (tokenize.NL,):
                prev = tok.type
    except tokenize.TokenError:
        out = [src]
    print(" ".join(out))
else:
    for line in src.splitlines():
        s = line.lstrip()
        if s.startswith("#"):
            continue
        # inline comments too: `eval "$CMD"  # no '|| true'` must not trip
        # the very check it documents
        i = line.find(" #")
        print(line[:i] if i != -1 else line)
PY
}

echo "the gate blocks rather than warns"
code_only .github/workflows/gate.yml | grep -q '|| true' \
  && bad "gate.yml contains '|| true' — a gate that cannot fail" \
  || ok "no '|| true' in the gate"
code_only .github/workflows/gate.yml | grep -q '::warning::Lint' \
  && bad "lint is advisory again" || ok "lint is blocking"

echo "tests are actually run"
grep -q 'Run tests' .github/workflows/gate.yml \
  && ok "a tests job exists" || bad "no tests job — the whole point"

echo "secret scan gathers but does not decide"
grep -qi 'exit 1' scripts/gather-secret-candidates.sh \
  && bad "gatherer exits non-zero — it is deciding" \
  || ok "gatherer never fails the build"
grep -q 'tool_choice' scripts/adjudicate-secrets.sh \
  && ok "adjudicator forces a structured verdict" \
  || bad "adjudicator is not using a forced tool call"

echo "no hardcoded reviewer"
code_only .github/workflows/sheriff.yml | grep -qE "fromJSON\('\[\"[a-zA-Z0-9-]+\"\]'\)" \
  && bad "a username is hardcoded — others would silently skip review" \
  || ok "authorization is team-based"

echo "verdict is structured, not prose-parsed"
code_only scripts/review.py | grep -q 'VERDICT' \
  && bad "review.py references a prose verdict in code" \
  || ok "verdict comes from a tool call"

echo "adversarial verification present"
grep -q 'REFUTE_TOOL' scripts/review.py \
  && ok "skeptics are wired" || bad "no adversarial verification"

echo
[ "$fail" -eq 0 ] && echo "self-test: PASS" || { echo "self-test: FAIL"; exit 1; }
```

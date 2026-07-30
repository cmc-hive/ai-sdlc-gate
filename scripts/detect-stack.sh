#!/usr/bin/env bash
# detect-stack.sh — pick language + test/lint commands from repo contents.
#
# CONTRACT
#   env     : IN_LANG (auto|python|node|rust|go), IN_TEST, IN_LINT (overrides)
#   output  : language, test_cmd, lint_cmd on $GITHUB_OUTPUT (and stdout)
#   exit    : 0 always — an undetected stack is reported, not fatal here.
#             gate.yml decides what to do about an empty test_cmd.
#   when    : first job of the gate; other jobs consume its outputs
#
# This is mechanical detection (file exists → command), not judgement, so it
# belongs in code. Explicit inputs always win: a repo that knows its own build
# should never be second-guessed by a heuristic.
set -euo pipefail

lang="${IN_LANG:-auto}"
test_cmd="${IN_TEST:-}"
lint_cmd="${IN_LINT:-}"

if [ "$lang" = "auto" ]; then
  if   [ -f Cargo.toml ];                     then lang=rust
  elif [ -f go.mod ];                          then lang=go
  elif [ -f package.json ];                    then lang=node
  elif [ -f pyproject.toml ] || [ -f setup.py ] || ls -- *.py >/dev/null 2>&1
                                               then lang=python
  else lang=unknown
  fi
fi

if [ -z "$test_cmd" ]; then
  case "$lang" in
    rust)   test_cmd='cargo test --workspace' ;;
    go)     test_cmd='go test ./...' ;;
    node)   grep -q '"test"' package.json 2>/dev/null && test_cmd='npm test' ;;
    python) if [ -f pyproject.toml ] || [ -d tests ]; then
              test_cmd='pip install -e . -q 2>/dev/null || true; python -m pytest -q'
            fi ;;
  esac
fi

if [ -z "$lint_cmd" ]; then
  case "$lang" in
    rust)   lint_cmd='cargo clippy --workspace --all-targets -- -D warnings' ;;
    go)     lint_cmd='go vet ./...' ;;
    node)   grep -q '"lint"' package.json 2>/dev/null && lint_cmd='npm run lint' ;;
    python) lint_cmd='pip install ruff -q && ruff check .' ;;
  esac
fi

echo "language=$lang"
echo "test_cmd=$test_cmd"
echo "lint_cmd=$lint_cmd"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "language=$lang"
    echo "test_cmd=$test_cmd"
    echo "lint_cmd=$lint_cmd"
  } >> "$GITHUB_OUTPUT"
fi

#!/usr/bin/env bash
# install.sh — wire the local hooks into a repo.
#
# CONTRACT
#   input   : $1 = target repo (default: current directory)
#   output  : hooks installed at <repo>/.git/hooks/{pre-commit,pre-push}
#   exit    : 0 installed; 1 not a git repo, or an existing hook was preserved
#   when    : once per clone, per developer
#
# Never clobbers an existing hook. If one is present it is reported and left
# alone — silently replacing someone's tooling is how you lose their trust and
# their pre-commit secrets scanner on the same afternoon.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${1:-$(pwd)}"
cd "$REPO"

git rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git repo: $REPO"; exit 1; }
DEST="$(git rev-parse --git-path hooks)"
mkdir -p "$DEST"

status=0
for h in pre-commit pre-push; do
  src="$HERE/$h"
  [ -f "$src" ] || continue
  dst="$DEST/$h"
  if [ -e "$dst" ] && ! grep -q "ai-sdlc-gate" "$dst" 2>/dev/null; then
    echo "! $h already exists and is not ours — left untouched"
    echo "  merge by hand, or move it aside and re-run"
    status=1
    continue
  fi
  cp -f "$src" "$dst"
  chmod +x "$dst"
  echo "✓ installed $h"
done

cat <<'EOF'

Budgets: pre-commit <1s, pre-push <15s. If either drifts past that, move the
slow check into CI — a local hook people disable is worth nothing.
Bypass a single commit with --no-verify; that is deliberate and visible.
EOF
exit "$status"

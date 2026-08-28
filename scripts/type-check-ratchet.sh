#!/usr/bin/env bash
# scripts/type-check-ratchet.sh
#
# Type-check ratchet for CI — implements a no-regression gate for TypeScript
# errors across frontend and backend workspaces.
#
# Strategy (issue #958):
#   Rather than a static allowlist that drifts out of date, this script
#   compares the error count on the PR branch against the error count on the
#   base branch.  A PR may only REDUCE or HOLD the error count; it may never
#   ADD new errors.  This auto-tightens as the backlog is cleared, without
#   anyone having to maintain a list.
#
# Usage in CI:
#   BASE_REF=<base-branch>  ./scripts/type-check-ratchet.sh <workspace>
#   workspace: "frontend" | "backend"
#
# Exit codes:
#   0  — no new errors introduced (PR is safe to merge)
#   1  — PR adds ≥1 new TypeScript error (PR must fix them before merging)
#   2  — usage / setup error

set -euo pipefail

WORKSPACE="${1:-}"
BASE_REF="${BASE_REF:-master}"

if [[ -z "$WORKSPACE" ]]; then
  echo "Usage: $0 <frontend|backend>" >&2
  exit 2
fi

if [[ "$WORKSPACE" != "frontend" && "$WORKSPACE" != "backend" ]]; then
  echo "Error: workspace must be 'frontend' or 'backend', got '$WORKSPACE'" >&2
  exit 2
fi

# ── helpers ──────────────────────────────────────────────────────────────────

count_errors() {
  local dir="$1"
  # Run tsc --noEmit, capture stderr+stdout, count lines matching "error TS\d+".
  # We explicitly avoid `set -e` failure here so we can capture the count even
  # when tsc exits non-zero (which it always does when there are errors).
  local count
  count=$(cd "$dir" && npx tsc --noEmit 2>&1 | grep -cE 'error TS[0-9]+' || true)
  echo "$count"
}

print_errors() {
  local dir="$1"
  cd "$dir" && npx tsc --noEmit 2>&1 | grep -E 'error TS[0-9]+' || true
}

# ── main ─────────────────────────────────────────────────────────────────────

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKSPACE_DIR="$REPO_ROOT/$WORKSPACE"

echo "================================================================"
echo "  TypeScript error ratchet — $WORKSPACE"
echo "  Base ref: $BASE_REF"
echo "================================================================"

# ── Step 1: count errors on current (PR) branch ──────────────────────────────
echo ""
echo "── PR branch errors ────────────────────────────────────────────"
PR_ERRORS=$(count_errors "$WORKSPACE_DIR")
echo "  $WORKSPACE: $PR_ERRORS error(s)"

# ── Step 2: stash working tree, check out base, count, restore ───────────────
echo ""
echo "── Base branch ($BASE_REF) errors ──────────────────────────────"

# Save current HEAD so we can return to it
CURRENT_COMMIT=$(git rev-parse HEAD)

# Fetch base ref (already available in GitHub Actions via fetch-depth: 0)
git fetch --quiet origin "$BASE_REF" 2>/dev/null || true

# Stash any untracked/modified files to avoid polluting the base checkout
git stash --include-untracked --quiet 2>/dev/null || true

# Switch to base
git checkout --quiet "origin/$BASE_REF" -- "$WORKSPACE/package.json" \
  "$WORKSPACE/tsconfig.json" "$WORKSPACE/src" 2>/dev/null || {
  # If the sparse checkout fails (e.g., src doesn't exist on base), fall back
  # to a full checkout of the base ref
  git checkout --quiet "origin/$BASE_REF" 2>/dev/null || true
}

BASE_ERRORS=$(count_errors "$WORKSPACE_DIR")
echo "  $WORKSPACE: $BASE_ERRORS error(s)"

# Restore PR branch
git checkout --quiet "$CURRENT_COMMIT" -- . 2>/dev/null || \
  git checkout --quiet "$CURRENT_COMMIT" 2>/dev/null || true
git stash pop --quiet 2>/dev/null || true

# ── Step 3: compare ───────────────────────────────────────────────────────────
echo ""
echo "── Result ──────────────────────────────────────────────────────"
echo "  Base errors : $BASE_ERRORS"
echo "  PR errors   : $PR_ERRORS"

NEW_ERRORS=$(( PR_ERRORS - BASE_ERRORS ))

if [[ $NEW_ERRORS -gt 0 ]]; then
  echo ""
  echo "❌ FAIL — This PR introduces $NEW_ERRORS new TypeScript error(s) in $WORKSPACE."
  echo "   Fix the new errors before merging. Existing errors ($BASE_ERRORS) are"
  echo "   tracked separately and do not need to be resolved in this PR."
  echo ""
  echo "── New / changed errors in this PR ─────────────────────────────"
  print_errors "$WORKSPACE_DIR"
  exit 1
elif [[ $NEW_ERRORS -lt 0 ]]; then
  FIXED=$(( -NEW_ERRORS ))
  echo ""
  echo "✅ PASS — This PR fixes $FIXED TypeScript error(s) in $WORKSPACE."
  echo "   Error count: $BASE_ERRORS → $PR_ERRORS  🎉"
  exit 0
else
  echo ""
  echo "✅ PASS — No new TypeScript errors introduced in $WORKSPACE."
  echo "   Error count unchanged at $PR_ERRORS."
  exit 0
fi

#!/bin/bash
# Detect edits to migration files that already existed on the base branch.
#
# R24 (Migration rollout safety) treats a migration that any environment has
# applied as an immutable record. Most migration tools store a checksum of
# each file at apply time and refuse the next `migrate` when the file's bytes
# change, so editing an existing migration — wrapping it in BEGIN/COMMIT,
# rewording a comment, fixing a typo — blocks every environment that applied
# the old bytes. A fresh CI database applies the new bytes and stays green,
# which is why review rarely sees it. The remedy is a new migration, or, when
# the edit is unavoidable, a named list of applied environments and the
# exact re-sync step in the PR.
#
# Detection
#   `git diff --name-status --no-renames <base>...HEAD`, restricted to paths
#   under a migration directory. Rename pairing is disabled so a moved
#   migration reports as delete + add rather than hiding as R.
#     - M (modified) or D (deleted) under a migration path -> [Major]
#     - A (added) -> silent: a new migration is the intended shape
#
# Coverage bound: this sees only the file-edit half of R24. It cannot tell
# whether any environment has applied the file (a branch-local migration
# nobody else ran is a false positive the reviewer dismisses), and it does
# not see the mixed-version rollout window, a NOT VALID constraint's old-row
# writers, or a base-branch merge that reorders migrations — those stay
# reviewer obligations in rule-details/R24.md. A clean run is not an R24 pass.
#
# Migration paths (default): any path segment named `migrations`, `migrate`
# (Rails `db/migrate/`), or `versions` directly under an `alembic` directory.
# Extend with EXTRA_MIGRATION_PATH_RE (an extended regex matched against the
# repository-relative path).
#
# Usage: bash check-migration-edit.sh [base-ref]

set -u

BASE_REF="${1:-main}"

TRUSTED_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || {
  echo "Error: not inside a git repository" >&2
  exit 1
}
cd "$TRUSTED_ROOT" || exit 1

case "$BASE_REF" in
  -*) echo "Error: base ref may not begin with '-': $BASE_REF" >&2; exit 1 ;;
esac

git rev-parse --quiet --verify "$BASE_REF^{commit}" >/dev/null 2>&1 || {
  echo "Error: '$BASE_REF' is not a valid git ref" >&2
  exit 1
}

MIGRATION_PATH_RE='(^|/)(migrations|migrate)/|(^|/)alembic/versions/'
[ -n "${EXTRA_MIGRATION_PATH_RE:-}" ] && MIGRATION_PATH_RE="${MIGRATION_PATH_RE}|${EXTRA_MIGRATION_PATH_RE}"

# Read the diff's own exit status before filtering it (R44): a failing diff
# must not read as "no migration changes".
if ! STATUS_LINES=$(git diff --name-status --no-renames "$BASE_REF...HEAD" 2>&1); then
  echo "Error: git diff against '$BASE_REF' failed: $STATUS_LINES" >&2
  exit 1
fi

echo "=== Applied-Migration Edit Check (R24) ==="
echo "Base: $BASE_REF"
echo ""

hits=0
added=0
while IFS=$'\t' read -r status path; do
  [ -n "${path:-}" ] || continue
  printf '%s\n' "$path" | grep -Eq "$MIGRATION_PATH_RE" || continue
  case "$status" in
    M)
      printf '  [Major] %s — existing migration modified; an environment that applied the old bytes will refuse the next migrate (checksum drift). Add a new migration instead, or list the applied environments and the re-sync step.\n' "$path"
      hits=$((hits + 1))
      ;;
    D)
      printf '  [Major] %s — existing migration deleted; environments that applied it keep a history row with no file. Confirm no environment applied it, or keep the file.\n' "$path"
      hits=$((hits + 1))
      ;;
    A)
      added=$((added + 1))
      ;;
  esac
done <<EOF
$STATUS_LINES
EOF

[ "$hits" -eq 0 ] && echo "  (no existing migration modified or deleted; $added added)"
echo ""
echo "=== End Applied-Migration Edit Check ==="
exit 0

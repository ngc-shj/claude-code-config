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
#     - M (modified), T (type change, e.g. replaced by a symlink) or D
#       (deleted) under a migration path -> [Major]
#     - A (added) -> silent: a new migration is the intended shape
#     - any other status -> [Major] naming the status, never dropped
#   The diff is read NUL-separated (-z), which emits paths verbatim, so a
#   path with non-ASCII bytes, spaces or a tab is matched as itself rather
#   than in git's C-quoted form.
#
# Coverage bound: this sees only the file-edit half of R24. It cannot tell
# whether any environment has applied the file (a branch-local migration
# nobody else ran is a false positive the reviewer dismisses), and it does
# not see the mixed-version rollout window, a NOT VALID constraint's old-row
# writers, or a base-branch merge that reorders migrations — those stay
# reviewer obligations in rule-details/R24.md. A clean run is not an R24 pass.
#
# Migration paths (default, a heuristic rather than a list of checksumming
# tools): any path segment named `migrations` or `migrate` (Rails
# `db/migrate/`), `db/migration/` (Flyway's default), or `versions` directly
# under an `alembic` directory. A non-migration file kept in such a directory
# (a tool's lock or config file, a CLI's `migrate/` source tree) is a false
# positive the reviewer dismisses. Extend with EXTRA_MIGRATION_PATH_RE (an
# extended regex matched against the repository-relative path); an invalid
# one exits 1 rather than silently matching nothing.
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

MIGRATION_PATH_RE='(^|/)(migrations|migrate)/|(^|/)db/migration/|(^|/)alembic/versions/'
[ -n "${EXTRA_MIGRATION_PATH_RE:-}" ] && MIGRATION_PATH_RE="${MIGRATION_PATH_RE}|${EXTRA_MIGRATION_PATH_RE}"

# grep exits 2 on a regex it cannot compile, and the loop below would read
# that as "not a migration path" for every file (R44): reject it up front.
printf 'x\n' | grep -Eq "$MIGRATION_PATH_RE" 2>/dev/null
[ $? -le 1 ] || {
  echo "Error: EXTRA_MIGRATION_PATH_RE is not a valid extended regex: ${EXTRA_MIGRATION_PATH_RE:-}" >&2
  exit 1
}

DIFF_OUT=$(mktemp) || exit 1
DIFF_ERR=$(mktemp) || { rm -f "$DIFF_OUT"; exit 1; }
trap 'rm -f "$DIFF_OUT" "$DIFF_ERR"' EXIT
trap 'exit 1' HUP INT TERM

# Read the diff's own exit status before filtering it (R44): a failing diff
# must not read as "no migration changes".
if ! git diff -z --name-status --no-renames "$BASE_REF...HEAD" >"$DIFF_OUT" 2>"$DIFF_ERR"; then
  echo "Error: git diff against '$BASE_REF' failed: $(cat "$DIFF_ERR")" >&2
  exit 1
fi

echo "=== Applied-Migration Edit Check (R24) ==="
echo "Base: $BASE_REF"
echo ""

hits=0
added=0
while IFS= read -r -d '' status && IFS= read -r -d '' path; do
  printf '%s\n' "$path" | grep -Eq "$MIGRATION_PATH_RE" || continue
  # -z hands back the branch's filenames verbatim; a name carrying a newline
  # or an escape sequence must not forge report lines or reach the terminal.
  # C0 controls and DEL are single bytes; C1 controls (U+0080-U+009F, e.g. a
  # UTF-8-encoded CSI) arrive as \xc2 plus one byte.
  shown=$(printf '%s' "$path" | LC_ALL=C tr '\000-\037\177' '?' | LC_ALL=C sed $'s/\xc2[\x80-\x9f]/?/g')
  case "$status" in
    M|T)
      printf '  [Major] %s — existing migration modified; an environment that applied the old bytes will refuse the next migrate (checksum drift). Add a new migration instead, show no shared environment applied it, or, when the edit is unavoidable, list the applied environments and the re-sync step.\n' "$shown"
      hits=$((hits + 1))
      ;;
    D)
      printf '  [Major] %s — existing migration deleted; environments that applied it keep a history row with no file. Confirm no environment applied it, or keep the file.\n' "$shown"
      hits=$((hits + 1))
      ;;
    A)
      added=$((added + 1))
      ;;
    *)
      printf '  [Major] %s — unexpected diff status %s under a migration path; inspect it by hand.\n' "$shown" "$status"
      hits=$((hits + 1))
      ;;
  esac
done <"$DIFF_OUT"

[ "$hits" -eq 0 ] && echo "  (no existing migration modified or deleted; $added added)"
echo ""
echo "=== End Applied-Migration Edit Check ==="
exit 0

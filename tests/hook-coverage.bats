#!/usr/bin/env bats
# Every hooks/*.sh must be referenced by some other tests/*.bats file, or be
# listed in tests/untested-hooks.allowlist (a shrinking backlog).

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

# Names of hooks in $1 (hooks dir) lacking a test in $2 (tests dir) and not allowlisted.
untested_hooks() {
  local hooks_dir="$1" tests_dir="$2" f b
  local others=()
  for f in "$tests_dir"/*.bats; do
    [ -e "$f" ] && [ "$(basename "$f")" != hook-coverage.bats ] && others+=("$f")
  done
  for f in "$hooks_dir"/*.sh; do
    [ -e "$f" ] || continue
    b=$(basename "$f" .sh)
    grep -qxF -- "$b" "$tests_dir/untested-hooks.allowlist" && continue
    grep -lqF -- "$b" /dev/null "${others[@]}" 2>/dev/null || echo "$b"
  done
}

@test "every hooks/*.sh has a bats test or an allowlist entry" {
  run untested_hooks "$REPO_DIR/hooks" "$REPO_DIR/tests"
  [ -z "$output" ] || { echo "untested hooks: $output"; false; }
}

@test "allowlist names only existing hooks without tests" {
  local b others=() f
  for f in "$REPO_DIR"/tests/*.bats; do
    [ -e "$f" ] && [ "$(basename "$f")" != hook-coverage.bats ] && others+=("$f")
  done
  while IFS= read -r b; do
    case "$b" in ''|'#'*) continue ;; esac
    [ -f "$REPO_DIR/hooks/$b.sh" ] || { echo "stale allowlist entry: $b"; false; }
    ! grep -lqF -- "$b" /dev/null "${others[@]}" || { echo "now tested, remove from allowlist: $b"; false; }
  done < "$REPO_DIR/tests/untested-hooks.allowlist"
}

@test "fails on a new untested hook not in the allowlist" {
  local d="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$d/hooks" "$d/tests"
  : > "$d/hooks/brand-new-hook.sh"
  : > "$d/tests/untested-hooks.allowlist"
  run untested_hooks "$d/hooks" "$d/tests"
  [ "$output" = "brand-new-hook" ]
}

@test "stays quiet for an allowlisted or tested hook" {
  local d="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$d/hooks" "$d/tests"
  : > "$d/hooks/listed.sh"; : > "$d/hooks/covered.sh"
  echo listed > "$d/tests/untested-hooks.allowlist"
  echo 'hooks/covered.sh' > "$d/tests/covered.bats"
  run untested_hooks "$d/hooks" "$d/tests"
  [ -z "$output" ]
}

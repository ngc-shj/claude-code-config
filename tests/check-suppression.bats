#!/usr/bin/env bats
# Tests for check-suppression.sh (R36): fires on lint/type suppressions with
# no justification on the same line, silent when one is present.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
HOOK="$REPO_ROOT/hooks/check-suppression.sh"

setup() {
  WORK="$BATS_TEST_TMPDIR/work"
  mkdir -p "$WORK"
  (cd "$WORK" && git init -q && git config user.email t@t && git config user.name t \
    && echo base > README.md && git add -A && git commit -qm initial)
}

teardown() {
  rm -rf "$WORK"
}

# Commit $2 as the content of file $1, then run the hook against the parent.
run_on() {
  printf '%s\n' "$2" > "$WORK/$1"
  (cd "$WORK" && git add -A && git commit -qm change)
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
}

@test "fires Major on a bare eslint-disable-next-line" {
  run_on app.ts '// eslint-disable-next-line no-console'
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] app.ts:1"* ]]
  [[ "$output" == *"eslint-disable-next-line"* ]]
}

@test "fires Major on a bare python type: ignore" {
  run_on app.py 'x = f()  # type: ignore'
  [[ "$output" == *"[Major] app.py:1"* ]]
  [[ "$output" == *"type: ignore"* ]]
}

@test "silent when the suppression carries a reason" {
  run_on app.ts '// eslint-disable-next-line no-console -- because the CLI prints to stdout'
  [[ "$output" == *"(no candidates found)"* ]]
}

@test "silent when the suppression says FP" {
  run_on app.ts '// eslint-disable-next-line no-console FP'
  [[ "$output" == *"(no candidates found)"* ]]
}

@test "fires Major when FP is only part of a longer word" {
  run_on app.ts '// eslint-disable-next-line no-FPS'
  [[ "$output" == *"[Major] app.ts:1"* ]]
}

@test "silent when the suppression links an issue" {
  run_on app.py 'x = f()  # noqa: E501 see https://example.com/issue/1'
  [ "$status" -eq 0 ]
  [[ "$output" == *"(no candidates found)"* ]]
}

@test "silent on a line with no suppression marker" {
  run_on app.ts 'const x = 1;'
  [ "$status" -eq 0 ]
  [[ "$output" == *"(no candidates found)"* ]]
}

@test "ignores non-source files" {
  run_on notes.md '// eslint-disable-next-line'
  [[ "$output" == *"no source-file diff lines"* ]]
}

@test "errors on an invalid base ref" {
  run bash -c "cd '$WORK' && bash '$HOOK' no-such-ref"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a valid git ref"* ]]
}

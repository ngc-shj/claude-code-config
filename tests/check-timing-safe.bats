#!/usr/bin/env bats
# Tests for check-timing-safe.sh (RS1): fires on credential-shaped
# identifiers compared with ==/=== and stays silent on safe shapes.

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
HOOK="$REPO_ROOT/hooks/check-timing-safe.sh"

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

# The hook builds \b regexes for bash's [[ =~ ]]; macOS libc does not support
# \b there, so the hook cannot fire on that platform, and its silence proves
# nothing either. The pattern has to come from a variable, as in the hook: bash
# reads a bare \b as the letter b, which matches nowhere and would skip these
# tests on Linux too.
needs_word_boundary() {
  local re='\btoken\b'
  [[ "a token" =~ $re ]] || skip "bash regex lacks \\b on this platform"
}

@test "fires Critical on a token compared with ===" {
  needs_word_boundary
  run_on app.ts 'if (token === expected) { ok(); }'
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Critical] app.ts:1"* ]]
  [[ "$output" == *"token"* ]]
}

@test "fires Critical on a credential on the right side after an opening paren" {
  needs_word_boundary
  run_on app.ts 'if (expected === token) { ok(); }'
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Critical] app.ts:1"* ]]
}

@test "silent when a constant-time helper is on the line" {
  needs_word_boundary
  run_on app.ts 'if (timingSafeEqual(token, expected) === true && token === expected) { ok(); }'
  [[ "$output" == *"(no candidates found)"* ]]
  [[ "$output" != *"[Critical]"* ]]
}

@test "silent when the other side is a nullish literal" {
  needs_word_boundary
  run_on app.ts 'if (token === null) { fail(); }'
  [[ "$output" == *"(no candidates found)"* ]]
}

@test "silent on a length check of a credential" {
  needs_word_boundary
  run_on app.ts 'if (expected.length === token) { ok(); }'
  [[ "$output" == *"(no candidates found)"* ]]
}

@test "silent on a comment line" {
  needs_word_boundary
  run_on app.ts '// token === expected is wrong'
  [[ "$output" == *"(no candidates found)"* ]]
}

@test "silent on a non-credential identifier" {
  needs_word_boundary
  run_on app.ts 'if (count === limit) { ok(); }'
  [[ "$output" == *"(no candidates found)"* ]]
}

@test "ignores non-source files" {
  run_on notes.md 'token === expected'
  [[ "$output" == *"no source-file diff lines"* ]]
}

@test "errors on an invalid base ref" {
  run bash -c "cd '$WORK' && bash '$HOOK' no-such-ref"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a valid git ref"* ]]
}

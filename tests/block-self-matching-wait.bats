#!/usr/bin/env bats
# Tests for hooks/block-self-matching-wait.sh — a wait loop that polls by
# command line can match its own watcher and never end. Triggered by two
# 7-hour stalls on `while pgrep -f ...; do sleep 30; done`.

bats_require_minimum_version 1.5.0

SCRIPT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)/hooks/block-self-matching-wait.sh"

run_hook() {
  local tool_name="$1"
  local command="$2"
  local input
  input=$(jq -nc --arg n "$tool_name" --arg c "$command" \
    '{tool_name:$n, tool_input:{command:$c}}')
  printf '%s' "$input" | bash "$SCRIPT"
}

# ============================================================
# DENY cases — loops that poll by command line
# ============================================================

@test "deny: while pgrep -f (the incident command)" {
  run run_hook Bash "cd /repo; while pgrep -f 'python3 tools/check-selftest monitorhost' >/dev/null; do sleep 30; done; grep rc= log"
  [[ "$output" == *'"decision":"block"'* ]]
}

@test "deny: until ! pgrep -af" {
  run run_hook Bash "until ! pgrep -af selftest-split; do sleep 20; done"
  [[ "$output" == *'"decision":"block"'* ]]
}

@test "deny: while pgrep with -f after another flag" {
  run run_hook Bash "while pgrep -u dev -f make; do sleep 5; done"
  [[ "$output" == *'"decision":"block"'* ]]
}

@test "deny: while pgrep --full" {
  run run_hook Bash "while pgrep --full kani >/dev/null; do sleep 60; done"
  [[ "$output" == *'"decision":"block"'* ]]
}

@test "deny: while ps aux | grep" {
  run run_hook Bash "while ps aux | grep -q '[c]argo kani'; do sleep 60; done"
  [[ "$output" == *'"decision":"block"'* ]]
}

@test "deny: loop on its own line after a newline" {
  run run_hook Bash $'cd /repo\nwhile pgrep -f gate >/dev/null; do sleep 10; done'
  [[ "$output" == *'"decision":"block"'* ]]
}

# ============================================================
# PASS cases — safe waits and probes outside a loop
# ============================================================

@test "pass: while kill -0 PID" {
  run run_hook Bash "while kill -0 571593 2>/dev/null; do sleep 20; done; tail log"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]]
}

@test "pass: until grep completion marker" {
  run run_hook Bash "until grep -q '^rc=' build/x.log; do sleep 30; done"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]]
}

@test "pass: while pgrep -x on the process name" {
  run run_hook Bash "while pgrep -x cbmc >/dev/null; do sleep 60; done"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]]
}

@test "pass: one-shot pgrep -af outside any loop" {
  run run_hook Bash "pgrep -af check-selftest | grep -v pgrep"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]]
}

@test "pass: word containing while is not a loop" {
  run run_hook Bash "echo meanwhile; pgrep -f foo"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]]
}

@test "pass: word ending in ps piped to grep is not ps" {
  run run_hook Bash "while read f; do echo \$f; done < <(ls steps | grep yml)"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]]
}

@test "pass: non-Bash tool" {
  run run_hook Edit "while pgrep -f x; do :; done"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]]
}

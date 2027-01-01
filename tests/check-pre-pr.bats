#!/usr/bin/env bats
# Tests for hooks/check-pre-pr.sh — verifies that `git push` and
# `gh pr create` are gated on the project's scripts/pre-pr.sh, while
# non-push commands and projects without the script are no-op.

bats_require_minimum_version 1.5.0

# Every standalone `[[ ... ]]` assertion carries `|| return 1`: bash < 4.1
# (macOS /bin/bash 3.2) does not apply errexit to a failing [[ ]], so without
# it the line asserts nothing unless it is the test's last command.

SCRIPT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)/hooks/check-pre-pr.sh"

setup() {
  TMPREPO=$(mktemp -d)
  (cd "$TMPREPO" && git init -q && git config user.email t@t && git config user.name t)
  ORIG_PWD=$PWD
  cd "$TMPREPO"
  # Unset so the hook falls back to git rev-parse from $TMPREPO instead
  # of using whatever CLAUDE_PROJECT_DIR the test runner inherited.
  unset CLAUDE_PROJECT_DIR
  # Keep git's upward repo discovery inside the tmp tree (matters once
  # .git is deleted mid-test, e.g. T16 — an outer repo must never leak in).
  export GIT_CEILING_DIRECTORIES="$(dirname "$TMPREPO")"
  # The pass-cache is opt-in (off unless PRE_PR_CACHE_TTL is exported or
  # the project declares cache inputs). Cache-behavior tests opt in here;
  # the default-off contract itself is covered by T20/T21, which unset or
  # override this.
  export PRE_PR_CACHE_TTL=3600
  # The hook's cds and the replay's CDPATH rule must not depend on the
  # developer's shell, nor its git on their global config (signing, hooks).
  unset CDPATH
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
}

teardown() {
  cd "$ORIG_PWD"
  # The run-count fixture lives OUTSIDE $TMPREPO (a counter inside the repo
  # would mutate the fingerprint and defeat cache-hit tests) — remove it too.
  rm -f "$TMPREPO/../run-count-$(basename "$TMPREPO")"
  # Push-target fixtures (worktrees, the ran-in log) are siblings for the same
  # reason; removed here so a failing assertion cannot leak them.
  rm -rf "$TMPREPO/../ptwt-$(basename "$TMPREPO")"*
  rm -rf "$TMPREPO"
}

run_hook() {
  local tool_name="$1"
  local command="$2"
  local input
  input=$(jq -nc --arg n "$tool_name" --arg c "$command" \
    '{tool_name:$n, tool_input:{command:$c}}')
  printf '%s' "$input" | bash "$SCRIPT"
}

# run_direct: stdin closed (</dev/null) so a mode-dispatch regression that
# falls through to hook mode's `INPUT=$(cat)` fails red immediately instead
# of hanging the suite.
run_direct() {
  bash "$SCRIPT" run </dev/null
}

write_script() {
  mkdir -p scripts
  printf '%s\n' "$@" > scripts/pre-pr.sh
  chmod +x scripts/pre-pr.sh
}

# commit_baseline: cache tests need a committed HEAD (the plain setup()
# leaves an unborn HEAD, which deliberately fails fingerprinting).
commit_baseline() {
  git add -A
  git commit -q -m baseline
}

# ============================================================
# PASS — no-op cases
# ============================================================

@test "pass: non-Bash tool" {
  run run_hook Read ""
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "pass: Bash with non-push command" {
  run run_hook Bash "ls -la"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "pass: git push but no scripts/pre-pr.sh in repo" {
  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "pass: gh pr create but no scripts/pre-pr.sh in repo" {
  run run_hook Bash "gh pr create --title foo --body bar"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "pass: git fetch (not a push verb)" {
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "git fetch origin"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "pass: git pushd (substring false-positive avoidance)" {
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "pushd /tmp"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "pass: 'git pushd' (verb extending 'push' must not match)" {
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "git pushd /some/repo"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "pass: malformed JSON on stdin fails open" {
  run bash -c "printf 'garbage not json' | bash '$SCRIPT'"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$status" -eq 0 ]
}

@test "pass: chmod -x scripts/pre-pr.sh is treated as absent (hook gates on -x)" {
  write_script '#!/bin/bash' 'exit 1'
  chmod -x scripts/pre-pr.sh
  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "pass: outside any git repo, no CLAUDE_PROJECT_DIR" {
  cd /
  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

# ============================================================
# PASS — pre-pr.sh passes
# ============================================================

@test "pass: git push and pre-pr.sh exits 0" {
  write_script '#!/bin/bash' 'echo ok' 'exit 0'
  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "pass: gh pr create and pre-pr.sh exits 0" {
  write_script '#!/bin/bash' 'exit 0'
  run run_hook Bash "gh pr create --draft"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

# ============================================================
# BLOCK — pre-pr.sh fails
# ============================================================

@test "block: git push and pre-pr.sh exits non-zero" {
  write_script '#!/bin/bash' 'echo FAIL' 'exit 1'
  run run_hook Bash "git push origin main"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [[ "$output" == *"pre-pr.sh"* ]] || return 1
}

@test "block: gh pr create and pre-pr.sh exits non-zero" {
  write_script '#!/bin/bash' 'exit 2'
  run run_hook Bash "gh pr create --title foo"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
}

@test "block: git push --force-with-lease still gated by pre-pr.sh" {
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "git push --force-with-lease origin main"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
}

@test "block: rtk-rewritten git push still gated" {
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "rtk git push origin main"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
}

@test "block reason contains pre-pr.sh stdout" {
  write_script '#!/bin/bash' 'echo SENTINEL_OUTPUT' 'exit 1'
  run run_hook Bash "git push"
  [[ "$output" == *"SENTINEL_OUTPUT"* ]] || return 1
}

# ============================================================
# BLOCK — shell-separator coverage (F1 fix)
# ============================================================

@test "block: 'git push;echo done' (semicolon separator)" {
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "git push;echo done"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
}

@test "block: 'git push|tee log' (pipe separator)" {
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "git push|tee log"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
}

@test "block: '(git push)' (subshell wrap)" {
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "(git push)"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
}

@test "block: 'git push&&echo done' (logical-and)" {
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "git push&&echo done"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
}

@test "block: symlinked scripts/pre-pr.sh still gated" {
  mkdir -p scripts target
  cat > target/real-pre-pr.sh <<'EOF'
#!/bin/bash
exit 1
EOF
  chmod +x target/real-pre-pr.sh
  ln -s "$(pwd)/target/real-pre-pr.sh" scripts/pre-pr.sh
  run run_hook Bash "git push origin main"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
}

# ============================================================
# BLOCK — truncation branch (T1)
# ============================================================

@test "block: large pre-pr.sh output is tail-truncated and notes basename" {
  write_script '#!/bin/bash' \
    'python3 -c "import sys; sys.stdout.write(\"X\" * 5000); sys.stdout.write(\"\\nTAIL_SENTINEL\\n\")"' \
    'exit 1'
  run run_hook Bash "git push"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [[ "$output" == *"truncated to last 4000 bytes"* ]] || return 1
  [[ "$output" == *"TAIL_SENTINEL"* ]] || return 1
  # Truncation note uses basename only — should not contain a leading slash
  # near the "preserved" word, only $TMPDIR/<basename>.
  [[ "$output" == *'preserved in $TMPDIR/pre-pr-gate.'* ]] || return 1
}

# ============================================================
# ESCAPE HATCH
# ============================================================

@test "pass: SKIP_PRE_PR_GATE=1 bypasses a failing script" {
  write_script '#!/bin/bash' 'exit 1'
  input=$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')
  run env SKIP_PRE_PR_GATE=1 bash -c 'bash "$1"' _ "$SCRIPT" <<<"$input"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
}

@test "SKIP_PRE_PR_GATE=1 emits stderr breadcrumb" {
  write_script '#!/bin/bash' 'exit 1'
  input=$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push"}}')
  # `run` merges stderr by default in bats 1.5+; the breadcrumb should appear.
  run env SKIP_PRE_PR_GATE=1 bash -c 'bash "$1" 2>&1' _ "$SCRIPT" <<<"$input"
  [[ "$output" == *"SKIP_PRE_PR_GATE=1"* ]] || return 1
  [[ "$output" == *"bypassing"* ]] || return 1
}

# ============================================================
# SKILL-DOC CONTRACT (T5)
# Ensures the /triangulate phase docs continue to reference
# scripts/pre-pr.sh literally — if the docs drift to a different name
# (e.g. `npm run pre-pr`), the hook's hardcoded path would silently
# diverge from the doc contract.
# ============================================================

@test "skill docs reference scripts/pre-pr.sh literally" {
  local repo_root
  repo_root="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  grep -q 'scripts/pre-pr.sh' "$repo_root/skills/triangulate/phases/phase-2-coding.md"
  grep -q 'scripts/pre-pr.sh' "$repo_root/skills/triangulate/phases/phase-3-review.md"
}

# T17: phase docs must call the cache-aware wrapper, and must never spell
# a raw invocation of scripts/pre-pr.sh (which would bypass the cache and
# re-introduce the triple run this plan eliminates).
@test "skill docs invoke check-pre-pr.sh run, not a raw scripts/pre-pr.sh invocation" {
  local repo_root phase2 phase3
  repo_root="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  phase2="$repo_root/skills/triangulate/phases/phase-2-coding.md"
  phase3="$repo_root/skills/triangulate/phases/phase-3-review.md"

  grep -q 'check-pre-pr.sh run' "$phase2"
  grep -q 'check-pre-pr.sh run' "$phase3"

  # `if …; then false; fi` rather than `! …`: bash exempts a `!`-inverted
  # command from `set -e` unless it is the test's LAST statement, so a
  # negated assertion in the middle of a test can never fail the test.
  if grep -qE 'bash [^ ]*scripts/pre-pr\.sh' "$phase2"; then false; fi
  ! grep -qE 'bash [^ ]*scripts/pre-pr\.sh' "$phase3"
}

# ============================================================
# PASS-CACHE MATRIX (C6, plan: docs/archive/review/pre-pr-gate-cache-plan.md)
# T8c (foreign-owned cache file) is intentionally absent — not mechanically
# testable in unprivileged bats (would require root to chown a file to
# another user); documented in the plan as covered-by-code-review instead.
# ============================================================

# run-count fixture lives OUTSIDE the repo tree so it never becomes an
# untracked file that would itself change the fingerprint (which would
# defeat every cache-hit assertion). Only T11 deliberately counts inside.
write_counting_script() {
  local counter="$1"
  shift
  write_script '#!/bin/bash' "echo run >> '$counter'" "$@"
}

@test "T1: pass, identical tree, push again -> cache hit (run-count stays 1, breadcrumb)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  run bash -c 'bash "$1" 2>&1' _ "$SCRIPT" <<<"$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')"
  [[ "$output" != *'"decision"'* ]] || return 1
  [[ "$output" == *"already passed for identical source state"* ]] || return 1

  [ "$(wc -l <"$counter")" -eq 1 ]
}

@test "T2: pass, modify tracked file, push -> cache miss (run-count 2)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  printf 'changed\n' >> scripts/pre-pr.sh
  chmod +x scripts/pre-pr.sh

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T3: pass, add untracked file, push -> cache miss (run-count 2)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  printf 'untracked\n' > untracked-file.txt

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T3b: dash-prefixed untracked filename is hashed as content, not parsed as a sha256sum option" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline
  printf 'v1\n' > ./--help

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  # Content change in the dash-named file MUST invalidate the cache. An
  # implementation with neither `--` nor the ./-prefix lets sha256sum eat
  # `--help` as an option, the file drops out of the fingerprint, and this
  # stays a hit. (Dropping only `./` is masked by the retained `--`; that
  # single-step mutant is T3c's to catch.)
  printf 'v2\n' > ./--help

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T3c: untracked file literally named '-' is hashed as content, not read as stdin" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline
  printf 'v1\n' > ./-

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  # GNU sha256sum treats a bare '-' operand as stdin even after '--'; the
  # ./-prefix makes it a real file. Without it, content changes to ./- are
  # fingerprint-invisible and this second push would stay a stale hit.
  printf 'v2 totally different content\n' > ./-

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T4: pass, commit, push -> cache miss (HEAD changed, run-count 2)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  printf 'more\n' > another-file.txt
  git add another-file.txt
  git commit -q -m "second commit"

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T5: pass, backdate cache stamp beyond TTL -> cache miss (run-count 2)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  local cache_file old_stamp new_stamp fp
  cache_file="$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass"
  fp="$(awk '{print $1}' "$cache_file")"
  new_stamp=$(( $(date +%s) - 7200 ))
  printf '%s %s\n' "$fp" "$new_stamp" > "$cache_file"

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T6: PRE_PR_CACHE_TTL=0 -> two passing pushes both run, no cache file ever created" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  local cache_file
  cache_file="$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass"

  run env PRE_PR_CACHE_TTL=0 bash -c 'bash "$1"' _ "$SCRIPT" <<<"$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ ! -e "$cache_file" ]

  run env PRE_PR_CACHE_TTL=0 bash -c 'bash "$1"' _ "$SCRIPT" <<<"$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ ! -e "$cache_file" ]

  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T7: failing script, same tree, push again -> block twice, run-count 2 (failures uncached)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 1'
  commit_baseline

  run run_hook Bash "git push origin main"
  [[ "$output" == *'"decision":"block"'* ]] || return 1

  run run_hook Bash "git push origin main"
  [[ "$output" == *'"decision":"block"'* ]] || return 1

  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T8a: malformed cache file content -> cache miss, no crash (run-count increments)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  local cache_file
  cache_file="$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass"
  printf 'not-a-valid-cache-line\n' > "$cache_file"

  run run_hook Bash "git push origin main"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T8b: symlinked cache file -> cache miss, no crash (run-count increments)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  local cache_file real_target
  cache_file="$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass"
  real_target="$TMPREPO/../symlink-target-$$"
  cp "$cache_file" "$real_target"
  rm -f "$cache_file"
  ln -s "$real_target" "$cache_file"

  run run_hook Bash "git push origin main"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T9: run mode, failing script -> wrapper exit == script exit (R44)" {
  write_script '#!/bin/bash' 'exit 42'
  commit_baseline

  run run_direct
  [ "$status" -eq 42 ]
}

@test "T10: run mode pass, then hook-mode push -> push passes, run-count stays 1 (cross-pattern dedup)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_direct
  [ "$status" -eq 0 ]

  run run_hook Bash "git push origin main"
  [[ "$output" != *'"decision"'* ]] || return 1

  [ "$(wc -l <"$counter")" -eq 1 ]
}

@test "T11: self-mutating passing script -> not recorded, second push runs again" {
  # This is the one fixture allowed to write INSIDE the repo tree: the
  # mutation itself (touching a tracked file) is the point of the test.
  write_script '#!/bin/bash' 'echo mutated >> mutation-marker.txt' 'git add -A' 'exit 0'
  printf 'seed\n' > mutation-marker.txt
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  run run_hook Bash "git push origin main"
  [[ "$output" != *'"decision"'* ]] || return 1

  # No cache recorded after the first (mutating) run means the second push
  # re-executed the script rather than skipping — observe via a second
  # counter-based script would double-count; instead assert the mutation
  # marker grew by exactly 2 lines (seed + one append per run).
  [ "$(wc -l <mutation-marker.txt)" -eq 3 ]
}

@test "T12: future-dated cache stamp -> cache miss (run-count increments)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  local cache_file fp future_stamp
  cache_file="$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass"
  fp="$(awk '{print $1}' "$cache_file")"
  future_stamp=$(( $(date +%s) + 3600 ))
  printf '%s %s\n' "$fp" "$future_stamp" > "$cache_file"

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T13: run mode, no scripts/pre-pr.sh -> exit 0, note printed" {
  printf 'seed\n' > seed.txt
  commit_baseline

  run run_direct
  [ "$status" -eq 0 ]
  [[ "$output" == *"no scripts/pre-pr.sh"* ]] || return 1
}

@test "T14: run mode, unknown arg -> exit 2, usage on stderr" {
  printf 'seed\n' > seed.txt
  commit_baseline

  run bash -c 'bash "$1" bogus-arg 2>&1' _ "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Usage: check-pre-pr.sh [run]"* ]] || return 1
}

@test "T14b: run mode with extra arg -> exit 2, usage on stderr (C4: run takes no other args)" {
  write_script '#!/bin/bash' 'exit 0'
  commit_baseline

  run bash -c 'bash "$1" run extra-arg 2>&1 </dev/null' _ "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Usage: check-pre-pr.sh [run]"* ]] || return 1
}

@test "T15: run mode outside any git repo, no CLAUDE_PROJECT_DIR -> exit 2, stderr note" {
  local outside
  outside=$(mktemp -d)

  run bash -c 'cd "$1" && unset CLAUDE_PROJECT_DIR && bash "$2" run </dev/null 2>&1' _ "$outside" "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not resolve repo root — gate not run"* ]] || return 1

  rm -rf "$outside"
}

@test "T16: run mode, passing script deletes .git during run -> wrapper exit 0, passthrough present" {
  write_script '#!/bin/bash' 'echo PASSTHROUGH_SENTINEL' 'rm -rf .git' 'exit 0'
  commit_baseline

  run run_direct
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASSTHROUGH_SENTINEL"* ]] || return 1
}

@test "T18: PRE_PR_CACHE_TTL=999999999, stamp aged past the 86400 cap -> cache miss (cap enforced)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  local cache_file fp stamp
  cache_file="$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass"
  fp="$(awk '{print $1}' "$cache_file")"
  stamp=$(( $(date +%s) - 90000 ))
  printf '%s %s\n' "$fp" "$stamp" > "$cache_file"

  run env PRE_PR_CACHE_TTL=999999999 bash -c 'bash "$1"' _ "$SCRIPT" <<<"$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T18b: PRE_PR_CACHE_TTL=999999999, stamp aged within the cap -> cache hit (run-count stays 1)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  local cache_file fp stamp
  cache_file="$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass"
  fp="$(awk '{print $1}' "$cache_file")"
  stamp=$(( $(date +%s) - 50000 ))
  printf '%s %s\n' "$fp" "$stamp" > "$cache_file"

  run env PRE_PR_CACHE_TTL=999999999 bash -c 'bash "$1"' _ "$SCRIPT" <<<"$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')"
  [ "$(wc -l <"$counter")" -eq 1 ]
}

@test "T19: PRE_PR_CACHE_TTL=abc with fresh matching cache -> no crash, treated as unset (cache off, runs), note" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  # Malformed TTL = unset; with no declaration present that means cache
  # OFF (opt-in model), so the gate runs despite the fresh cache entry.
  run env PRE_PR_CACHE_TTL=abc bash -c 'bash "$1" 2>&1' _ "$SCRIPT" <<<"$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')"
  [[ "$output" != *'"decision"'* ]] || return 1
  [[ "$output" == *"is not a non-negative integer; treating as unset"* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T19b: PRE_PR_CACHE_TTL=08 (leading-zero base-10 trap), stamp aged 100s -> no crash, cache miss" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  local cache_file fp stamp
  cache_file="$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass"
  fp="$(awk '{print $1}' "$cache_file")"
  stamp=$(( $(date +%s) - 100 ))
  printf '%s %s\n' "$fp" "$stamp" > "$cache_file"

  run env PRE_PR_CACHE_TTL=08 bash -c 'bash "$1"' _ "$SCRIPT" <<<"$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

# ============================================================
# OPT-IN MODEL + REAL-CONTENT FINGERPRINT (external security review)
# ============================================================

@test "T20: default-off — no TTL export, no declaration -> two passing pushes both run, no cache file" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline
  unset PRE_PR_CACHE_TTL

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  run run_hook Bash "git push origin main"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 2 ]
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]
}

@test "T21: declaration file (empty scripts/pre-pr.cache-paths) opts in with default TTL -> second push skips" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  : > scripts/pre-pr.cache-paths
  commit_baseline
  unset PRE_PR_CACHE_TTL

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  run run_hook Bash "git push origin main"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]
}

@test "T22: declared IGNORED extra path — content change invalidates the cache" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf '.gate-state\n' > .gitignore
  printf '.gate-state\n' > scripts/pre-pr.cache-paths
  printf 'SAFE\n' > .gate-state
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  # The ignored file is excluded from git listings; only the declaration
  # brings it into the fingerprint. Without the declaration mechanism this
  # change would be invisible and the stale pass would keep skipping.
  printf 'UNSAFE\n' > .gate-state

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T23: clean-filtered tracked file — worktree content change invalidates despite empty git diff" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf '*.dat filter=squash\n' > .gitattributes
  git config filter.squash.clean 'tr -d "[:alnum:]"'
  printf 'SAFE\n' > gate.dat
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  printf 'UNSAFE\n' > gate.dat
  # Sanity: the change is invisible to git's filtered diff — the
  # fingerprint must catch it from the real worktree bytes instead.
  [ "$(LC_ALL=C git diff --no-ext-diff HEAD -- gate.dat | wc -c)" -eq 0 ]

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T24: untracked symlink to /dev/zero — no hang; retargeting the symlink invalidates" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline
  ln -s /dev/zero zerolink

  # timeout is the hang detector: pre-fix, sha256sum followed the symlink
  # and read /dev/zero forever (exit 124 here instead of a decision).
  run timeout 30 bash -c 'printf "%s" "$1" | bash "$2"' _ \
    "$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')" "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  # The symlink's TARGET STRING is fingerprint content.
  ln -sfn /dev/null zerolink

  run timeout 30 bash -c 'printf "%s" "$1" | bash "$2"' _ \
    "$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')" "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T25: exec-bit flip on a tracked file invalidates the cache" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf 'payload\n' > tool.sh
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  chmod +x tool.sh

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T26: deleting a tracked file invalidates the cache" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf 'data\n' > victim.txt
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  rm victim.txt

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T27: regular file above the size cap -> fingerprinting aborts, gate runs every time, nothing cached" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf 'this content is longer than ten bytes\n' > big.bin
  commit_baseline

  run env PRE_PR_CACHE_MAX_FILE_BYTES=10 bash -c 'printf "%s" "$1" | bash "$2"' _ \
    "$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')" "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  run env PRE_PR_CACHE_MAX_FILE_BYTES=10 bash -c 'printf "%s" "$1" | bash "$2"' _ \
    "$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')" "$SCRIPT"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 2 ]
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]
}

@test "T28: symlink target embedding record-forging bytes cannot collide two distinct states (NUL-framed grammar)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline
  # State A: two untracked symlinks a->b, c->d. Record a pass.
  ln -s b a
  ln -s d c

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  # State B: delete c, retarget a so its target embeds what a forged
  # newline-delimited record for c would look like. Under the old
  # newline/tab grammar both states produced the identical listing and
  # this second push was a stale HIT (proven collision, round 6).
  rm c
  ln -sfn "$(printf 'b\nL ./c\td')" a

  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T29: nonexistent glob-metacharacter declaration entry warns (entries are literal, not globs)" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf 'secrets/*.env\n' > scripts/pre-pr.cache-paths
  commit_baseline

  run bash -c 'printf "%s" "$1" | bash "$2" 2>&1' _ \
    "$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')" "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [[ "$output" == *"does not exist — entries are literal paths, globs are not expanded"* ]] || return 1
}

@test "T30: declared ignored DIRECTORY -> fingerprinting aborts (fail closed), gate runs every push" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf '.gate\n' > .gitignore
  printf '.gate\n' > scripts/pre-pr.cache-paths
  mkdir .gate && printf 'SAFE\n' > .gate/state
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  # A directory contributes no recursive content hash; failing closed means
  # the second push cannot be a stale hit even on an unchanged tree.
  run run_hook Bash "git push origin main"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 2 ]
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]

  # And a real change under the declared dir is likewise never skipped.
  printf 'UNSAFE\n' > .gate/state
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 3 ]
}

@test "T31: submodule gitlink -> fingerprinting aborts (fail closed), submodule dirt never skips the gate" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  local sub="$TMPREPO/../sub-$(basename "$TMPREPO")"
  rm -rf "$sub"
  git init -q "$sub"
  ( cd "$sub" && git config user.email t@t && git config user.name t \
      && printf 'SAFE\n' > gate.state && git add -A && git commit -qm subinit )

  write_counting_script "$counter" 'exit 0'
  git -c protocol.file.allow=always submodule add -q "$sub" sub 2>/dev/null
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  # gitlink is a dir in the worktree -> fingerprint aborts -> never cached.
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]

  # Dirtying the submodule's working tree must not produce a stale skip.
  printf 'UNSAFE\n' > sub/gate.state
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]

  rm -rf "$sub"
}

@test "T32: declared FIFO -> fingerprinting aborts (fail closed), never cached" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf 'gate-node\n' > .gitignore
  printf 'gate-node\n' > scripts/pre-pr.cache-paths
  mkfifo gate-node
  commit_baseline

  # A declared FIFO must not be cacheable: no fingerprint -> full run, the
  # cache file is never written, and two passes both run.
  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

# make_unix_socket <path> — bind an AF_UNIX socket at <path>, or skip the
# calling test when the sandbox forbids it (some CI/runner sandboxes deny
# AF_UNIX bind with EPERM). Isolated to its own test so the FIFO
# fail-closed check above always runs.
make_unix_socket() {
  python3 - "$1" <<'PY' 2>/dev/null || return 1
import socket, sys
socket.socket(socket.AF_UNIX).bind(sys.argv[1])
PY
}

@test "T32b: FIFO->socket type swap never produces a stale skip" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf 'gate-node\n' > .gitignore
  printf 'gate-node\n' > scripts/pre-pr.cache-paths
  mkfifo gate-node
  commit_baseline

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1

  # Swap the FIFO for a socket — a type change a gate testing [ -p ] would
  # reject. Skip only if the sandbox forbids AF_UNIX bind.
  rm gate-node
  make_unix_socket "$PWD/gate-node" || skip "AF_UNIX socket bind not permitted in this environment"
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

# ============================================================
# PERSONAL / TEAM / ENV declaration sources (union)
# ============================================================

@test "T33: personal declaration (.git/pre-pr.cache-paths) opts in without touching the worktree" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline
  unset PRE_PR_CACHE_TTL
  # Empty personal declaration inside the git dir — not a tracked file.
  : > "$(git rev-parse --git-common-dir)/pre-pr.cache-paths"

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  run run_hook Bash "git push origin main"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]
  # The declaration file lives in .git, so it never shows up as a worktree change.
  [ -z "$(git status --porcelain)" ]
}

@test "T34: personal declaration naming an IGNORED file — its content change invalidates the cache" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf '.gate-state\n' > .gitignore
  printf 'SAFE\n' > .gate-state
  commit_baseline
  unset PRE_PR_CACHE_TTL
  printf '.gate-state\n' > "$(git rev-parse --git-common-dir)/pre-pr.cache-paths"

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  # Non-vacuity guard: an UNCHANGED tree must actually skip (proves the
  # personal declaration opted caching IN, not that caching is simply off).
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 1 ]

  # Now the declared ignored file's content change must invalidate.
  printf 'UNSAFE\n' > .gate-state
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
}

@test "T35: team + personal declarations are UNIONED — both declared ignored files invalidate" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf '.team-state\n.me-state\n' > .gitignore
  printf 'TEAM_SAFE\n' > .team-state
  printf 'ME_SAFE\n' > .me-state
  printf '.team-state\n' > scripts/pre-pr.cache-paths
  commit_baseline
  unset PRE_PR_CACHE_TTL
  printf '.me-state\n' > "$(git rev-parse --git-common-dir)/pre-pr.cache-paths"

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$counter")" -eq 1 ]

  # A change to the TEAM-declared file invalidates.
  printf 'TEAM_UNSAFE\n' > .team-state
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]

  # Back to the recorded state, then change the PERSONAL-declared file.
  printf 'TEAM_SAFE\n' > .team-state
  run run_hook Bash "git push origin main"   # re-records TEAM_SAFE/ME_SAFE
  printf 'ME_UNSAFE\n' > .me-state
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 4 ]
}

# ============================================================
# Unreadable declaration -> fail closed (external security review)
# ============================================================

@test "T36: unreadable TEAM declaration -> cache OFF (gate runs, nothing cached), never a stale skip" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf '.gate-state\n' > .gitignore
  printf 'SAFE\n' > .gate-state
  printf '.gate-state\n' > scripts/pre-pr.cache-paths
  commit_baseline
  unset PRE_PR_CACHE_TTL
  chmod 000 scripts/pre-pr.cache-paths

  # Existing-but-unreadable declaration must NOT opt caching in, and no
  # cache is ever written. (For a TRACKED team declaration the fingerprint's
  # own read of the file would also fail closed, so this end-to-end
  # assertion is defense-in-depth for team; T37 is the red-proof for the
  # reachable-in-practice case, the git-dir personal declaration that the
  # fingerprint does not otherwise read. The `-r` guard in _cache_declared
  # is what makes both explicit rather than incidental.)
  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]

  printf 'UNSAFE\n' > .gate-state
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]

  chmod 644 scripts/pre-pr.cache-paths
}

@test "T37: unreadable PERSONAL declaration -> cache OFF (gate runs, nothing cached), never a stale skip" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  printf '.gate-state\n' > .gitignore
  printf 'SAFE\n' > .gate-state
  commit_baseline
  unset PRE_PR_CACHE_TTL
  local decl
  decl="$(git rev-parse --git-common-dir)/pre-pr.cache-paths"
  printf '.gate-state\n' > "$decl"
  chmod 000 "$decl"

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]

  printf 'UNSAFE\n' > .gate-state
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]

  chmod 644 "$decl"
}

@test "T38: readable team decl opts in; the -r check is scoped to the declaration file, not the tree" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  : > scripts/pre-pr.cache-paths
  # An unrelated unreadable file that is NOT a declaration and NOT part of
  # the fingerprint (ignored) must not disable caching — the -r guard keys
  # only off the declaration paths. (A tracked/untracked unreadable file
  # would legitimately fail the fingerprint on its own; that is a separate,
  # already-covered path — here we isolate the declaration -r scoping.)
  printf 'unrelated-000\n' > .gitignore
  printf 'secret\n' > unrelated-000
  commit_baseline
  unset PRE_PR_CACHE_TTL
  chmod 000 unrelated-000

  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 1 ]

  chmod 644 unrelated-000
}

# ============================================================
# Declaration file itself is a special file -> no hang, fail closed
# (external security review round 2)
# ============================================================

@test "T39: personal declaration = symlink to /dev/zero -> no hang, cache OFF, gate runs" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline
  unset PRE_PR_CACHE_TTL
  local decl
  decl="$(git rev-parse --git-common-dir)/pre-pr.cache-paths"
  ln -s /dev/zero "$decl"

  # timeout is the hang detector: a blind `cat` on the symlink would read
  # /dev/zero forever (the hook's real budget is 3600s).
  run timeout 30 bash -c 'printf "%s" "$1" | bash "$2"' _ \
    "$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')" "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]

  rm -f "$decl"
}

@test "T40: personal declaration = FIFO -> no hang, cache OFF, gate runs" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline
  unset PRE_PR_CACHE_TTL
  local decl
  decl="$(git rev-parse --git-common-dir)/pre-pr.cache-paths"
  mkfifo "$decl"

  run timeout 30 bash -c 'printf "%s" "$1" | bash "$2"' _ \
    "$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')" "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]

  rm -f "$decl"
}

@test "T41: team declaration = directory -> no hang, cache OFF, gate runs" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  mkdir scripts/pre-pr.cache-paths   # a directory where a file is expected
  commit_baseline
  unset PRE_PR_CACHE_TTL

  run timeout 30 bash -c 'printf "%s" "$1" | bash "$2"' _ \
    "$(jq -nc '{tool_name:"Bash", tool_input:{command:"git push origin main"}}')" "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]
}

# NOTE: T42 is a regression GUARD for a deliberate narrowing (symlink
# declarations are no longer a valid opt-in), not a red-proof of the hang
# fix — the pre-fix hook happened to also not cache this exact case, so it
# does not go red against main. T39/T40 are the red-proofs for the hang.
@test "T42: personal declaration = symlink to a REGULAR file -> not a valid opt-in (symlink rejected), gate runs" {
  local counter="$TMPREPO/../run-count-$(basename "$TMPREPO")"
  write_counting_script "$counter" 'exit 0'
  commit_baseline
  unset PRE_PR_CACHE_TTL
  local decl target
  decl="$(git rev-parse --git-common-dir)/pre-pr.cache-paths"
  target="$(git rev-parse --git-common-dir)/decl-target"
  : > "$target"          # empty regular file
  ln -s "$target" "$decl"

  # A symlink declaration is rejected even when its target is a plain
  # regular file — opt-in and fingerprint both key off _usable_decl_file,
  # which never follows a symlink. Two pushes both run.
  run run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision"'* ]] || return 1
  run run_hook Bash "git push origin main"
  [ "$(wc -l <"$counter")" -eq 2 ]
  [ ! -e "$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass" ]

  rm -f "$decl" "$target"
}

# A pass must print nothing. Claude Code honours `{"decision": "approve"}` as an
# approval that skips the permission check for the call, so an approve here
# would auto-approve every call this hook inspects and lets through.
@test "regression: a call it lets through produces no decision" {
  write_script '#!/bin/bash' 'echo ok' 'exit 0'
  run --separate-stderr run_hook Bash "git push origin main"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ============================================================
# PUSH TARGET — the gate must verify the tree(s) being pushed
# ============================================================

# push_target_setup: a committed HEAD on the current branch, plus a branch
# `other` one commit ahead of it that is NOT checked out, and a tag `vold` on
# it. The script appends "<cwd>|<tree its own copy lives in>" to RAN_IN, a
# file outside every tree, so a test can tell which copy ran and where.
push_target_setup() {
  write_script '#!/bin/bash' \
    'printf "%s|%s\n" "$(pwd -P)" "$(cd "$(dirname "$0")/.." && pwd -P)" >> "$RAN_IN"' \
    'exit 0'
  commit_baseline
  CUR=$(git symbolic-ref --short HEAD)
  git switch -q -c other
  echo more > more.txt
  git add more.txt
  git commit -q -m other
  git tag vold
  git switch -q "$CUR"
  # A remote-tracking HEAD makes the repository argument 'origin' resolve to a
  # commit, so a parser that took it for a source would refuse the push.
  git update-ref refs/remotes/origin/HEAD other
  PT="$TMPREPO/../ptwt-$(basename "$TMPREPO")"
  export RAN_IN="$PT-ran-in"
  rm -f "$RAN_IN"
  # Every run must reach the script: a pass-cache hit would hide which tree
  # was gated.
  export PRE_PR_CACHE_TTL=0
}

# pt_worktree <name> <branch>: a worktree of this repository; echoes its path.
pt_worktree() {
  local wt="$PT-$1"
  git worktree add -q "$wt" "$2"
  (cd "$wt" && pwd -P)
}

# ran_line <dir>: the RAN_IN line a run of <dir>'s own script in <dir> writes.
ran_line() {
  local d
  d=$(cd "$1" && pwd -P)
  printf '%s|%s' "$d" "$d"
}

# ran_set <dir>...: the sorted RAN_IN lines of a run that gated each <dir>.
ran_set() {
  local d
  for d in "$@"; do ran_line "$d"; printf '\n'; done | sort
}

run_hook_cwd() {
  local input
  input=$(jq -nc --arg c "$1" --arg d "$2" '{tool_name:"Bash", cwd:$d, tool_input:{command:$c}}')
  printf '%s' "$input" | bash "$SCRIPT"
}

# Each check returns explicitly: callers use it in a || context, where errexit
# would not fail the test on a bare [ ].
assert_blocked_not_run() {
  [ "$status" -eq 0 ] || return 1
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [ ! -e "$RAN_IN" ] || return 1
}

# --- deny: a source revision that is not the pushing tree's HEAD ---

@test "push target: refspec naming a branch that is not HEAD -> block, script not run" {
  push_target_setup
  run run_hook Bash "git push -u origin other"
  assert_blocked_not_run
  [[ "$output" == *"sends 'other'"* ]] || return 1
  [[ "$output" == *"git switch other"* ]] || return 1
}

@test "push target: +src:dst refspec with a non-HEAD source -> block" {
  push_target_setup
  run run_hook Bash "git push origin +other:refs/heads/release"
  assert_blocked_not_run
}

@test "push target: full refs/heads/ source -> block, guidance names the branch" {
  push_target_setup
  run run_hook Bash "git push origin refs/heads/other"
  assert_blocked_not_run
  [[ "$output" == *"git switch other"* ]] || return 1
}

@test "push target: rev expression source (HEAD~1:x) -> block, guidance detaches" {
  push_target_setup
  git commit -q --allow-empty -m second
  run run_hook Bash "git push origin HEAD~1:refs/heads/x"
  assert_blocked_not_run
  [[ "$output" == *"git switch --detach HEAD~1"* ]] || return 1
}

@test "push target: literal sha source -> block" {
  push_target_setup
  run run_hook Bash "git push origin $(git rev-parse other):refs/heads/$CUR"
  assert_blocked_not_run
}

@test "push target: tag on another commit, by name and by the tag keyword -> block" {
  push_target_setup
  run run_hook Bash "git push origin vold"
  assert_blocked_not_run
  run run_hook Bash "git push origin tag vold"
  assert_blocked_not_run
}

@test "push target: --all / --mirror -> block" {
  push_target_setup
  run run_hook Bash "git push --all origin"
  assert_blocked_not_run
  [[ "$output" == *"every local branch"* ]] || return 1
  run run_hook Bash "git push --mirror origin"
  assert_blocked_not_run
}

@test "push target: pattern refspec -> block" {
  push_target_setup
  run run_hook Bash "git push origin 'refs/heads/*:refs/heads/*'"
  assert_blocked_not_run
  [[ "$output" == *"pattern"* ]] || return 1
}

@test "push target: gh pr create head forms (--head owner:x, -H x, --head=x, -Hx) -> block" {
  push_target_setup
  local form
  for form in "--head owner:other" "-H other" "--head=other" "-Hother"; do
    run run_hook Bash "gh pr create --title t $form --body b"
    assert_blocked_not_run
  done
}

@test "push target: global options before push (-c k=v, --no-pager) still parsed -> block" {
  push_target_setup
  run run_hook Bash "git -c core.x=y push origin other"
  assert_blocked_not_run
  run run_hook Bash "git --no-pager push origin other"
  assert_blocked_not_run
}

@test "push target: a later push segment is checked too -> block" {
  push_target_setup
  run run_hook Bash "git push origin HEAD && git push origin other"
  assert_blocked_not_run
}

@test "push target: backslash line continuation does not hide the refspec -> block" {
  push_target_setup
  run run_hook Bash "git push \\
  origin other"
  assert_blocked_not_run
}

# --- allow: what must still go through, gated in place ---

@test "push target: refspec naming the checked-out branch -> gate runs here, no decision" {
  push_target_setup
  run --separate-stderr run_hook Bash "git push -u origin $CUR"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: HEAD, @ and a branch at the same commit pass" {
  push_target_setup
  git branch same-tip
  run run_hook Bash "git push origin HEAD @:refs/heads/y same-tip $(git rev-parse HEAD):refs/heads/z"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: --delete of another branch is not blocked and the gate still runs" {
  push_target_setup
  run run_hook Bash "git push origin --delete other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: --repo names the repository, so the next word is not a refspec" {
  push_target_setup
  run run_hook Bash "git push --repo origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ -e "$RAN_IN" ]
}

@test "push target: gh pr create without --head, and -H inside a quoted title, pass" {
  push_target_setup
  run run_hook Bash "gh pr create --title t --body b"
  [[ "$output" != *'"decision"'* ]] || return 1
  run run_hook Bash "gh pr create --title \"fix -H other\" --body 'see --head other'"
  [[ "$output" != *'"decision"'* ]] || return 1
  # A value-taking option consumes its value even when it looks like -H.
  run run_hook Bash "gh pr create --title t --body '-Hother'"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(wc -l <"$RAN_IN")" -eq 3 ]
}

@test "push target: redirections and a pipeline after the push are not refspecs" {
  push_target_setup
  run run_hook Bash "git push origin HEAD 2>&1 | tail -3 > /dev/null"
  [[ "$output" != *'"decision"'* ]] || return 1
  # A redirect target named like a branch is a file, not a refspec.
  run run_hook Bash "git push origin HEAD > other 2>&1"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort -u "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: push text inside a quoted argument is not a push segment" {
  push_target_setup
  run run_hook Bash "git commit --allow-empty -m 'stop git push origin other'"
  [[ "$output" != *'"decision"'* ]] || return 1
  # The text still matches the verb pattern, so the project gate runs (as before).
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: -c / -C values are consumed, so 'push' as a value is not the verb" {
  push_target_setup
  run run_hook Bash "git -c push.default=current status"
  [[ "$output" != *'"decision"'* ]] || return 1
  run run_hook Bash "git -C push status"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ ! -e "$RAN_IN" ]
}

@test "push target: a heredoc body mentioning a push is not parsed" {
  push_target_setup
  run run_hook Bash "cat > notes.txt <<'EOF'
git push origin other
EOF
git push origin HEAD"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

# --- another worktree: gated in place, alongside the project dir ---

@test "push target: 'cd <worktree> && git push' runs that worktree's own script there alone" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  run --separate-stderr run_hook Bash "cd $wt && git push -u origin other"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(sort "$RAN_IN")" = "$(ran_line "$wt")" ]
  [[ "$stderr" == *"gating the pushed tree(s): $wt" ]] || return 1
}

@test "push target: 'git -C <worktree> push' runs the script in that worktree" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  run run_hook Bash "git -C $wt push"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ]
}

@test "push target: quoted worktree path with a space, via cd and via -C" {
  push_target_setup
  local wt
  wt=$(pt_worktree "w t" other)
  run run_hook Bash "cd \"$wt\" && git push"
  [[ "$output" != *'"decision"'* ]] || return 1
  run run_hook Bash "git -C '$wt' push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort -u "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ]
  [ "$(wc -l <"$RAN_IN")" -eq 3 ]
}

@test "push target: the session cwd (hook input .cwd) is where a bare push runs" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  # other is wt's HEAD: followed from .cwd it passes; from the hook's own
  # cwd (the project dir, on $CUR) it would block.
  run run_hook_cwd "git push origin other" "$wt"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ]
}

@test "push target: cd ~ and a relative cd chain are followed" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  HOME="$wt" run run_hook Bash "cd ~ && git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ]
  rm -f "$RAN_IN"
  HOME="$wt" run run_hook Bash "cd && git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ]
  rm -f "$RAN_IN"
  run run_hook Bash "cd .. && cd $(basename "$wt") && git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ]
}

@test "push target: two pushes from two trees gate both" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  run run_hook Bash "git -C $wt push origin other && git push origin $CUR"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(printf '%s\n%s' "$(ran_line "$TMPREPO")" "$(ran_line "$wt")" | sort)" ]
}

@test "push target: a gated tree without an executable script is refused when the project has one" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  chmod -x "$wt/scripts/pre-pr.sh"
  run run_hook Bash "cd $wt && git push"
  assert_blocked_not_run
  [[ "$output" == *"no executable scripts/pre-pr.sh"* ]] || return 1
}

@test "push target: a failing worktree gate blocks and names the tree when several run" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  printf '#!/bin/bash\necho wt-gate-red\nexit 1\n' > "$wt/scripts/pre-pr.sh"
  run run_hook Bash "git -C $wt push origin other && git push origin $CUR"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [[ "$output" == *"wt-gate-red"* ]] || return 1
  [[ "$output" == *"(in $wt)"* ]] || return 1
}

# --- the project dir and the start tree are always gated ---

@test "push target: a subshell cd keeps gating the project dir as well" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  run run_hook Bash "(cd $wt && git status) ; git push origin HEAD"
  [[ "$output" != *'"decision"'* ]] || return 1
  grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN"
}

@test "push target: bash -c wrapping a cd still gates the project dir" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  run run_hook Bash "bash -c 'cd $wt && git push'"
  [[ "$output" != *'"decision"'* ]] || return 1
  grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN"
}

@test "push target: a push handed to another shell keeps gating the project dir" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  # The parse sees only the -C push into $wt; the sh -c one pushes $TMPREPO.
  run run_hook Bash "git -C $wt push origin other && sh -c 'git push origin HEAD'"
  [[ "$output" != *'"decision"'* ]] || return 1
  grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN"
  grep -qxF "$(ran_line "$wt")" "$RAN_IN"
}

@test "push target: a push from a literal path that does not exist yet is refused" {
  push_target_setup
  run run_hook Bash "git worktree add $PT-new other && cd $PT-new && git push"
  assert_blocked_not_run
  [[ "$output" == *"does not exist when the command starts"* ]] || return 1
  run run_hook Bash "git -C $PT-new push"
  assert_blocked_not_run
}

@test "push target: an unresolvable cd keeps gating the project dir and the start cwd" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  run run_hook_cwd "cd \$SOMEWHERE && git push" "$wt"
  [[ "$output" != *'"decision"'* ]] || return 1
  grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN"
  grep -qxF "$(ran_line "$wt")" "$RAN_IN"
}

@test "push target: a ~user cd the replay cannot resolve also gates the project dir" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  # No '$' anywhere: only the cd resolution itself can mark this inexact.
  run run_hook_cwd "cd ~no-such-user-pt/x && git push origin HEAD" "$wt"
  [[ "$output" != *'"decision"'* ]] || return 1
  grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN"
  grep -qxF "$(ran_line "$wt")" "$RAN_IN"
}

@test "push target: an expansion in a refspec also gates the project dir" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  # \$BR may name any branch: the replay cannot tell which, so it is inexact.
  run run_hook_cwd "git push origin \$BR" "$wt"
  [[ "$output" != *'"decision"'* ]] || return 1
  grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN"
  grep -qxF "$(ran_line "$wt")" "$RAN_IN"
}

@test "push target: a push handed to another shell from a worktree also gates that worktree" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  # No push is recorded at all, so the start cwd is gated only by the union.
  run run_hook_cwd "sh -c 'git push origin HEAD'" "$wt"
  [[ "$output" != *'"decision"'* ]] || return 1
  grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN"
  grep -qxF "$(ran_line "$wt")" "$RAN_IN"
}

@test "push target: a push from an unrelated repository keeps gating REPO_ROOT" {
  push_target_setup
  local other_repo="$PT-unrelated"
  mkdir -p "$other_repo"
  (cd "$other_repo" && git init -q && git config user.email t@t && git config user.name t && git commit -q --allow-empty -m x)
  run run_hook Bash "cd $other_repo && git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: run mode from another worktree verifies that worktree" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  CLAUDE_PROJECT_DIR="$TMPREPO" run bash -c "cd '$wt' && bash '$SCRIPT' run </dev/null"
  [ "$status" -eq 0 ]
  [ "$(cat "$RAN_IN")" = "$(ran_line "$wt")" ]
}

# --- round 2: what the shell does that the text does not say ---

@test "push target: the project dir is gated however the command moves before it pushes" {
  push_target_setup
  local wt c
  wt=$(pt_worktree wt other)
  local -a cmds=(
    "false && cd $wt ; git push origin HEAD"
    "true || cd $wt ; git push origin HEAD"
    "cd $wt & git push origin HEAD"
    "cd $wt | true ; git push origin HEAD"
    "git -C $wt push -n origin other ; if true; then git push origin HEAD; fi"
    "git -C $wt push -n origin other ; ! git push origin HEAD"
    "cd $wt && GIT_DIR=$TMPREPO/.git git push origin HEAD"
    "cd $wt && export GIT_DIR=$TMPREPO/.git && git push origin HEAD"
    "git -C $wt --git-dir=$TMPREPO/.git push origin HEAD"
    "git -C $wt push -n origin other ; /usr/bin/git push origin HEAD"
    "git -C $wt push -n origin other && eval 'git push origin HEAD'"
    "cd $wt $wt && git push origin HEAD"
  )
  for c in "${cmds[@]}"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN" || { echo "project not gated: $c"; return 1; }
  done
}

@test "push target: a wrapper or prefix before git does not hide a non-HEAD source" {
  push_target_setup
  local c
  for c in "rtk git push origin other" "command git push origin other" \
           "nohup git push origin other" "GIT_TRACE=0 git push origin other" \
           "env git push origin other" "/usr/bin/git push origin other" \
           "nice -n 5 git push origin other" "timeout 60 git push origin other" \
           "if true; then git push origin other; fi"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    assert_blocked_not_run || { echo "not blocked: $c"; return 1; }
  done
}

@test "push target: a <<- heredoc body ends at its tab-indented delimiter" {
  push_target_setup
  run run_hook Bash "cat <<-EOF
	x
	EOF
git push origin other"
  assert_blocked_not_run
}

@test "push target: a << heredoc does not end at a tab-indented delimiter" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  # bash ends this body only at the unindented EOF, so the cd is body text
  # and the push runs in the project dir alone.
  run run_hook Bash "cat <<EOF
	EOF
cd $wt
EOF
git push origin HEAD"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: the matching refspec ':' and --branches -> block" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  run run_hook Bash "cd $wt && git push origin :"
  assert_blocked_not_run
  [[ "$output" == *"same-named one on the remote"* ]] || return 1
  run run_hook Bash "cd $wt && git push origin +:"
  assert_blocked_not_run
  run run_hook Bash "git push --branches origin"
  assert_blocked_not_run
}

@test "push target: a reflog source (other@{0}) is resolved, not split at the brace" {
  push_target_setup
  run run_hook Bash "git push origin other@{0}:refs/heads/x"
  assert_blocked_not_run
  run run_hook Bash "git push origin HEAD@{0}:refs/heads/x"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: --delete after the refspec still deletes, so it is not a source" {
  push_target_setup
  run run_hook Bash "git push origin other --delete"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: cd --, cd -P, a trailing comment and &>file are followed like bash" {
  push_target_setup
  local wt c
  wt=$(pt_worktree wt other)
  for c in "cd -- $wt && git push origin other" "cd -P $wt && git push origin other" \
           "cd $wt && git push origin other # $CUR" "cd $wt && git push origin other &>$CUR"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    grep -qxF "$(ran_line "$wt")" "$RAN_IN" || { echo "trees: $c"; return 1; }
  done
}

@test "push target: a backslash inside double quotes is kept unless bash would drop it" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  mkdir "$wt/a\\b"
  run run_hook Bash "cd \"$wt/a\\b\" && git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_line "$wt")" ]
}

@test "push target: cd .. from a symlinked cwd is resolved logically, as bash does" {
  push_target_setup
  local wt wt3
  wt=$(pt_worktree wt other)
  git branch third other
  wt3=$(pt_worktree wt3 third)
  ln -s "$wt/scripts" "$wt3/lnk"
  # The start dir is $wt3/lnk, physically inside $wt, so $wt is the start
  # tree. Logically .. is $wt3, which is gated too; physically it would be
  # $wt again.
  run run_hook_cwd "cd .. && git push origin HEAD" "$wt3/lnk"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt" "$wt3")" ]
}

@test "push target: gh pr create follows the cd before it" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  run run_hook Bash "cd $wt && gh pr create -H other --title t --body b"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_line "$wt")" ]
}

# --- a project dir below its repository's toplevel ---

subdir_project_setup() {
  push_target_setup
  git rm -q -r scripts
  mkdir -p sub/scripts
  printf '%s\n' '#!/bin/bash' \
    'printf "%s|%s\n" "$(pwd -P)" "$(cd "$(dirname "$0")/.." && pwd -P)" >> "$RAN_IN"' \
    'exit 0' > sub/scripts/pre-pr.sh
  chmod +x sub/scripts/pre-pr.sh
  git add -A
  git commit -q -m subdir
  export CLAUDE_PROJECT_DIR="$TMPREPO/sub"
}

@test "push target: a subdirectory project is gated at that subdirectory" {
  subdir_project_setup
  run run_hook Bash "git push origin HEAD"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO/sub")" ]
}

@test "push target: a subdirectory project's other worktree is gated at the same subdirectory" {
  subdir_project_setup
  local wt
  wt=$(pt_worktree wt HEAD)
  run run_hook Bash "cd $wt && git push origin HEAD"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_line "$wt/sub")" ]
}

@test "push target: run mode in a subdirectory project's other worktree runs it at the subdirectory" {
  subdir_project_setup
  local wt
  wt=$(pt_worktree wt HEAD)
  run bash -c "cd '$wt' && bash '$SCRIPT' run </dev/null"
  [ "$status" -eq 0 ]
  [ "$(cat "$RAN_IN")" = "$(ran_line "$wt/sub")" ]
}

# --- run mode outside the project's worktrees ---

@test "push target: run mode in a worktree without the project's script fails loudly" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  chmod -x "$wt/scripts/pre-pr.sh"
  CLAUDE_PROJECT_DIR="$TMPREPO" run bash -c "cd '$wt' && bash '$SCRIPT' run </dev/null"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no executable scripts/pre-pr.sh although"* ]] || return 1
  [ ! -e "$RAN_IN" ]
}

@test "push target: run mode outside any worktree of the project runs the project's gate" {
  push_target_setup
  printf '%s\n' '#!/bin/bash' 'printf "%s|%s\n" "$(pwd -P)" "$(pwd -P)" >> "$RAN_IN"' 'exit 1' > scripts/pre-pr.sh
  local outside="$PT-outside" unrelated="$PT-unrelated" d
  mkdir -p "$outside" "$unrelated"
  (cd "$unrelated" && git init -q)
  for d in "$outside" "$unrelated"; do
    rm -f "$RAN_IN"
    CLAUDE_PROJECT_DIR="$TMPREPO" run bash -c "cd '$d' && bash '$SCRIPT' run </dev/null"
    [ "$status" -eq 1 ] || { echo "status $status from $d"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
  done
}

# --- the pass cache, per tree ---

@test "push target: a cached project pass does not skip a failing worktree in the same command" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  export PRE_PR_CACHE_TTL=3600
  run run_hook Bash "git push origin HEAD"
  [[ "$output" != *'"decision"'* ]] || return 1
  printf '#!/bin/bash\necho wt-gate-red\nexit 1\n' > "$wt/scripts/pre-pr.sh"
  run run_hook Bash "git push origin HEAD && git -C $wt push origin other"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [[ "$output" == *"wt-gate-red"* ]] || return 1
}

@test "push target: a worktree's cache entry follows its own state, not the project's" {
  push_target_setup
  printf '%s\n' '#!/bin/bash' '[ ! -e fail-flag ] || { echo flag-red; exit 1; }' 'exit 0' > scripts/pre-pr.sh
  git commit -q -am flag-script
  local wt="$PT-same"
  git worktree add -q -b same "$wt" HEAD
  export PRE_PR_CACHE_TTL=3600
  run run_hook Bash "cd $wt && git push origin same"
  [[ "$output" != *'"decision"'* ]] || return 1
  touch "$wt/fail-flag"
  run run_hook Bash "cd $wt && git push origin same"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [[ "$output" == *"flag-red"* ]] || return 1
}

@test "push target: a cd the replay cannot follow adds nothing and the push is not judged" {
  push_target_setup
  local wt c
  wt=$(pt_worktree wt other)
  # Each leaves the push's directory unknown: no tree beyond the project dir
  # is gated, and its source is not checked against the wrong HEAD.
  local -a cmds=(
    "cd $wt $wt && git push origin other"
    "cd - && git push origin other"
    "pushd && git push origin other"
    "CDPATH=/ cd $wt && git push origin other"
    "cd $wt && popd && git push origin other"
    "cd $wt && source /dev/null && git push origin other"
    "cd $wt && export GIT_DIR=$TMPREPO/.git && git push origin other"
    "cd $wt && GIT_DIR=$TMPREPO/.git git push origin other"
    "cd $wt && env GIT_DIR=$TMPREPO/.git git push origin other"
    "git -C $wt --git-dir=$TMPREPO/.git push origin other"
    "git -C \$X push origin other"
    "env -C $wt git push origin other"
    "cd $wt && xargs git push origin other < /dev/null"
    "cd \$X && cd rel && git push origin other"
    "cd \$X && gh pr create -H other --title t --body b"
    # A \x01 in the input cannot forge a token marker: this stays one cd
    # with too many operands, not "cd $wt ; git push".
    "cd $wt "$'\x01'"SEQ git push origin other"
  )
  for c in "${cmds[@]}"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ] || { echo "trees: $c"; return 1; }
  done
  # A bare pushd swaps the stack; it does not go to $HOME as a bare cd does.
  rm -f "$RAN_IN"
  HOME="$wt" run run_hook Bash "pushd && git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: an inherited CDPATH makes a bare relative cd unfollowable" {
  push_target_setup
  CDPATH=/nonexistent-pt run run_hook Bash "cd nosuch && git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: a cd in a subshell, pipeline or background job does not move the push" {
  push_target_setup
  local wt c
  wt=$(pt_worktree wt other)
  local -a cmds=(
    "(cd $wt) ; git push origin $CUR"
    "echo \$(cd $wt) ; git push origin $CUR"
    "echo \`cd $wt\` ; git push origin $CUR"
    "cd $wt | true ; git push origin $CUR"
    "cd $wt & git push origin $CUR"
  )
  for c in "${cmds[@]}"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ] || { echo "trees: $c"; return 1; }
  done
}

@test "push target: a \\x1f inside a word does not split it into a cd" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  # bash runs a command named "cd<US><path>", which does not exist, so the
  # push runs in the project dir alone.
  run run_hook Bash "cd"$'\x1f'"$wt ; git push origin HEAD"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: cd -P resolves .. physically" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  ln -s "$wt/scripts" "$TMPREPO/lnk"
  run run_hook_cwd "cd -P .. && git push origin other" "$TMPREPO/lnk"
  [[ "$output" != *'"decision"'* ]] || return 1
  grep -qxF "$(ran_line "$wt")" "$RAN_IN"
}

@test "push target: cd ~/<dir> is followed" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  HOME="$(dirname "$wt")" run run_hook Bash "cd ~/$(basename "$wt") && git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ]
}

@test "push target: a relative cd below a directory that does not exist yet is refused" {
  push_target_setup
  run run_hook Bash "cd $PT-new && cd sub && git push"
  assert_blocked_not_run
  [[ "$output" == *"does not exist when the command starts"* ]] || return 1
}

# --- round 3 ---

@test "push target: an inherited CDPATH with '.' still gates the start tree and its worktree" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  rm -f "$RAN_IN"
  CDPATH=. run run_hook_cwd "git push origin other" "$wt"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ] || return 1
  rm -f "$RAN_IN"
  CDPATH=.:/nonexistent-pt run run_hook Bash "cd $wt && git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_line "$wt")" ]
}

@test "push target: quoting, heredocs, comments, subshells, tabs and case arms do not hide a later push" {
  push_target_setup
  local c
  local -a cmds=(
    "git commit -m \"say \\\"hi\\\"\" && git push origin other"
    "cat > notes <<'EOF'
x
EOF
git push origin other"
    "cat > notes <<\"EOF\"
x
EOF
git push origin other"
    "echo a#b && git push origin other"
    "(export GIT_DIR=/x) ; git push origin other"
    "git	push	origin	other"
    "case a in a) true ;; esac ; git push origin other"
  )
  for c in "${cmds[@]}"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    assert_blocked_not_run || { echo "not blocked: $c"; return 1; }
  done
}

@test "push target: every reserved word and wrapper the replay sees through still finds the push" {
  push_target_setup
  local c
  local -a cmds=(
    "! git push origin other"
    "time git push origin other"
    "exec git push origin other"
    "{ git push origin other; }"
    "for x in 1; do git push origin other; done"
    "if false; then :; else git push origin other; fi"
    "if false; then :; elif git push origin other; then :; fi"
    "while git push origin other; do break; done"
    "until git push origin other; do break; done"
    "builtin command git push origin other"
    "sudo -n git push origin other"
    "caffeinate git push origin other"
    "/usr/bin/env git push origin other"
    "stdbuf -o0 git push origin other"
    "chronic git push origin other"
    "flock /tmp/pt-lock git push origin other"
    "ionice -c3 git push origin other"
    "/usr/bin/nice git push origin other"
    "/usr/bin/timeout 60 git push origin other"
    "/opt/homebrew/bin/gh pr create -H other"
  )
  for c in "${cmds[@]}"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    assert_blocked_not_run || { echo "not blocked: $c"; return 1; }
  done
}

@test "push target: a start directory the hook cannot use falls back to its own cwd" {
  push_target_setup
  local d
  for d in /nonexistent-pt rel/dir; do
    rm -f "$RAN_IN"
    run run_hook_cwd "git push origin other" "$d"
    assert_blocked_not_run || { echo "not blocked from: $d"; return 1; }
  done
}

@test "push target: forms that send nothing, or that the replay follows, are not refused" {
  push_target_setup
  local wt c
  wt=$(pt_worktree wt other)
  local -a cmds=(
    "sleep 0 & cd $wt && git push origin other"
    "builtin cd $wt && git push origin other"
  )
  for c in "${cmds[@]}"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ] || { echo "trees: $c"; return 1; }
  done
}

@test "push target: a deletion or a dry run is not refused for its source" {
  push_target_setup
  local c
  for c in "git push -d origin other" "git push -n origin other" \
           "git push --dry-run origin other" "gh pr create -t -Hother"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ] || { echo "trees: $c"; return 1; }
  done
}

@test "push target: a git environment the command changes leaves the push unjudged, not refused" {
  push_target_setup
  local c
  for c in "declare -x GIT_DIR=/x; git push origin other" \
           "GIT_NAMESPACE=x git push origin other" \
           "GIT_CONFIG_GLOBAL=/dev/null git push origin other" \
           "GIT_WORK_TREE=/x git push origin other" \
           "eval true && git push origin other" \
           "git --work-tree=/x push origin other"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ] || { echo "trees: $c"; return 1; }
  done
}

@test "push target: a source checked out in another worktree is gated there instead of refused" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  run run_hook Bash "git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ]
}

@test "push target: a source no worktree has checked out names its sha, the HEAD and the bypass" {
  push_target_setup
  local sha
  sha=$(git rev-parse --short other)
  run run_hook Bash "git push origin other"
  assert_blocked_not_run
  [[ "$output" == *"$sha"* ]] || return 1
  [[ "$output" == *"($CUR)"* ]] || return 1
  [[ "$output" == *"SKIP_PRE_PR_GATE=1"* ]] || return 1
  [[ "$output" == *"in a separate command"* ]] || return 1
  [[ "$output" == *"is gated in that worktree instead"* ]] || return 1
}

@test "push target: the project directory runs last and is named as the safety net when it fails" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  # The project's copy fails; the worktree's (on 'other') passes.
  write_script '#!/bin/bash' \
    'printf "%s|%s\n" "$(pwd -P)" "$(cd "$(dirname "$0")/.." && pwd -P)" >> "$RAN_IN"' \
    'exit 1'
  run run_hook Bash "sleep 0 & cd $wt && git push origin other"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [[ "$output" == *"the project directory is gated too"* ]] || return 1
  [[ "$output" == *"the other tree(s) passed"* ]] || return 1
  [[ "$output" == *"cannot prove from the command text"* ]] || return 1
  [ "$(head -n 1 "$RAN_IN")" = "$(ran_line "$wt")" ] || return 1
  [ "$(tail -n 1 "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: run mode honours SKIP_PRE_PR_GATE" {
  push_target_setup
  write_script '#!/bin/bash' 'echo ran >> "$RAN_IN"' 'exit 1'
  SKIP_PRE_PR_GATE=1 run bash "$SCRIPT" run
  [ "$status" -eq 0 ] || return 1
  [[ "$output" == *"SKIP_PRE_PR_GATE=1"* ]] || return 1
  [ ! -e "$RAN_IN" ]
}

@test "push target: a project-only push prints no gating breadcrumb" {
  push_target_setup
  run --separate-stderr run_hook Bash "git push origin HEAD"
  [ "$status" -eq 0 ] || return 1
  [[ "$stderr" != *"gating the pushed tree"* ]]
}

@test "push target: a worktree's pass is cached in its own git dir" {
  push_target_setup
  export PRE_PR_CACHE_TTL=3600
  local wt
  wt=$(pt_worktree wt other)
  run run_hook_cwd "git push origin HEAD" "$wt"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ -e "$(git -C "$wt" rev-parse --absolute-git-dir)/claude-pre-pr-pass" ] || return 1
  rm -f "$RAN_IN"
  run run_hook_cwd "git push origin HEAD" "$wt"
  [[ "$output" != *'"decision"'* ]] || return 1
  # Both cached now: neither ran again.
  [ ! -e "$RAN_IN" ]
}

# --- round 4 ---

@test "push target: a dry run or deletion negated later is a real push, judged for its source" {
  push_target_setup
  local c
  for c in "git push -n --no-dry-run origin other" \
           "git push origin other -n --no-dry-run" \
           "git push --dry-run --no-dry origin other" \
           "git push -d --no-delete origin other"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    assert_blocked_not_run || { echo "not blocked: $c"; return 1; }
  done
}

@test "push target: a worktree path spelling a forged HEAD line does not vouch for a source" {
  push_target_setup
  local d
  git branch spoof
  d="$PT-a"$'\n'"HEAD $(git rev-parse other)"
  git worktree add -q "$d" spoof
  mkdir -p "$PT-a/scripts"
  printf '%s\n' '#!/bin/bash' 'echo ran >> "$RAN_IN"' 'exit 0' > "$PT-a/scripts/pre-pr.sh"
  chmod +x "$PT-a/scripts/pre-pr.sh"
  run run_hook Bash "git push origin other"
  assert_blocked_not_run
}

@test "push target: a directory recreated at a removed worktree's path does not vouch for a source" {
  push_target_setup
  git worktree add -q "$PT-gone" other
  rm -rf "$PT-gone"
  mkdir -p "$PT-gone/scripts"
  printf '%s\n' '#!/bin/bash' 'echo ran >> "$RAN_IN"' 'exit 0' > "$PT-gone/scripts/pre-pr.sh"
  chmod +x "$PT-gone/scripts/pre-pr.sh"
  run run_hook Bash "git push origin other"
  assert_blocked_not_run
}

@test "push target: a worktree whose path holds a newline is still found for its source" {
  push_target_setup
  git worktree add -q "$PT-w"$'\n'"nl" other
  run run_hook Bash "git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [[ "$(cat "$RAN_IN")" == *$'\n'"nl|"* ]]
}

@test "push target: a project without the script still gates both non-project trees" {
  push_target_setup
  local wt wt2
  git branch third other
  wt=$(pt_worktree wt other)
  wt2=$(pt_worktree wt2 third)
  (cd "$wt2" && echo t > t.txt && git add t.txt && git commit -q -m third)
  git rm -q -r scripts && git commit -q -m noscript
  run run_hook Bash "cd $wt && git push origin third"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$wt" "$wt2")" ]
}

@test "push target: a subdirectory project gates a source's other worktree at the subdirectory" {
  subdir_project_setup
  local wt
  git switch -q -c b2
  echo b > b.txt && git add b.txt && git commit -q -m b2
  git switch -q "$CUR"
  wt=$(pt_worktree wt b2)
  run run_hook Bash "git push origin b2"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO/sub" "$wt/sub")" ]
}

@test "push target: a single-tree failure does not claim other trees passed" {
  push_target_setup
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "git push origin HEAD"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [[ "$output" == *'failed (exit non-zero) — push'* ]] || return 1
  [[ "$output" != *"other tree(s) passed"* ]]
}

@test "push target: a project the command itself pushes is not called the safety net" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "git push origin HEAD && cd $wt && git push origin HEAD"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [[ "$output" == *"(in $(cd "$TMPREPO" && pwd -P))"* ]] || return 1
  [[ "$output" != *"always gated too"* ]]
}

# --- round 5 ---


@test "push target: every negated abbreviation re-enables the source check" {
  push_target_setup
  local n
  for n in --no-dry-run --no-dry-ru --no-dry-r --no-dry- --no-dry --no-dr; do
    rm -f "$RAN_IN"
    run run_hook Bash "git push -n $n origin other"
    assert_blocked_not_run || { echo "not blocked: $n"; return 1; }
  done
  for n in --no-delete --no-delet --no-dele --no-del --no-de; do
    rm -f "$RAN_IN"
    run run_hook Bash "git push -d $n origin other"
    assert_blocked_not_run || { echo "not blocked: $n"; return 1; }
  done
}

@test "push target: every dry-run or delete abbreviation skips the source check" {
  push_target_setup
  local s
  for s in -n --dry-run --dry-ru --dry-r --dry --dr -d --delete --delet --dele --del --de; do
    rm -f "$RAN_IN"
    run run_hook Bash "git push $s origin other"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $s"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ] || { echo "not run: $s"; return 1; }
  done
}

@test "push target: negating one flag leaves the other in force" {
  push_target_setup
  local c
  for c in "git push -n -d --no-delete origin other" "git push -d -n --no-dry-run origin other"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ] || { echo "not run: $c"; return 1; }
  done
}

@test "push target: a prunable entry does not hide a later live worktree" {
  push_target_setup
  local wt
  git worktree add -q --detach "$PT-a" other
  rm -rf "$PT-a"
  wt=$(pt_worktree b other)
  run run_hook Bash "git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$wt")" ]
}

@test "push target: a project gated as a source's other worktree is not called the safety net" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  write_script '#!/bin/bash' 'exit 1'
  run run_hook Bash "cd $wt && git push origin $CUR"
  [[ "$output" == *'"decision":"block"'* ]] || return 1
  [[ "$output" == *"(in $(cd "$TMPREPO" && pwd -P))"* ]] || return 1
  [[ "$output" != *"always gated too"* ]]
}

fake_script() {
  mkdir -p "$1/scripts"
  printf '%s\n' '#!/bin/bash' 'echo fake >> "$RAN_IN"' 'exit 0' > "$1/scripts/pre-pr.sh"
  chmod +x "$1/scripts/pre-pr.sh"
}

@test "push target: a listed path whose gitfile names another worktree at a different HEAD does not vouch" {
  push_target_setup
  local w3
  git branch x
  w3=$(pt_worktree w3 x)
  git worktree add -q --detach "$PT-w1" other
  rm -rf "$PT-w1"; mkdir "$PT-w1"; cp "$w3/.git" "$PT-w1/.git"
  fake_script "$PT-w1"
  run run_hook Bash "git push origin other"
  assert_blocked_not_run
}

@test "push target: a listed path whose gitfile names another repository at the same sha does not vouch" {
  push_target_setup
  git clone -q "$TMPREPO" "$PT-clone"
  git -C "$PT-clone" checkout -q other
  git worktree add -q --detach "$PT-w1" other
  rm -rf "$PT-w1"; mkdir "$PT-w1"
  printf 'gitdir: %s\n' "$PT-clone/.git" > "$PT-w1/.git"
  fake_script "$PT-w1"
  run run_hook Bash "git push origin other"
  assert_blocked_not_run
}

@test "push target: a listed path that is a symlink into a subdirectory of a live worktree is not its toplevel" {
  push_target_setup
  local zz
  git worktree add -q --detach "$PT-zz" other
  git worktree add -q --detach "$PT-aa" other
  rm -rf "$PT-aa"
  mkdir -p "$PT-zz/sub/.git"
  fake_script "$PT-zz/sub"
  ln -s "$PT-zz/sub" "$PT-aa"
  zz=$(cd "$PT-zz" && pwd -P)
  run run_hook Bash "git push origin other"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$TMPREPO" "$zz")" ]
}

@test "push target: a worktree whose admin gitdir points nowhere is skipped as prunable" {
  push_target_setup
  local id
  git worktree add -q --detach "$PT-p" other
  fake_script "$PT-p"
  id=$(basename "$(git -C "$PT-p" rev-parse --git-dir)")
  printf '%s\n' "$PT-nowhere/.git" > "$(git rev-parse --git-common-dir)/worktrees/$id/gitdir"
  run run_hook Bash "git push origin other"
  assert_blocked_not_run
}

@test "push target: a value option's abbreviation takes its value, so a dry-run or delete there is a value" {
  push_target_setup
  local c
  for c in "git push --rep -n origin other" \
           "git push --push-o -d origin other" \
           "git push --receive -n origin other" \
           "git push --ex -n origin other" \
           "git push --recurse-sub -n origin other" \
           "git push -fo -n origin other" \
           "git push -o-n origin other"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    assert_blocked_not_run || { echo "not blocked: $c"; return 1; }
  done
}

@test "push target: a negated value option takes no value, so the next word is the remote" {
  push_target_setup
  local c
  for c in "git push --no-repo origin other" "git push --no-push-option origin other"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    assert_blocked_not_run || { echo "not blocked: $c"; return 1; }
  done
}

@test "push target: a dry run inside a short cluster or after --opt=value skips the source check" {
  push_target_setup
  local c
  for c in "git push -nf origin other" "git push -fd origin other" \
           "git push --repo=x -n origin other" "git push -ox -n origin other"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ] || { echo "not run: $c"; return 1; }
  done
}

@test "push target: an abbreviation of --all, --branches or --mirror is refused" {
  push_target_setup
  local o
  for o in --al --b --branch --m --mir; do
    rm -f "$RAN_IN"
    run run_hook Bash "git push $o origin"
    assert_blocked_not_run || { echo "not blocked: $o"; return 1; }
    [[ "$output" == *"sends every local branch"* ]] || return 1
  done
}

@test "push target: an ambiguous abbreviation is read as neither option" {
  push_target_setup
  local o
  for o in --d --no-d; do
    rm -f "$RAN_IN"
    run run_hook Bash "git push -n $o origin other"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $o"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ] || { echo "not run: $o"; return 1; }
    rm -f "$RAN_IN"
    run run_hook Bash "git push $o origin other"
    assert_blocked_not_run || { echo "not blocked: $o"; return 1; }
  done
}

# --- round 6 ---

@test "push target: every short flag before -o leaves -o its value" {
  push_target_setup
  local c
  for c in -uo -vo -qo -4o -6o -fo; do
    rm -f "$RAN_IN"
    run run_hook Bash "git push $c -n origin other"
    assert_blocked_not_run || { echo "not blocked: $c -n"; return 1; }
  done
  rm -f "$RAN_IN"
  run run_hook Bash "git push -on origin other"
  assert_blocked_not_run
}

@test "push target: --no-all is not a push of every branch" {
  push_target_setup
  run run_hook Bash "git push --no-all origin $CUR"
  [[ "$output" != *"sends every local branch"* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

@test "push target: words after --end-of-options are not options" {
  push_target_setup
  local c
  for c in "git push --end-of-options -d other:refs/heads/x" \
           "git push --end-of-options -n other:refs/heads/x" \
           "git -c remote.-n.url=../bare push --end-of-options -n other:refs/heads/x" \
           "git push --end-of-options -o origin other"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    assert_blocked_not_run || { echo "not blocked: $c"; return 1; }
  done
}

# --- round 7 ---

@test "push target: --end-of-options is not the repository" {
  push_target_setup
  run run_hook Bash "git push --end-of-options origin $CUR"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"decision":"block"'* ]] || return 1
  [ "$(cat "$RAN_IN")" = "$(ran_line "$TMPREPO")" ]
}

# --- a push that plainly concerns other worktrees only ---

@test "push target: a plain push from another worktree does not gate the project dir" {
  push_target_setup
  local wt c
  wt=$(pt_worktree wt other)
  local -a cmds=(
    "cd $wt && git push -u origin other"
    "cd $wt || exit 1
timeout 90 git push -u origin other || exit 1
timeout 90 gh pr create --base main --head other --title 'a (b)' --body-file /tmp/b.md
timeout 60 gh pr view other --json number,state"
    "cd $wt; git status; rtk git push origin HEAD 2>&1 | tail -3"
    "cd $wt 2>/dev/null && git push --force-with-lease origin other"
    "git -C $wt push origin other && echo pushed"
  )
  for c in "${cmds[@]}"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    [ "$(cat "$RAN_IN")" = "$(ran_line "$wt")" ] || { echo "trees: $c"; return 1; }
  done
}

@test "push target: the project dir stays gated when any word of the command is not plain" {
  push_target_setup
  local wt c
  wt=$(pt_worktree wt other)
  mkdir "$PT-plain"
  local -a cmds=(
    # the cd may not have happened, or not in this shell
    "true && cd $wt ; git push origin HEAD"
    "cd $wt | true ; git -C $wt push origin other"
    "cd $wt & git -C $wt push origin other"
    "(cd $wt) ; git -C $wt push origin other"
    "cd $wt $wt ; git -C $wt push origin other"
    "cd -- $wt && git push origin other"
    "cd $wt && cd $TMPREPO && git push origin HEAD"
    # another command may push
    "cd $wt && git push origin other && ./release.sh"
    "cd $wt && git push origin other && sh -c 'git -C $TMPREPO push'"
    "cd $wt && git push origin other && make -C $TMPREPO push"
    "cd $wt && git push origin other && git -c alias.x=!y x"
    "cd $wt && git push origin other && git publish"
    "cd $wt && git push origin other && gh alias set x y"
    "cd $wt && git push origin other && echo \$(git -C $TMPREPO push)"
    "cd $wt && git push origin other && echo \`git -C $TMPREPO push\`"
    "cd $wt && git push origin other && git -C $TMPREPO push origin $CUR"
    "cd $wt && git push origin other > \"\$(git -C $TMPREPO push)\""
    "cd $wt && git push origin other && cat <<EOF
x
EOF"
    # the push may not be the one that was read
    "cd $wt && git push"
    "cd $wt && git push origin"
    "cd $wt && git push --tags origin other"
    "cd $wt && git push --follow-tags origin other"
    "cd $wt && git push origin :gone"
    "cd $wt && git push origin no-such-branch"
    "cd $wt && git push {--tags,origin} other"
    "cd $wt && GIT_TRACE=1 git push origin other"
    "cd $wt && timeout -k 5 90 git push origin other"
    "cd $wt && git push origin other && git -C $PT-plain push origin other"
    "git push origin other"
    "gh pr create --head other --title t --body b"
  )
  for c in "${cmds[@]}"; do
    rm -f "$RAN_IN"
    run run_hook Bash "$c"
    [[ "$output" != *'"decision"'* ]] || { echo "blocked: $c"; return 1; }
    grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN" || { echo "project not gated: $c"; return 1; }
  done
}

@test "push target: a git environment already set keeps the project dir gated" {
  push_target_setup
  local wt
  wt=$(pt_worktree wt other)
  GIT_DIR="$TMPREPO/.git" run run_hook Bash "cd $wt && git push origin HEAD"
  grep -qxF "$(ran_line "$TMPREPO")" "$RAN_IN"
}

@test "push target: the start tree stays gated when only another worktree is pushed" {
  push_target_setup
  local wt third
  wt=$(pt_worktree wt other)
  git branch third
  third=$(pt_worktree third third)
  run run_hook_cwd "cd $wt && git push origin other" "$third"
  [[ "$output" != *'"decision"'* ]] || return 1
  [ "$(sort "$RAN_IN")" = "$(ran_set "$third" "$wt")" ]
}

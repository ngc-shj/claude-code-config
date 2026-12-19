#!/bin/bash
# PreToolUse hook: block wait loops that poll for a process by its command line.
# Triggered by two incidents (7 h each) where a background watcher ran
# `while pgrep -f 'check-selftest monitorhost'; do sleep 30; done`: pgrep -f
# matches full argv, and the watcher's own shell carries the pattern in its
# argv, so the loop waited on itself forever and the follow-up step never ran.
# `ps ... | grep NAME` has the same flaw (the grep, and the shell running the
# loop, both carry NAME). Best-effort tripwire: it matches the loop keyword
# and the self-matching probe anywhere in one command string.

set -euo pipefail

INPUT=$(cat)

# Unit Separator split, as in block-destructive-docker.sh.
PARSED=$(echo "$INPUT" | jq -rj '(.tool_name // ""), "\u001f", (.tool_input.command // "")')
TOOL_NAME="${PARSED%%$'\x1f'*}"
COMMAND="${PARSED#*$'\x1f'}"

if [ "$TOOL_NAME" != "Bash" ] || [ -z "$COMMAND" ]; then
  exit 0
fi

LOOP_REGEX='(^|[^[:alnum:]_])(while|until)[[:space:]]'
# pgrep with -f in any short-flag cluster (-f, -af, -u dev -f), or --full,
# before the command ends; `ps` piped into grep. Both anchor on a word start
# so `steps | grep` is not read as `ps`.
PROBE_REGEX='(^|[^[:alnum:]_-])((pgrep[^;|&]*[[:space:]](-[[:alnum:]]*f[[:alnum:]]*|--full)([[:space:]]|$))|(ps[[:space:]][^|]*\|[[:space:]]*grep))'

if echo "$COMMAND" | grep -qE "$LOOP_REGEX" && echo "$COMMAND" | grep -qE "$PROBE_REGEX"; then
  REASON='Blocked: a while/until loop polls for a process by command line (`pgrep -f` or `ps | grep`). The loop'"'"'s own shell carries the pattern in its argv, so the probe can match the watcher itself and the wait never ends (this cost two 7-hour stalls). Wait on something that cannot match the watcher instead: the PID (`while kill -0 "$PID" 2>/dev/null; do sleep 30; done`, PID taken from `pgrep -f ... | grep -v $$` once, before the loop, and checked to be the intended process), a completion marker the job writes (e.g. `until grep -q "^rc=" job.log; do ...`), or `pgrep -x` on the process name. Give the wait a deadline that prints when it expires. If the pattern only appears as text (a heredoc, a commit message), write that text to a file and pass the file instead.'
  printf '{"decision":"block","reason":%s}\n' "$(printf '%s' "$REASON" | jq -Rs .)"
  exit 0
fi

exit 0

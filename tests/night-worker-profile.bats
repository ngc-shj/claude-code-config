#!/usr/bin/env bats
# The night-worker profile is the only thing between an unattended claude -p
# and the owner's credentials and remotes. These pin what it must keep closed.

PROFILE="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)/profiles/night-worker.json"

denies() { jq -e --arg r "$1" '.permissions.deny | index($r)' "$PROFILE" >/dev/null; }

@test "night-worker: never asks, so anything not allowed is refused" {
  [ "$(jq -r '.permissions.defaultMode' "$PROFILE")" = "dontAsk" ]
}

@test "night-worker: the sandbox is on, fails closed, and cannot be bypassed" {
  [ "$(jq -r '.sandbox.enabled' "$PROFILE")" = "true" ]
  [ "$(jq -r '.sandbox.failIfUnavailable' "$PROFILE")" = "true" ]
  [ "$(jq -r '.sandbox.allowUnsandboxedCommands' "$PROFILE")" = "false" ]
}

@test "night-worker: cannot push, reach GitHub, or open a remote shell" {
  denies 'Bash(git push*)'
  denies 'Bash(git remote*)'
  denies 'Bash(gh *)'
  denies 'Bash(ssh *)'
  denies 'Bash(curl *)'
  denies 'WebFetch'
}

@test "night-worker: cannot plant git hooks that a later push would run" {
  denies 'Edit(~/my-agent-work/**/.git/**)'
}

@test "night-worker: credentials and other checkouts are unreadable to tools and commands" {
  for path in '~/.ssh' '~/.config' '~/.claude' '~/ghq' '~/Library/Keychains'; do
    denies "Read($path/**)"
    jq -e --arg p "$path" '.sandbox.filesystem.denyRead | index($p)' "$PROFILE" >/dev/null
  done
}

@test "night-worker: the network is open only to the npm registry" {
  [ "$(jq -c '.sandbox.network.allowedDomains' "$PROFILE")" = '["registry.npmjs.org"]' ]
}

@test "night-worker: writes are confined to the work area and tool caches" {
  [ "$(jq -c '.sandbox.filesystem.allowWrite' "$PROFILE")" = '["~/my-agent-work","~/.npm","~/.cache"]' ]
  [ "$(jq -c '.permissions.allow' "$PROFILE")" = '["Read(~/my-agent-work/**)","Edit(~/my-agent-work/**)","Bash"]' ]
}

@test "night-worker: commands run whatever their shape, so the sandbox is what confines them" {
  # dontAsk refuses what Claude Code cannot parse (a for loop, a heredoc) even
  # sandboxed; with Bash allowed, the sandbox and the deny patterns decide.
  jq -e '.permissions.allow | index("Bash")' "$PROFILE" >/dev/null
  [ "$(jq -r '.sandbox.autoAllowBashIfSandboxed' "$PROFILE")" = "true" ]
}

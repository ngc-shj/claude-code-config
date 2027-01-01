#!/bin/bash
# PreToolUse hook: gate `git push` / `gh pr create` on the project's
# pre-PR script.
#
# Rationale: the /triangulate skill runs lint / test / build explicitly,
# but a project's `scripts/pre-pr.sh` often bundles repo-specific gates
# beyond that (forbidden-pattern greps, count checks, license-header
# validation, etc.). When the skill skips this script, CI-only failures
# leak through to push round and cost an iteration.
#
# Behavior:
#   - Fires only on Bash commands matching `git push` or `gh pr create`.
#   - Locates the project root via $CLAUDE_PROJECT_DIR (set by the harness),
#     falling back to `git rev-parse --show-toplevel` only when the env
#     var is unset. Falling back to git-cwd alone is a fail-open hole
#     when the user has `cd`'d into a non-repo directory before push.
#   - When `<repo>/scripts/pre-pr.sh` exists and is executable, runs the
#     script from the repo root.
#   - Pass: no stdout, exit 0 — no decision, so the harness's own permission
#     check still decides; an explicit approve decision would bypass it.
#   - Fail: block with the captured output (tail-limited) in the reason.
#   - No script present: pass, as above (no-op for projects without the convention).
#
# Pass-cache (OPT-IN): a successful run's source-state fingerprint is
# recorded to a file inside the repo's git dir. A later invocation against
# a byte-identical state within TTL skips re-running the script entirely
# (stderr breadcrumb explains the skip). This is what lets the /triangulate
# skill's direct `run`-mode invocation, `git push`, and `gh pr create`
# collapse into a single execution when nothing changed between them.
#   - OPT-IN (external security review, 2026-07-17): an arbitrary
#     scripts/pre-pr.sh may read inputs the tree fingerprint cannot see
#     (ignored files like .env / generated gate state, dependencies,
#     environment). Caching is therefore OFF by default; it activates only
#     when (a) PRE_PR_CACHE_TTL is exported as a positive integer, or
#     (b) any of three declaration sources is present, which enables the
#     default TTL 3600. The declaration sources are UNIONED — each only
#     ADDS fingerprint inputs, so combining them can only narrow the gate:
#       * scripts/pre-pr.cache-paths — TEAM declaration, committed to the
#         worktree and shared with all contributors;
#       * <git-common-dir>/pre-pr.cache-paths — PERSONAL declaration inside
#         the repo's git dir (git-managed-out, no .gitignore care, spans
#         linked worktrees);
#       * exported PRE_PR_CACHE_EXTRA_PATHS — transient.
#     Each file/var holds one repo-relative path per line (may name ignored
#     files; empty = "gate reads tree only"). Opting in asserts the gate's
#     inputs are covered by tree + declared extras.
#   - Fingerprint = sha256 over HEAD sha + one type-tagged line per path
#     (every tracked path, every untracked non-ignored path, every
#     declared extra path): regular files contribute exec-bit + REAL
#     worktree byte hash (never git's clean/textconv-filtered view, which
#     can hide worktree changes), symlinks contribute their target string
#     WITHOUT being followed (a hostile symlink to /dev/zero cannot hang
#     the hook), missing paths a deletion marker. A DIRECTORY (a declared
#     path that is a dir, or a submodule gitlink) aborts fingerprinting —
#     its contents are not recursively hashed, so caching a repo whose gate
#     reads inside a submodule or declared directory would be a stale-skip
#     bypass; failing closed (no fingerprint -> full run) is the safe
#     direction. A FIFO / socket / device likewise aborts: a type marker
#     cannot represent its dynamic content or a type swap a gate would
#     react to, and reading one can block. Regular files above
#     PRE_PR_CACHE_MAX_FILE_BYTES (default 100 MiB) also abort. Any failure
#     yields no fingerprint, which is always treated as a cache miss (full
#     run) — the cache can only narrow the gate, never widen it.
#   - Cache file: `$(git rev-parse --absolute-git-dir)/claude-pre-pr-pass`,
#     one line `<sha256-hex> <epoch-seconds>`, written atomically
#     (mktemp in the same dir + mv). Only trusted (regular, non-symlink,
#     owned by the current user) cache files are honored.
#   - PRE_PR_CACHE_TTL (seconds): freshness window when opted in.
#     Effective TTL is capped at 86400 (24h). TTL=0 disables both skip
#     and record. A malformed value is treated as unset (stderr note) and
#     falls back to the declaration-dependent default.
#   - Recording only happens when the fingerprint computed AFTER a passing
#     run equals the one computed BEFORE it (mutation guard) — pre-pr
#     scripts that run formatters/codegen and leave the tree different are
#     never cached, since the mutated tree itself was never validated.
#   - `check-pre-pr.sh run`: a direct-invocation entry point (used by the
#     /triangulate skill) that resolves the repo root the same way as hook
#     mode, participates in the same cache, and streams scripts/pre-pr.sh's
#     stdout/stderr straight through with no pipe or capture, exiting with
#     the script's own status (R44 exit-status integrity).
#
# Escape hatches:
#   - Set `SKIP_PRE_PR_GATE=1` in the env to bypass for a single session.
#     A stderr breadcrumb fires on every bypass so the operator notices an
#     accidentally-persistent export (e.g., in ~/.bashrc). Checked ahead of
#     all cache logic in both entry modes.
#   - `PRE_PR_CACHE_TTL=0` forces a run even against an identical tree.
#   - Disable globally by removing the hook entry from settings.json.
#
# Intentionally NOT gated:
#   - `git push --force` / `-f` family — already denied earlier by
#     block-vcs-history-rewrite.sh + permissions.deny.
#   - `git push --force-with-lease` / `--force-if-includes` — these still
#     push and DO trigger this gate (the safer-alternative semantics do
#     not exempt them from pre-PR validation).
#
# Timeout: registered at 3600s in settings.json. The hook itself has no
# internal timeout — pre-pr.sh aggregate scripts routinely run for minutes
# (full lint + test + build + repo-specific gates). 3600s is sized for
# the worst-case full run on a slow machine, twice: a push from a linked
# worktree gates that tree and the project directory in turn. A hung script
# (interactive prompt slipped past </dev/null, network stall) will still wait
# the full budget. If your project's pre-pr.sh is short, this is overhead-free.
# The registration also carries `onFailure: "block"`: without it Claude Code
# lets the tool call proceed when a hook times out, so a gate that ran past
# the budget waved the push through unvalidated.
#
# Secrets warning: combined stdout+stderr of pre-pr.sh is captured into
# the block reason that appears in the Claude Code conversation
# transcript. Authors of scripts/pre-pr.sh MUST avoid `set -x`, `env`
# dumps, and echoing secret-bearing tokens on failure paths — the
# transcript may be shared via /bug reports or session exports.

set -euo pipefail

# An inherited CDPATH makes every relative `cd` below search it, and with a `.`
# entry print the directory it lands in, which corrupts the paths captured by
# $(...). The hook's own cds must be plain. The replay still needs to know the
# value the command's shell will search, so keep it for that.
INHERITED_CDPATH="${CDPATH:-}"
unset CDPATH

# --- shared: fingerprint + cache (used by both hook mode and `run` mode) ---

# _cache_max_file_bytes -> stdout: per-file size cap for fingerprint
# hashing. A regular file above the cap aborts fingerprinting (no
# fingerprint -> full run), bounding worst-case hook latency against huge
# build artifacts. Env override exists primarily as a test seam.
_cache_max_file_bytes() {
  local raw="${PRE_PR_CACHE_MAX_FILE_BYTES:-104857600}"
  [[ "$raw" =~ ^[0-9]+$ ]] || raw=104857600
  printf '%s' "$((10#$raw))"
}

# _hash_path <./path>
# Emit one NUL-framed fingerprint record for a path, lstat-first, or fail
# closed (return non-zero -> caller aborts the whole fingerprint -> full
# run) for anything whose state a marker cannot faithfully capture:
#   - symlink -> `L` record: target STRING, NEVER followed (a hostile
#     symlink to /dev/zero must not hang the hook).
#   - directory (incl. submodule gitlink) -> FAIL CLOSED: contents are not
#     recursively hashed, so caching would hide changes under it.
#   - regular file -> `F` record: exec-bit + content hash (files above the
#     size cap fail closed).
#   - missing path (tracked-but-deleted, or a declared extra that does not
#     exist) -> `D` record, so its appearance/disappearance changes the
#     fingerprint.
#   - FIFO / socket / device -> FAIL CLOSED: a marker cannot represent
#     dynamic content or a type swap a gate inspects (`[ -p ]`/`[ -S ]`),
#     and opening one to hash could block. No `O` record is ever emitted.
# Paths are `./`-prefixed by the caller: a bare dash-prefixed name
# (`--help`) would be parsed as a sha256sum option and a file literally
# named `-` would be read as stdin — either way that content would
# silently drop out of the fingerprint.
# Record grammar: every record is NUL-framed — a type tag and each field
# terminated by NUL. Paths and symlink targets CANNOT contain NUL, so no
# field can forge a delimiter and the listing is injective (round-6
# finding: with newline-delimited records, a symlink target containing
# "\nL ./c\td" forged a whole record and collided two distinct states
# into one fingerprint → stale skip). NUL framing makes that collision
# unconstructible. Callers must stream this straight into the hasher —
# bash command substitution DROPS NUL bytes and would collapse the frame.
_hash_path() {
  local p="$1" target size xbit content_hash
  if [ -L "$p" ]; then
    target=$(readlink -- "$p") || return 1
    printf 'L\0%s\0%s\0' "$p" "$target"
  elif [ -d "$p" ]; then
    # A directory (a declared path that is a dir, or a submodule gitlink
    # which appears as a dir in the worktree) whose CONTENTS are not
    # recursively hashed would let changes under it slip past the
    # fingerprint entirely — a stale-skip bypass. We deliberately do NOT
    # recurse here (a submodule is its own repo with its own ignore rules,
    # dirty/untracked state, and nested submodules — enumerating it
    # correctly is a second fingerprint engine). Instead fail closed: no
    # fingerprint -> full run. A repo whose pre-PR gate reads inside a
    # submodule or a declared directory simply does not get caching, which
    # is the safe direction. (git ls-files never yields a plain tracked
    # directory, only gitlinks; declared-path directories are the other
    # source.)
    return 1
  elif [ -f "$p" ]; then
    size=$(wc -c <"$p" 2>/dev/null) || return 1
    [ "$size" -le "$(_cache_max_file_bytes)" ] || return 1
    xbit='-'
    [ -x "$p" ] && xbit='x'
    content_hash=$(sha256sum -- "$p") || return 1
    printf 'F\0%s\0%s\0%s\0' "$xbit" "${content_hash%% *}" "$p"
  elif [ ! -e "$p" ]; then
    printf 'D\0%s\0' "$p"
  else
    # Special file (FIFO / socket / block or char device). A single type
    # marker cannot represent its dynamic state — a FIFO's or device's
    # readable content, or a type swap (FIFO -> socket) that a gate
    # inspecting `[ -p ]` / `[ -S ]` would react to. Fail closed: abort
    # fingerprinting -> full run, so a gate that reads a special file is
    # never cached. (Opening it to hash is also unsafe: a FIFO/device read
    # can block indefinitely — the same hang class the symlink non-follow
    # guard avoids.)
    return 1
  fi
}

# _personal_decl_file <repo_root>
# stdout: absolute path to the per-repo PERSONAL declaration file, inside
# the repo's shared git dir; non-zero exit when the git dir cannot be
# resolved. Uses --git-common-dir (not --absolute-git-dir) so a single
# personal declaration applies to the whole repo including all linked
# worktrees, not just the worktree the push happens from.
_personal_decl_file() {
  local repo_root="$1" common_dir
  common_dir=$(git -C "$repo_root" rev-parse --git-common-dir 2>/dev/null) || return 1
  # --git-common-dir may be relative to repo_root (e.g. ".git"); resolve it.
  case "$common_dir" in
    /*) : ;;
    *) common_dir="$repo_root/$common_dir" ;;
  esac
  printf '%s/pre-pr.cache-paths' "$common_dir"
}

# _declared_extra_paths_z <repo_root>
# Emit declared extra fingerprint inputs, NUL-separated. Three declaration
# sources, UNIONED (each only ADDS fingerprint inputs, never removes any,
# so combining them can only narrow the gate — never widen it):
#   - <repo_root>/scripts/pre-pr.cache-paths — TEAM declaration, committed
#     to the worktree and shared with all contributors.
#   - <git-common-dir>/pre-pr.cache-paths — PERSONAL declaration, inside
#     the repo's git dir: git-managed-out, no .gitignore care, per-repo
#     (spans linked worktrees). Lets an individual opt in without touching
#     the tracked tree.
#   - PRE_PR_CACHE_EXTRA_PATHS env — transient, newline-separated.
# Each file is one repo-relative path per line; blank lines and #-comments
# skipped. Paths may name IGNORED files (.env, generated state, scanner
# DBs) — that is the point: the project/user declares what its pre-PR gate
# reads beyond the tree. Entries are LITERAL paths — no glob expansion. A
# `secrets/*.env` entry matches nothing and would silently under-cover the
# files it was meant to protect, so a nonexistent entry containing glob
# metacharacters gets a stderr warning. Declarations are same-trust as
# scripts/pre-pr.sh itself (repo content / git dir / operator env).
#
# FAIL CLOSED on an unreadable declaration (external security review,
# 2026-07-18): a declaration file that exists but cannot be read (mode 000,
# I/O error) MUST NOT be silently treated as an empty declaration — that
# would drop its declared paths from the fingerprint and re-open the exact
# stale-skip bypass the declaration exists to close. Any read failure exits
# non-zero, which propagates through compute_fingerprint's `&&` chain (and
# `set -o pipefail`) to abort the whole fingerprint -> full run.
#
# The declaration file ITSELF is read lstat-first, mirroring _hash_path
# (external security review round 2, 2026-07-18): a declaration that is a
# symlink (e.g. to /dev/zero), FIFO, socket, device, or directory would
# hang or misbehave under a blind `cat` — and this runs inside
# compute_fingerprint BEFORE any cache-off short-circuit, so the _cache_
# declared -f/-r check cannot prevent it. Only a regular, non-symlink,
# readable file within the size cap is `cat`'d; anything else fails closed.

# _usable_decl_file <path>
# Exit 0 iff <path> is a plain regular file (NOT a symlink — checked first
# so a symlink is never followed) that is readable. This is the single
# predicate both the opt-in check (_cache_declared) and the content read
# (_cat_decl_file) key off, so they never disagree about what counts as a
# valid declaration: a symlink/FIFO/socket/device/directory declaration is
# neither a valid opt-in nor something we open.
_usable_decl_file() {
  local f="$1"
  [ -L "$f" ] && return 1          # never follow a symlink declaration
  [ -f "$f" ] || return 1          # regular file only (excludes FIFO/dir/dev)
  [ -r "$f" ]                      # readable
}

# _cat_decl_file <path>
# Emit the declaration file's contents iff it is usable (see
# _usable_decl_file) and within the size cap. Otherwise return non-zero
# WITHOUT opening it, so a symlink/FIFO/socket/device/directory/oversized
# declaration aborts the fingerprint instead of hanging or silently
# contributing nothing.
_cat_decl_file() {
  local f="$1" size
  _usable_decl_file "$f" || return 1
  size=$(wc -c <"$f" 2>/dev/null) || return 1
  [ "$size" -le "$(_cache_max_file_bytes)" ] || return 1
  cat -- "$f"
}

_declared_extra_paths_z() {
  local repo_root="$1" line personal team
  team="$repo_root/scripts/pre-pr.cache-paths"
  personal=$(_personal_decl_file "$repo_root" 2>/dev/null || true)
  {
    if [ -e "$team" ] || [ -L "$team" ]; then
      _cat_decl_file "$team" || return 1
      printf '\n'
    fi
    if [ -n "$personal" ] && { [ -e "$personal" ] || [ -L "$personal" ]; }; then
      _cat_decl_file "$personal" || return 1
      printf '\n'
    fi
    if [ -n "${PRE_PR_CACHE_EXTRA_PATHS:-}" ]; then
      printf '%s\n' "$PRE_PR_CACHE_EXTRA_PATHS"
    fi
  } | while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in
      *[\*\?\[]*)
        if [ ! -e "$repo_root/$line" ] && [ ! -L "$repo_root/$line" ]; then
          printf 'check-pre-pr: declared cache path %s does not exist — entries are literal paths, globs are not expanded\n' "$line" >&2
        fi
        ;;
    esac
    printf '%s\0' "$line"
  done
}

# _cache_declared <repo_root>
# Exit 0 iff the project or operator declared cache inputs via any of the
# three sources. An empty file or empty PRE_PR_CACHE_EXTRA_PATHS is a valid
# declaration meaning "my pre-PR gate reads nothing beyond the tracked +
# untracked tree". A declaration that EXISTS but is not a usable regular
# readable file (unreadable mode 000, or a symlink / FIFO / socket / device
# / directory) is NOT a valid opt-in — treating it as one would enable the
# cache while _declared_extra_paths_z fails closed on its contents. The
# SAME _usable_decl_file predicate gates both opt-in and fingerprint, so
# they never disagree; such a declaration reads as cache-OFF (gate runs).
_cache_declared() {
  # Assign `team` on its own line: a single `local a=$1 b=$a/...` statement
  # evaluates b's initializer before a is bound, tripping `set -u`.
  local repo_root="$1" personal team
  team="$repo_root/scripts/pre-pr.cache-paths"
  [ -n "${PRE_PR_CACHE_EXTRA_PATHS+x}" ] && return 0
  _usable_decl_file "$team" && return 0
  personal=$(_personal_decl_file "$repo_root" 2>/dev/null || true)
  [ -n "$personal" ] && _usable_decl_file "$personal" && return 0
  return 1
}

# compute_fingerprint <repo_root>
# stdout: 64-char lowercase hex sha256 on success; empty + non-zero exit on
# any failure (not a repo, unborn HEAD, unreadable/oversized file, etc).
# Callers MUST guard the call (`fp=$(compute_fingerprint "$ROOT") || fp=""`)
# since this runs under `set -euo pipefail`.
#
# Real-content fingerprint (external security review, 2026-07-17): `git
# diff` output passes through .gitattributes clean/textconv filters, which
# can hide worktree changes the filters normalize away — while pre-pr.sh
# reads the REAL worktree bytes. Tracked paths are therefore hashed from
# their actual worktree state (bytes + exec bit + type + symlink target),
# never from git's filtered view. Inputs: HEAD sha, every tracked path,
# every untracked non-ignored path, every declared extra path.
compute_fingerprint() {
  local repo_root="$1" head_sha fp
  head_sha=$(git -C "$repo_root" rev-parse HEAD 2>/dev/null) || return 1
  # The hashing loop runs with cwd = repo_root regardless of the caller's
  # own cwd (I1-2: output depends only on repo content). sort -zu merges
  # the three NUL-separated sources deterministically and drops duplicate
  # paths (a declared extra that is also tracked hashes once). The
  # NUL-framed records stream STRAIGHT into sha256sum — they must never
  # pass through a command substitution, which drops NUL bytes and would
  # collapse the injective framing (see _hash_path).
  fp=$(
    { printf '%s\0' "$head_sha"
      { git -C "$repo_root" ls-files -z 2>/dev/null \
          && git -C "$repo_root" ls-files --others --exclude-standard -z 2>/dev/null \
          && _declared_extra_paths_z "$repo_root"; } \
        | LC_ALL=C sort -zu \
        | (cd "$repo_root" && while IFS= read -r -d '' f; do
            _hash_path "./$f" || exit 1
          done)
    } | sha256sum | awk '{print $1}'
  ) || return 1
  printf '%s' "$fp"
}

# cache_path <repo_root>
# stdout: absolute path to the cache file inside the worktree's git dir;
# non-zero exit when the git dir cannot be resolved.
cache_path() {
  local repo_root="$1" git_dir
  git_dir=$(git -C "$repo_root" rev-parse --absolute-git-dir 2>/dev/null) || return 1
  printf '%s/claude-pre-pr-pass' "$git_dir"
}

# _cache_ttl <repo_root> -> stdout: effective TTL (base-10 normalized,
# capped at 86400).
#
# Opt-in model (external security review, 2026-07-17): an arbitrary
# scripts/pre-pr.sh may read inputs the tree fingerprint cannot see —
# ignored files (.env, generated gate state, scanner DBs), installed
# dependencies, environment. Caching therefore activates only on explicit
# opt-in:
#   - PRE_PR_CACHE_TTL set to a positive integer (operator opt-in), or
#   - a declaration exists (team scripts/pre-pr.cache-paths, personal
#     <git-common-dir>/pre-pr.cache-paths, or exported
#     PRE_PR_CACHE_EXTRA_PATHS, any possibly empty) -> default 3600.
# Otherwise TTL is 0 and the gate always runs. Opting in asserts the
# gate's inputs are covered by tree + declared extras. Malformed
# PRE_PR_CACHE_TTL is treated as unset (stderr note), which falls back to
# the declaration-dependent default — never a wider window than intended.
_cache_ttl() {
  local repo_root="$1" raw="${PRE_PR_CACHE_TTL:-}" ttl=''
  if [ -n "$raw" ]; then
    if [[ "$raw" =~ ^[0-9]+$ ]]; then
      # Base-10 normalize immediately: the regex accepts leading zeros
      # (e.g. "08"), which bash treats as invalid base-8 literals in
      # arithmetic/[[ ]] contexts and would abort the hook under `set -e`.
      ttl=$((10#$raw))
    else
      printf 'check-pre-pr: PRE_PR_CACHE_TTL='\''%s'\'' is not a non-negative integer; treating as unset\n' "$raw" >&2
    fi
  fi
  if [ -z "$ttl" ]; then
    if _cache_declared "$repo_root"; then
      ttl=3600
    else
      ttl=0
    fi
  fi
  if [ "$ttl" -gt 86400 ]; then
    ttl=86400
  fi
  printf '%s' "$ttl"
}

# cache_fresh <repo_root> <fingerprint>
# Exit 0 iff a trusted cache entry matches the fingerprint and its age is
# within TTL; exit 1 otherwise (missing, malformed, symlink, foreign-owned,
# mismatched, expired, future-dated, or TTL=0). On success, exports the
# validated age in CACHE_HIT_AGE so callers never re-read the cache file
# (a second read could race a concurrent replace and feed non-numeric data
# into arithmetic, crashing the hook under `set -e`).
CACHE_HIT_AGE=""
cache_fresh() {
  local repo_root="$1" fingerprint="$2" path ttl now line entry_fp entry_stamp age

  ttl=$(_cache_ttl "$repo_root")
  [ "$ttl" -gt 0 ] || return 1

  path=$(cache_path "$repo_root") || return 1
  [ -f "$path" ] || return 1
  [ -L "$path" ] && return 1
  [ -O "$path" ] || return 1

  line=$(head -n 1 "$path" 2>/dev/null) || return 1
  [[ "$line" =~ ^[0-9a-f]{64}\ [0-9]+$ ]] || return 1
  entry_fp="${line%% *}"
  entry_stamp="${line#* }"
  [ "$entry_fp" = "$fingerprint" ] || return 1

  now=$(date +%s)
  [ "$entry_stamp" -le "$now" ] || return 1
  age=$((now - entry_stamp))
  [ "$age" -le "$ttl" ] || return 1

  CACHE_HIT_AGE="$age"
  return 0
}

# cache_record <repo_root> <fingerprint>
# Best-effort atomic write of `<fingerprint> <now>`; any failure is a
# silent no-op (recording is an optimization, never allowed to crash the
# hook). No-op when TTL=0.
cache_record() {
  local repo_root="$1" fingerprint="$2" path dir tmp ttl
  ttl=$(_cache_ttl "$repo_root") || return 0
  [ "$ttl" -gt 0 ] || return 0
  path=$(cache_path "$repo_root" 2>/dev/null) || return 0
  dir=$(dirname "$path") || return 0
  tmp=$(mktemp "$dir/.claude-pre-pr-pass.XXXXXX" 2>/dev/null) || return 0
  if ! printf '%s %s\n' "$fingerprint" "$(date +%s)" >"$tmp" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null || true
    return 0
  fi
  mv "$tmp" "$path" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
  return 0
}

# cache_breadcrumb <age>
# Shared stderr note emitted on every skip (hook mode and run mode).
cache_breadcrumb() {
  printf 'check-pre-pr: scripts/pre-pr.sh already passed for identical source state (%ss ago; PRE_PR_CACHE_TTL=0 to force) — skipping\n' "$1" >&2
}

# --- direct mode: `check-pre-pr.sh run` ---

run_direct() {
  if [ "${SKIP_PRE_PR_GATE:-0}" = "1" ]; then
    printf 'check-pre-pr: SKIP_PRE_PR_GATE=1 — bypassing scripts/pre-pr.sh gate\n' >&2
    exit 0
  fi

  local repo_root
  repo_root="${CLAUDE_PROJECT_DIR:-}"
  if [ -z "$repo_root" ]; then
    repo_root=$(git rev-parse --show-toplevel 2>/dev/null || true)
  fi
  if [ -z "$repo_root" ]; then
    printf 'check-pre-pr: could not resolve repo root — gate not run\n' >&2
    exit 2
  fi
  # Run from another worktree of the same repository: verify that worktree
  # (at the project's subdirectory), the tree a push from here sends (see
  # resolve_push_target). A worktree without the project's script fails
  # loudly, as the hook does, rather than reporting nothing to run.
  local here_top root_p here
  root_p=$(cd "$repo_root" 2>/dev/null && pwd -P) || root_p="$repo_root"
  here_top=$(_same_repo_toplevel "$PWD" "$root_p") || here_top=""
  here="$here_top$(_project_prefix "$root_p")"
  if [ -n "$here_top" ] && [ "$here" != "$root_p" ]; then
    printf 'check-pre-pr: running in worktree %s instead of %s\n' "$here" "$repo_root" >&2
    if [ -x "$repo_root/scripts/pre-pr.sh" ] && [ ! -x "$here/scripts/pre-pr.sh" ]; then
      printf 'check-pre-pr: %s has no executable scripts/pre-pr.sh although %s has one — gate not run\n' "$here" "$repo_root" >&2
      exit 2
    fi
    repo_root="$here"
  fi

  local script="$repo_root/scripts/pre-pr.sh"
  if [ ! -x "$script" ]; then
    printf 'check-pre-pr: no scripts/pre-pr.sh at %s — nothing to run\n' "$script" >&2
    exit 0
  fi

  # Skip the (whole-tree) fingerprint computation entirely when caching is
  # not opted in — the default-off path must add no per-push cost.
  local fp_pre=""
  if [ "$(_cache_ttl "$repo_root")" -gt 0 ]; then
    fp_pre=$(compute_fingerprint "$repo_root") || fp_pre=""
  fi
  if [ -n "$fp_pre" ] && cache_fresh "$repo_root" "$fp_pre"; then
    cache_breadcrumb "$CACHE_HIT_AGE"
    exit 0
  fi

  # Guarded `if` so a failing script does not trip `set -e` before the
  # explicit status handling below — the wrapper's exit status must be the
  # script's own via the deliberate `exit "$status"` path, not an errexit
  # side effect.
  local status=0
  if (cd "$repo_root" && bash "$script" </dev/null); then
    status=0
  else
    status=$?
  fi

  if [ "$status" -eq 0 ]; then
    # Guarded so nothing here can alter the exit status or crash the
    # wrapper under `set -euo pipefail` — e.g. the script deleting `.git`
    # during its own run must still yield the script's exit 0 (T16).
    local fp_post=""
    fp_post=$(compute_fingerprint "$repo_root" 2>/dev/null) || fp_post=""
    if [ -n "$fp_pre" ] && [ -n "$fp_post" ] && [ "$fp_pre" = "$fp_post" ]; then
      cache_record "$repo_root" "$fp_post" || true
    fi
  fi

  exit "$status"
}

# --- push target: which checked-out trees must pre-pr.sh verify? ---
#
# pre-pr.sh runs against a checked-out tree, so it only vouches for the commit
# that tree has at HEAD. The hook used to run it in $CLAUDE_PROJECT_DIR
# whatever the command pushed, so a push from another worktree, or of another
# branch, was gated on a tree it never shipped.
#
# The tree the command starts in is ALWAYS gated, and so is the project
# directory unless _pushes_only_elsewhere can show the command does not push it.
# No reading of the command text knows in general what the shell will do with
# it — control flow, aliases, CDPATH, zsh's two-argument cd, an environment
# that relocates git — so whatever the replay below finds is only ever ADDED.
# The one exception takes the opposite approach: it accepts a few plain shapes
# whose every word it knows, and anything else keeps the project directory.
#
# resolve_push_target reads the command with a quote-aware tokenizer (never
# evaluated) and replays its cds, pushds and git -Cs in order, collecting every
# push and PR-create segment whose directory it can follow. Each one adds:
#   - the tree it runs in, which is gated too;
#   - every source revision it sends, resolved by git: one that is not that
#     tree's HEAD is gated in the live worktree of the repository that has it
#     at HEAD, and refused when none does.
# A directory spelled with an expansion, or a git environment the command
# changes (GIT_DIR=, export GIT_*, --git-dir), makes the segments it affects
# unfollowable: they add nothing. A push after a cd/-C to a literal path that
# does not exist yet (a worktree the same command creates) is refused, since no
# tree that exists now is the one it sends; so are --all, --mirror, --branches,
# the matching refspec ':' and patterns.
#
# When $CLAUDE_PROJECT_DIR is a subdirectory of its repository, every tree is
# gated at that same subdirectory.
#
# Trees are gated one after another, the project directory last, so a push
# that adds trees costs one pre-pr.sh run per tree (the opt-in pass cache
# skips an unchanged one); the hook's timeout must allow for that. Run mode
# (`check-pre-pr.sh run`) has no command to read: it gates the tree it is run
# in alone.
#
# Not covered (unchanged from the project-directory-only gate): what a push
# with no refspec sends under push.default=matching or a configured
# remote.<name>.push, tags sent by --tags/--follow-tags, sources spelled with
# an expansion, and pushes spelled through a git alias. The project directory
# and the start tree still run for those.

# _toplevel <dir> -> stdout: the worktree's toplevel, or fail.
_toplevel() {
  git -C "$1" rev-parse --show-toplevel 2>/dev/null
}

# _git_common_dir <dir> -> stdout: absolute git common dir, or fail.
_git_common_dir() {
  local d
  d=$(git -C "$1" rev-parse --git-common-dir 2>/dev/null) || return 1
  (cd "$1" && cd "$d" 2>/dev/null && pwd -P)
}

# _same_repo_toplevel <dir> <repo_root> -> stdout: <dir>'s toplevel when it is
# a worktree of the same repository as <repo_root>, else fail.
_same_repo_toplevel() {
  local top a b
  top=$(_toplevel "$1") || return 1
  a=$(_git_common_dir "$top") || return 1
  b=$(_git_common_dir "$2") || return 1
  [ "$a" = "$b" ] || return 1
  printf '%s' "$top"
}

# _project_prefix <physical project dir> -> stdout: its path below its
# worktree's toplevel ("" at the toplevel or outside a repository).
_project_prefix() {
  local top
  top=$(_toplevel "$1") || return 0
  case "$1" in "$top"/*) printf '%s' "${1#"$top"}" ;; esac
}

# _describe_head <dir> -> stdout: "<short sha> (<branch or detached HEAD>)".
_describe_head() {
  local sha branch
  sha=$(git -C "$1" rev-parse --short HEAD 2>/dev/null || echo '?')
  branch=$(git -C "$1" symbolic-ref -q --short HEAD 2>/dev/null || echo 'detached HEAD')
  printf '%s (%s)' "$sha" "$branch"
}

# Token markers. \x01 is stripped from the input first, so no word can
# collide with them.
_T_AND=$'\x01AND'   # &&  — next command runs only if this one succeeded
_T_SEQ=$'\x01SEQ'   # ; newline || — another command follows
_T_PIPE=$'\x01PIPE' # |  — pipeline element (runs in a subshell)
_T_BG=$'\x01BG'     # &  — the command before it runs in a subshell
_T_OPEN=$'\x01OPEN' # ( $( ` — a subshell starts: its cd does not outlive it
_T_CLOSE=$'\x01CLOSE' # ) ` — the subshell ends

# _tokenize <command>
# Sets TOK (words and markers). Quotes are honoured, heredoc bodies and
# comments are skipped, redirections and their targets are dropped. A word
# keeps expansion text ($, backticks) verbatim, so the replay can tell it is
# unknowable. \x1f, the replay's word separator, is removed: bash would not
# split there either. Input over 64 KiB yields no tokens.
_tokenize() {
  local LC_ALL=C
  local s="${1//$'\x01'/}"
  s="${s//$'\x1f'/}"
  local len=${#s} i=0 c n cur="" have=0 q="" drop_next=0 op w strip bt=0
  local hd_active=0 hd_idx=0 hd_line="" hd
  local -a heredocs=()
  TOK=()
  # A bash char loop is quadratic on some versions; refuse rather than stall.
  [ "$len" -le 65536 ] || return 0
  _flush() {
    if [ "$have" -eq 1 ]; then
      if [ "$drop_next" -eq 1 ]; then
        drop_next=0
      else
        TOK+=("$cur")
      fi
    fi
    cur=""
    have=0
  }
  while [ "$i" -lt "$len" ]; do
    c="${s:i:1}"
    n="${s:i+1:1}"
    if [ "$hd_active" -eq 1 ]; then
      # Inside a heredoc body: skip lines up to each pending delimiter. Each
      # entry is "<strip>:<word>"; only <<- strips leading tabs.
      if [ "$c" = $'\n' ]; then
        hd="${heredocs[hd_idx]}"
        if [ "${hd%%:*}" = 1 ]; then
          hd_line="${hd_line#"${hd_line%%[!$'\t']*}"}"
        fi
        if [ "$hd_line" = "${hd#*:}" ]; then
          hd_idx=$((hd_idx + 1))
          if [ "$hd_idx" -ge "${#heredocs[@]}" ]; then
            hd_active=0; hd_idx=0; heredocs=()
          fi
        fi
        hd_line=""
      else
        hd_line+="$c"
      fi
      i=$((i + 1))
      continue
    fi
    if [ "$q" = "'" ]; then
      if [ "$c" = "'" ]; then q=""; else cur+="$c"; fi
    elif [ "$q" = '"' ]; then
      case "$c" in
        '"') q="" ;;
        '\')
          # Inside double quotes a backslash escapes only these; before any
          # other character bash keeps it.
          case "$n" in
            '$'|'`'|'"'|'\') cur+="$n"; i=$((i + 1)) ;;
            $'\n') i=$((i + 1)) ;;
            *) cur+="$c" ;;
          esac
          ;;
        *) cur+="$c" ;;
      esac
    else
      case "$c" in
        "'"|'"') q="$c"; have=1 ;;
        ' '|$'\t') _flush ;;
        $'\n'|';')
          _flush
          TOK+=("$_T_SEQ")
          if [ "$c" = $'\n' ] && [ "${#heredocs[@]}" -gt 0 ]; then
            hd_active=1
          fi
          ;;
        '&')
          if [ "$n" = '&' ]; then
            _flush; TOK+=("$_T_AND"); i=$((i + 1))
          elif [ "$n" = '>' ]; then
            _flush; drop_next=1; i=$((i + 1))
            [ "${s:i+1:1}" = '>' ] && i=$((i + 1))
          else
            _flush; TOK+=("$_T_BG")
          fi
          ;;
        '|')
          if [ "$n" = '|' ]; then
            _flush; TOK+=("$_T_SEQ"); i=$((i + 1))
          else
            _flush; TOK+=("$_T_PIPE")
            [ "$n" = '&' ] && i=$((i + 1))
          fi
          ;;
        '<'|'>')
          # A leading fd number belongs to the redirection, not to argv.
          case "$cur" in *[!0-9]*) _flush ;; *) cur=""; have=0 ;; esac
          op="$c"
          while :; do
            n="${s:i+1:1}"
            case "$n" in '<'|'>'|'&'|'|'|'-') op+="$n"; i=$((i + 1)) ;; *) break ;; esac
          done
          case "$op" in
            '<<'|'<<-')
              strip=0
              [ "$op" = '<<-' ] && strip=1
              # Read the delimiter word (quotes removed) now.
              while [ "${s:i+1:1}" = ' ' ] || [ "${s:i+1:1}" = $'\t' ]; do i=$((i + 1)); done
              w=""
              while [ "$i" -lt "$len" ]; do
                n="${s:i+1:1}"
                case "$n" in ''|' '|$'\t'|$'\n'|';'|'&'|'|'|'<'|'>') break ;; "'"|'"'|'\') ;; *) w+="$n" ;; esac
                i=$((i + 1))
              done
              heredocs+=("$strip:$w")
              ;;
            *) drop_next=1 ;;
          esac
          ;;
        '\')
          if [ "$n" = $'\n' ]; then
            i=$((i + 1))   # line continuation
          else
            cur+="$n"; have=1; i=$((i + 1))
          fi
          ;;
        '(') _flush; TOK+=("$_T_OPEN") ;;
        ')') _flush; TOK+=("$_T_CLOSE") ;;
        '`')
          _flush
          if [ "$bt" -eq 0 ]; then bt=1; TOK+=("$_T_OPEN"); else bt=0; TOK+=("$_T_CLOSE"); fi
          ;;
        '#')
          if [ "$have" -eq 0 ]; then
            # Comment to end of line.
            while [ "$i" -lt "$len" ] && [ "${s:i+1:1}" != $'\n' ]; do i=$((i + 1)); done
          else
            cur+="$c"
          fi
          ;;
        *) cur+="$c"; have=1 ;;
      esac
    fi
    i=$((i + 1))
  done
  _flush
  return 0
}

# _split_x1f <joined> -> SPLIT: the words a "${arr[*]}" with IFS=\x1f joined.
# Parameter expansion, not `read`: read stops at the first newline, and a
# quoted argument may contain one.
_split_x1f() {
  local rest="$1"
  SPLIT=()
  while :; do
    case "$rest" in
      *$'\x1f'*) SPLIT+=("${rest%%$'\x1f'*}"); rest="${rest#*$'\x1f'}" ;;
      *) SPLIT+=("$rest"); break ;;
    esac
  done
}

# _record <verb> <dir> <words...>: one push or PR-create segment.
_record() {
  local verb="$1" dir="$2"
  shift 2
  local IFS=$'\x1f'
  REC_VERB+=("$verb")
  REC_DIR+=("$dir")
  REC_ARGS+=("$*")
}

# _lexical <absolute path> -> stdout: the path with . and .. folded, as bash's
# default `cd -L` does before it changes directory.
_lexical() {
  local rest="${1#/}/" part out=""
  while [ -n "$rest" ]; do
    part="${rest%%/*}"
    rest="${rest#*/}"
    case "$part" in
      ''|.) ;;
      ..) out="${out%/*}" ;;
      *) out="$out/$part" ;;
    esac
  done
  printf '%s' "${out:-/}"
}

# _resolve_dir <base> <path> <logical|physical> -> stdout: where a cd
# (logical: bash's default) or a chdir (physical: cd -P, git -C) lands, or
# fail when that is not a directory. bash falls back to the physical path when
# the logical one is not a directory, and so does this.
_resolve_dir() {
  local base="$1" p="$2" mode="$3" l
  case "$p" in
    "~") p="$HOME" ;;
    "~/"*) p="$HOME/${p#\~/}" ;;
    "~"*) return 1 ;;
  esac
  case "$p" in /*) ;; *) p="$base/$p" ;; esac
  if [ "$mode" = logical ]; then
    l=$(_lexical "$p")
    if [ -d "$l" ]; then
      printf '%s' "$l"
      return 0
    fi
  fi
  [ -d "$p" ] || return 1
  (cd -P "$p" 2>/dev/null && pwd -P)
}

# Directory marker for a literal path that does not exist (yet): a push run
# there cannot be verified, so resolve_push_target refuses it.
_MISSING=$'\x01MISSING:'

# _chdir <base> <path> <logical|physical> -> CHDIR, where a cd/-C to <path>
# lands. Fails when that cannot be known: a relative path from an unknown base
# (""), or a path spelled with an expansion. A literal path that is not a
# directory sets CHDIR to "$_MISSING<path>".
_chdir() {
  local base="$1" p="$2" mode="$3"
  case "$base" in
    "") case "$p" in /*) base=/ ;; *) return 1 ;; esac ;;
    "$_MISSING"*)
      case "$p" in
        /*) base=/ ;;
        *) CHDIR="$base/$p"; return 0 ;;
      esac ;;
  esac
  if CHDIR=$(_resolve_dir "$base" "$p" "$mode"); then
    return 0
  fi
  case "$p" in *'$'*|*'`'*|"~"*|"") return 1 ;; esac
  CHDIR="$_MISSING$p"
  return 0
}

# _relocates <word>: the word names (or assigns) a variable that moves where
# git or cd acts: its repository, work tree or config, or cd's search path.
_relocates() {
  case "$1" in
    GIT_DIR|GIT_DIR=*|GIT_WORK_TREE|GIT_WORK_TREE=*|GIT_COMMON_DIR|GIT_COMMON_DIR=*) return 0 ;;
    GIT_INDEX_FILE|GIT_INDEX_FILE=*|GIT_NAMESPACE|GIT_NAMESPACE=*) return 0 ;;
    GIT_OBJECT_DIRECTORY|GIT_OBJECT_DIRECTORY=*|GIT_CONFIG*) return 0 ;;
    CDPATH|CDPATH=*|HOME|HOME=*) return 0 ;;
  esac
  return 1
}

# _replay_element <words...>: one simple command; updates REPLAY_CWD ("" once
# it cannot be known), REPLAY_GIT_UNKNOWN and the REC_* arrays. A pipeline
# element runs in a subshell, so its cd does not persist (PIPELINE_LEN).
_replay_element() {
  local -a w=("$@")
  local k=0 n=${#w[@]} dir mode x unknowable=0
  # Skip assignments, reserved words and transparent prefixes; for a wrapper,
  # scan ahead to the git or gh it runs. An assignment that relocates git or
  # cd makes this command unfollowable.
  while [ "$k" -lt "$n" ]; do
    if _relocates "${w[k]}" && [ "${w[k]#*=}" != "${w[k]}" ]; then
      unknowable=1; k=$((k + 1)); continue
    fi
    case "${w[k]}" in
      [A-Za-z_]*=*) k=$((k + 1)) ;;
      if|then|else|elif|do|while|until|'!'|'{'|time|rtk|command|builtin|nohup|exec) k=$((k + 1)) ;;
      env|*/env|sudo|*/sudo|nice|*/nice|ionice|timeout|*/timeout|caffeinate|stdbuf|chronic|flock|xargs|*/xargs)
        # xargs appends words from stdin; env -C/--chdir moves.
        case "${w[k]}" in xargs|*/xargs) unknowable=1 ;; esac
        k=$((k + 1))
        while [ "$k" -lt "$n" ]; do
          case "${w[k]}" in
            git|*/git|gh|*/gh) break ;;
            -C|--chdir|--chdir=*|-C?*) unknowable=1 ;;
            *=*) ! _relocates "${w[k]}" || unknowable=1 ;;
          esac
          k=$((k + 1))
        done ;;
      *) break ;;
    esac
  done
  [ "$k" -lt "$n" ] || return 0
  case "${w[k]}" in
    cd|pushd)
      [ "$PIPELINE_LEN" -le 1 ] || return 0
      local cmd="${w[k]}"
      mode=logical
      k=$((k + 1))
      while [ "$k" -lt "$n" ]; do
        case "${w[k]}" in
          -P) mode=physical; k=$((k + 1)) ;;
          -L|-e|-@|-n) k=$((k + 1)) ;;
          --) k=$((k + 1)); break ;;
          *) break ;;
        esac
      done
      dir="${w[k]:-}"
      # Not followable: CDPATH/HOME given here or inherited for a bare
      # relative name, zsh's two-argument cd, cd -, pushd's stack forms.
      if [ "$unknowable" -eq 1 ] || [ $((n - k)) -gt 1 ]; then
        REPLAY_CWD=""; return 0
      fi
      case "$dir" in
        -|+*|-[0-9]*) REPLAY_CWD=""; return 0 ;;
        "")
          if [ "$cmd" = pushd ]; then REPLAY_CWD=""; return 0; fi
          dir="$HOME" ;;
      esac
      if [ -n "$INHERITED_CDPATH" ]; then
        case "$dir" in /*|./*|../*|.|..|"~"*) ;; *) REPLAY_CWD=""; return 0 ;; esac
      fi
      if _chdir "$REPLAY_CWD" "$dir" "$mode"; then
        REPLAY_CWD="$CHDIR"
      else
        REPLAY_CWD=""
      fi
      ;;
    popd) REPLAY_CWD="" ;;
    source|.|eval|alias|set)
      REPLAY_CWD=""; REPLAY_GIT_UNKNOWN=1 ;;
    export|declare|typeset|local|readonly|unset)
      for x in "${w[@]:k+1}"; do
        if _relocates "$x"; then REPLAY_CWD=""; REPLAY_GIT_UNKNOWN=1; fi
      done ;;
    git|*/git)
      [ "$unknowable" -eq 0 ] && [ "$REPLAY_GIT_UNKNOWN" -eq 0 ] || return 0
      local gdir="$REPLAY_CWD"
      k=$((k + 1))
      while [ "$k" -lt "$n" ]; do
        case "${w[k]}" in
          -C)
            if _chdir "$gdir" "${w[k + 1]:-}" physical; then gdir="$CHDIR"; else gdir=""; fi
            k=$((k + 2)) ;;
          -c|--config-env) k=$((k + 2)) ;;
          --git-dir|--work-tree|--namespace|--git-dir=*|--work-tree=*|--namespace=*) return 0 ;;
          -*) k=$((k + 1)) ;;
          *) break ;;
        esac
      done
      if [ -n "$gdir" ] && [ "${w[k]:-}" = push ]; then
        _record push "$gdir" "${w[@]:k+1}"
      fi
      ;;
    gh|*/gh)
      [ "$unknowable" -eq 0 ] && [ "$REPLAY_GIT_UNKNOWN" -eq 0 ] && [ -n "$REPLAY_CWD" ] || return 0
      if [ "${w[k + 1]:-}" = pr ] && [ "${w[k + 2]:-}" = create ]; then
        _record pr "$REPLAY_CWD" "${w[@]:k+3}"
      fi
      ;;
  esac
  return 0
}

# git push's long options, as `git push -h` lists them (git 2.56):
# name:kind, kind v = takes the next word unless written --name=value,
# o = optional =value, f = flag; a trailing n = not negatable.
_PUSH_LONGOPTS="verbose:f quiet:f repo:v all:f branches:f mirror:f delete:f tags:f dry-run:f porcelain:f force:f force-with-lease:o force-if-includes:f recurse-submodules:v thin:f receive-pack:v exec:v set-upstream:f progress:f prune:f no-verify:fn verify:fn follow-tags:f signed:o atomic:f push-option:v ipv4:fn ipv6:fn"

# _push_long_opt <--word> resolves a long option as git's parse-options
# does: an exact name or no-name, else a unique abbreviation of either.
# Sets OPT_NAME, OPT_KIND and OPT_UNSET (1: negated); returns 1 when git
# refuses the word (ambiguous or unknown) and so never runs the push.
_push_long_opt() {
  local w="${1#--}" spec name kind neg hits=0
  w="${w%%=*}"
  OPT_NAME="" OPT_KIND="" OPT_UNSET=0
  for spec in $_PUSH_LONGOPTS; do
    name="${spec%%:*}" kind="${spec#*:}" neg=1
    case "$kind" in *n) neg=0 kind="${kind%n}" ;; esac
    if [ "$w" = "$name" ]; then
      OPT_NAME="$name" OPT_KIND="$kind" OPT_UNSET=0
      return 0
    fi
    if [ "$neg" -eq 1 ] && [ "$w" = "no-$name" ]; then
      OPT_NAME="$name" OPT_KIND="$kind" OPT_UNSET=1
      return 0
    fi
    case "$name" in
      "$w"*) hits=$((hits + 1)) OPT_NAME="$name" OPT_KIND="$kind" OPT_UNSET=0; continue ;;
    esac
    [ "$neg" -eq 1 ] || continue
    case "no-$name" in
      "$w"*) hits=$((hits + 1)) OPT_NAME="$name" OPT_KIND="$kind" OPT_UNSET=1 ;;
    esac
  done
  [ "$hits" -eq 1 ] && return 0
  OPT_NAME="" OPT_KIND="" OPT_UNSET=0
  return 1
}

# _push_sources <verb> <words...> -> sets SRCS (source revisions) and
# SRC_BLOCK (non-empty: a reason to refuse regardless of revisions).
_push_sources() {
  local verb="$1"
  shift
  SRCS=()
  SRC_BLOCK=""
  local a c rest positional=0 skip_next=0 want=0 dry=0 del=0 opts_done=0
  local -a refs=()
  for a in "$@"; do
    if [ "$skip_next" -eq 1 ]; then skip_next=0; continue; fi
    if [ "$verb" = pr ]; then
      if [ "$want" -eq 1 ]; then want=0; SRCS+=("${a##*:}"); continue; fi
      case "$a" in
        -H|--head) want=1 ;;
        --head=*) a="${a#--head=}"; SRCS+=("${a##*:}") ;;
        -H?*) a="${a#-H}"; SRCS+=("${a##*:}") ;;
        -t|--title|-b|--body|-B|--base|-R|--repo|-l|--label|-a|--assignee|-r|--reviewer|-m|--milestone|-p|--project|-F|--body-file|-T|--template) skip_next=1 ;;
      esac
      continue
    fi
    if [ "$opts_done" -eq 0 ]; then
      case "$a" in
        # --end-of-options is a parse-options builtin, not in the table,
        # and never abbreviated.
        --|--end-of-options) opts_done=1; continue ;;
        --*)
          # Negatable, last one wins. A word git refuses stops the push.
          _push_long_opt "$a" || continue
          case "$OPT_NAME" in
            dry-run) dry=$((1 - OPT_UNSET)) ;;
            delete) del=$((1 - OPT_UNSET)) ;;
            all|branches|mirror)
              if [ "$OPT_UNSET" -eq 0 ]; then
                SRC_BLOCK="this push sends every local branch ($a), and scripts/pre-pr.sh can only verify the checked-out HEAD"
                return 0
              fi ;;
          esac
          if [ "$OPT_KIND" = v ] && [ "$OPT_UNSET" -eq 0 ] && [ "$a" = "${a%%=*}" ]; then
            skip_next=1
          fi
          continue ;;
        -?*)
          # A short cluster (-nf, -fo VALUE, -oVALUE): -o takes the rest of
          # the word, or the next word when nothing is left.
          rest="${a#-}"
          while [ -n "$rest" ]; do
            c="${rest:0:1}" rest="${rest:1}"
            case "$c" in
              n) dry=1 ;;
              d) del=1 ;;
              o) [ -n "$rest" ] || skip_next=1; break ;;
              v|q|f|u|4|6) ;;
              *) break ;;
            esac
          done
          continue ;;
      esac
    fi
    positional=$((positional + 1))
    # First positional is the repository; the rest are refspecs.
    [ "$positional" -gt 1 ] && refs+=("$a")
  done
  # git reads options anywhere before --, so a --delete may follow the
  # refspecs. A deletion or a dry run sends no source revision.
  [ "$dry" -eq 0 ] && [ "$del" -eq 0 ] || return 0
  for a in "${refs[@]+"${refs[@]}"}"; do
    case "$a" in
      :|+:)
        SRC_BLOCK="this push sends every branch with a same-named one on the remote ('$a'), and scripts/pre-pr.sh can only verify the checked-out HEAD"
        return 0 ;;
    esac
    a="${a#+}"
    SRCS+=("${a%%:*}")
  done
  return 0
}

# resolve_push_target <command> <repo_root> <start_cwd>
# Sets PUSH_TREES (directories to gate: the project directory unless
# _pushes_only_elsewhere rules it out, the start
# tree's, then every tree a followed segment runs in or sends a source from),
# PROJECT_PUSHED (1: a followed segment runs in or sends from the project
# directory) and PUSH_BLOCK (non-empty: refuse with this reason).
resolve_push_target() {
  local command="$1" repo_root="$2" start="$3"
  PUSH_TREES=()
  PUSH_BLOCK=""
  PROJECT_PUSHED=0
  REC_VERB=()
  REC_DIR=()
  REC_ARGS=()
  local root_p prefix top
  root_p=$(cd "$repo_root" 2>/dev/null && pwd -P) || root_p="$repo_root"
  prefix=$(_project_prefix "$root_p")
  case "$start" in /*) [ -d "$start" ] || start="$PWD" ;; *) start="$PWD" ;; esac
  start=$(_lexical "$start")

  _add_tree "$root_p"
  if top=$(_same_repo_toplevel "$start" "$root_p"); then
    _add_tree "$top$prefix"
  fi

  _tokenize "$command"

  # Replay: split into commands at AND/SEQ, pipeline elements at PIPE.
  REPLAY_CWD="$start"
  REPLAY_GIT_UNKNOWN=0
  local t
  local -a elem=() pipe_elems=() cwd_stack=() git_stack=()
  PIPELINE_LEN=1
  local in_bg=0
  _end_pipeline() {
    PIPELINE_LEN=${#pipe_elems[@]}
    # A backgrounded command runs in a subshell, like a pipeline element.
    [ "$in_bg" -eq 0 ] || PIPELINE_LEN=2
    local e
    for e in "${pipe_elems[@]+"${pipe_elems[@]}"}"; do
      local -a ws=()
      _split_x1f "$e"
      ws=("${SPLIT[@]+"${SPLIT[@]}"}")
      _replay_element "${ws[@]+"${ws[@]}"}"
    done
    pipe_elems=()
    PIPELINE_LEN=1
    in_bg=0
  }
  _end_elem() {
    if [ "${#elem[@]}" -gt 0 ]; then
      local IFS=$'\x1f'
      pipe_elems+=("${elem[*]}")
    fi
    elem=()
  }
  for t in "${TOK[@]+"${TOK[@]}"}"; do
    case "$t" in
      "$_T_PIPE") _end_elem ;;
      "$_T_AND"|"$_T_SEQ") _end_elem; _end_pipeline ;;
      "$_T_BG") _end_elem; in_bg=1; _end_pipeline ;;
      "$_T_OPEN")
        _end_elem; _end_pipeline
        cwd_stack+=("$REPLAY_CWD"); git_stack+=("$REPLAY_GIT_UNKNOWN") ;;
      "$_T_CLOSE")
        _end_elem; _end_pipeline
        # A ')' with nothing open is a case pattern's: no subshell to leave.
        if [ "${#cwd_stack[@]}" -gt 0 ]; then
          REPLAY_CWD="${cwd_stack[${#cwd_stack[@]} - 1]}"
          REPLAY_GIT_UNKNOWN="${git_stack[${#git_stack[@]} - 1]}"
          unset 'cwd_stack[${#cwd_stack[@]}-1]' 'git_stack[${#git_stack[@]}-1]'
        fi ;;
      *) elem+=("$t") ;;
    esac
  done
  _end_elem
  _end_pipeline

  local r head src tip label other unclear=0
  local -a args
  for ((r = 0; r < ${#REC_VERB[@]}; r++)); do
    case "${REC_DIR[r]}" in
      "$_MISSING"*)
        PUSH_BLOCK=$(printf '%s\n%s' \
          "check-pre-pr: this push runs in ${REC_DIR[r]#"$_MISSING"}, which does not exist when the command starts, so scripts/pre-pr.sh cannot verify it — push blocked." \
          "Create the directory (e.g. the worktree) in one command and push from it in the next, or export SKIP_PRE_PR_GATE=1 to bypass for one session.")
        return 0 ;;
    esac
    # Another repository, or not a repository: not ours to judge.
    top=$(_same_repo_toplevel "${REC_DIR[r]}" "$root_p") || { unclear=1; continue; }
    _add_tree "$top$prefix"
    [ "$top$prefix" = "$root_p" ] && PROJECT_PUSHED=1
    head=$(git -C "$top" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null) || head=""
    args=()
    if [ -n "${REC_ARGS[r]}" ]; then
      _split_x1f "${REC_ARGS[r]}"
      args=("${SPLIT[@]+"${SPLIT[@]}"}")
    fi
    _push_sources "${REC_VERB[r]}" "${args[@]+"${args[@]}"}"
    if [ -n "$SRC_BLOCK" ]; then
      PUSH_BLOCK=$(printf '%s\n%s' "check-pre-pr: $SRC_BLOCK — push blocked." \
        "Push the checked-out branch alone, or export SKIP_PRE_PR_GATE=1 to bypass for one session.")
      return 0
    fi
    # A push that names no source sends what the configuration says.
    [ "${REC_VERB[r]}" = pr ] || [ "${#SRCS[@]}" -gt 0 ] || unclear=1
    for src in "${SRCS[@]+"${SRCS[@]}"}"; do
      case "$src" in "") unclear=1; continue ;; HEAD|@) continue ;; esac
      case "$src" in
        *'*'*|*'?'*|*'['*)
          PUSH_BLOCK=$(printf '%s\n%s' "check-pre-pr: this push sends the pattern '$src', which can name branches scripts/pre-pr.sh never ran on — push blocked." \
            "Push the checked-out branch alone, or export SKIP_PRE_PR_GATE=1 to bypass for one session.")
          return 0 ;;
      esac
      if [ "${REC_VERB[r]}" = pr ]; then
        tip=$(git -C "$top" rev-parse -q --verify "refs/heads/${src#refs/heads/}^{commit}" 2>/dev/null) || { unclear=1; continue; }
      else
        # Whatever git would send for it: a branch, tag, sha or rev expression.
        tip=$(git -C "$top" rev-parse -q --verify "${src}^{commit}" 2>/dev/null) || { unclear=1; continue; }
      fi
      [ "$tip" = "$head" ] && continue
      if other=$(_worktree_at_commit "$top" "$tip"); then
        _add_tree "$other$prefix"
        [ "$other$prefix" = "$root_p" ] && PROJECT_PUSHED=1
        continue
      fi
      label="${src#refs/heads/}"
      if git -C "$top" show-ref -q --verify "refs/heads/$label" 2>/dev/null; then
        label="git switch $label"
      else
        label="git switch --detach $label"
      fi
      PUSH_BLOCK=$(printf '%s\n%s\n%s' \
        "check-pre-pr: this push sends '$src' ($(git -C "$top" rev-parse --short "$tip")), but scripts/pre-pr.sh can only verify the checked-out HEAD of $top: $(_describe_head "$top"). Push blocked." \
        "Check it out first ($label) and push it from there in a separate command, or export SKIP_PRE_PR_GATE=1." \
        "(A source checked out in another worktree of this repository is gated in that worktree instead.)")
      return 0
    done
  done
  if [ "$unclear" -eq 0 ] && [ "$PROJECT_PUSHED" -eq 0 ] && _pushes_only_elsewhere "$command"; then
    # The project directory was added first, above.
    PUSH_TREES=("${PUSH_TREES[@]:1}")
  fi
  return 0
}

# _pushes_only_elsewhere <command>: every command in it is one of a few plain
# shapes, and every push or PR-create among them was recorded by the replay, so
# the trees it found are all the trees pushed. Uses TOK and REC_VERB.
#   - `cd /literal/path` as the very first command, not in a pipeline or the
#     background: nothing can have skipped it, and the replay saw the directory
#   - git [-C /literal/path] push <plain options> | status | log | rev-parse,
#     gh pr create | view, and a few commands that only print or exit;
#     `timeout <n>` and `rtk` may precede one
# Without that leading cd, each push needs its own absolute -C.
# Anything the shell would expand, a subshell, a heredoc, an assignment or an
# unknown word makes it fail. A shell function or alias that replaces git, gh or
# cd is not visible here.
_pushes_only_elsewhere() {
  local t i=0 n=${#TOK[@]} pushes=0 has_cd=0 first=1
  local -a e=()
  case "$1" in *'$'*|*'`'*|*'<<'*) return 1 ;; esac
  [ -z "${GIT_DIR:-}${GIT_WORK_TREE:-}" ] || return 1
  [ "${#REC_VERB[@]}" -gt 0 ] || return 1
  while [ "$i" -le "$n" ]; do
    t="$_T_SEQ"
    [ "$i" -ge "$n" ] || t="${TOK[i]}"
    i=$((i + 1))
    case "$t" in
      "$_T_OPEN"|"$_T_CLOSE"|"$_T_BG") return 1 ;;
      "$_T_AND"|"$_T_SEQ"|"$_T_PIPE") ;;
      *) e+=("$t"); continue ;;
    esac
    [ "${#e[@]}" -gt 0 ] || continue
    if [ "$first" -eq 1 ] && [ "${e[0]}" = cd ]; then
      if [ "$t" = "$_T_PIPE" ] || [ "${#e[@]}" -ne 2 ]; then return 1; fi
      if ! _plain_path "${e[1]}" || [ ! -x "${e[1]}" ]; then return 1; fi
      has_cd=1
    else
      _plain_command "$has_cd" "${e[@]}" || return 1
    fi
    first=0
    e=()
  done
  [ "$pushes" -eq "${#REC_VERB[@]}" ]
}

# _plain_path <word>: an absolute path the shell passes on unchanged.
_plain_path() {
  case "$1" in
    *'*'*|*'?'*|*'['*|*'{'*|*'~'*) return 1 ;;
    /*) return 0 ;;
  esac
  return 1
}

# _plain_command <1: the directory is known> <words...>: one command
# _pushes_only_elsewhere knows; counts a push or PR-create in its `pushes`.
_plain_command() {
  local known="$1" w
  shift
  while :; do
    case "${1:-}" in
      rtk) shift ;;
      timeout)
        case "${2:-}" in ''|*[!0-9]*) return 1 ;; esac
        shift 2 ;;
      *) break ;;
    esac
  done
  case "${1:-}" in
    echo|printf|true|exit|cat|head|tail|grep|wc) return 0 ;;
    git|gh) ;;
    *) return 1 ;;
  esac
  for w in "$@"; do
    case "$w" in *'*'*|*'?'*|*'['*|*'{'*|*'~'*) return 1 ;; esac
  done
  if [ "$1" = gh ]; then
    case "${2:-} ${3:-}" in
      "pr view") return 0 ;;
      "pr create") pushes=$((pushes + 1)) ;;
      *) return 1 ;;
    esac
    [ "$known" -eq 1 ]
    return
  fi
  shift
  if [ "${1:-}" = -C ]; then
    _plain_path "${2:-}" || return 1
    known=1
    shift 2
  fi
  case "${1:-}" in
    status|log|rev-parse) return 0 ;;
    push) shift ;;
    *) return 1 ;;
  esac
  pushes=$((pushes + 1))
  for w in "$@"; do
    case "$w" in
      -u|--set-upstream|-q|--quiet|-v|--verbose|--progress|--no-progress|--porcelain|-n|--dry-run) ;;
      --force-with-lease|--force-with-lease=*|--force-if-includes) ;;
      -*) return 1 ;;
    esac
  done
  [ "$known" -eq 1 ]
}

# _worktree_at_commit <dir> <sha> -> stdout: the physical toplevel of a live
# worktree of <dir>'s repository whose HEAD is <sha>, or fail.
# The list is read NUL-separated (a path may hold a newline, even one spelling
# a forged "HEAD <sha>" field), entries git marks prunable (their directory
# was removed) or bare are skipped, and the candidate must itself be a
# worktree of this repository, at its own toplevel, with <sha> at HEAD: a
# directory recreated at a stale entry's path is not one.
_worktree_at_commit() {
  local f wt="" sha="" skip=0 phys top
  local -a cands=()
  while IFS= read -r -d '' f; do
    case "$f" in
      "worktree "*) wt="${f#worktree }"; sha=""; skip=0 ;;
      "HEAD "*) sha="${f#HEAD }" ;;
      bare|prunable|"prunable "*) skip=1 ;;
      "")
        [ "$skip" -eq 0 ] && [ -n "$wt" ] && [ "$sha" = "$2" ] && cands+=("$wt")
        wt="" ;;
    esac
  done < <(git -C "$1" worktree list --porcelain -z 2>/dev/null)
  [ "$skip" -eq 0 ] && [ -n "$wt" ] && [ "$sha" = "$2" ] && cands+=("$wt")
  for wt in "${cands[@]+"${cands[@]}"}"; do
    phys=$(cd "$wt" 2>/dev/null && pwd -P) || continue
    top=$(_same_repo_toplevel "$phys" "$1") || continue
    [ "$(cd "$top" 2>/dev/null && pwd -P)" = "$phys" ] || continue
    [ "$(git -C "$phys" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" = "$2" ] || continue
    printf '%s' "$phys"
    return 0
  done
  return 1
}

# _add_tree <dir>: append to PUSH_TREES unless already present.
_add_tree() {
  local x
  for x in "${PUSH_TREES[@]+"${PUSH_TREES[@]}"}"; do
    [ "$x" = "$1" ] && return 0
  done
  PUSH_TREES+=("$1")
}

if [ "${1:-}" = "run" ] && [ $# -eq 1 ]; then
  run_direct
  # run_direct always exits; nothing reaches here.
elif [ $# -gt 0 ]; then
  # Covers unknown first args AND `run <extra-arg>` — C4's signature is
  # `run` with no other arguments; silently discarding extras would hide
  # caller mistakes behind a normal-looking exit 0.
  printf 'Usage: check-pre-pr.sh [run]\n' >&2
  exit 2
fi

# --- hook mode: default, stdin = PreToolUse JSON ---

INPUT=$(cat)

# Fail-open on malformed JSON: a hook that crashes (non-zero exit, no
# stdout) would otherwise block all Bash tool calls with a generic
# harness error. Letting the call through on parse failure trades correctness
# for availability — the hook is a safety net, not the primary gate.
if ! PARSED=$(echo "$INPUT" | jq -rj '(.tool_name // ""), "\u001f", (.cwd // ""), "\u001f", (.tool_input.command // "")' 2>/dev/null); then
  exit 0
fi
TOOL_NAME="${PARSED%%$'\x1f'*}"
PARSED="${PARSED#*$'\x1f'}"
START_CWD="${PARSED%%$'\x1f'*}"
COMMAND="${PARSED#*$'\x1f'}"

if [ "$TOOL_NAME" != "Bash" ]; then
  exit 0
fi

if [ -z "$COMMAND" ]; then
  exit 0
fi

if [ "${SKIP_PRE_PR_GATE:-0}" = "1" ]; then
  printf 'check-pre-pr: SKIP_PRE_PR_GATE=1 — bypassing scripts/pre-pr.sh gate\n' >&2
  exit 0
fi

# Detect push / PR-create verbs. Substring match against the full command
# catches `bash -c '...'` wrappers and `rtk git push ...` rewrites too.
# Boundaries use [^a-zA-Z0-9_-] (NOT just whitespace) so common shell
# separators like `;`, `|`, `&`, `(`, `)`, `<`, `>` are recognized as
# verb-edge — `git push;echo done` and `(git push)` are caught.
# Trailing-word-char exclusion preserves the `git pushd` false-positive
# avoidance (next char `d` is a word char, no match).
# Global options may sit between `git` and `push`. -C/-c and the options that
# take a separate value consume it (quoted or not), so `git -c push.x=y status`
# and `git -C push status` are not pushes; other options are single words.
PUSH_OPT_VAL='[[:space:]]+(-[Cc]|--git-dir|--work-tree|--namespace|--config-env)[[:space:]]+("[^"]*"|'"'"'[^'"'"']*'"'"'|[^[:space:]]+)'
PUSH_OPT_FLAG='[[:space:]]+(--[a-zA-Z][^[:space:]]*|-[abd-zABD-Z][^[:space:]]*)'
PUSH_REGEX='(^|[^a-zA-Z0-9_-])git('"$PUSH_OPT_VAL"'|'"$PUSH_OPT_FLAG"')*[[:space:]]+push($|[^a-zA-Z0-9_-])|(^|[^a-zA-Z0-9_-])gh[[:space:]]+pr[[:space:]]+create($|[^a-zA-Z0-9_-])'

if ! echo "$COMMAND" | grep -qE "$PUSH_REGEX"; then
  exit 0
fi

# Prefer $CLAUDE_PROJECT_DIR (set by the harness to the session's project
# root) over git-cwd discovery. The git-rev-parse fallback alone would
# fail open when the user has `cd`'d into a non-repo directory before
# push — exactly the scenario where the gate matters most.
REPO_ROOT="${CLAUDE_PROJECT_DIR:-}"
if [ -z "$REPO_ROOT" ]; then
  REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || true)
fi
if [ -z "$REPO_ROOT" ]; then
  exit 0
fi

block() {
  printf '{"decision":"block","reason":%s}\n' "$(printf '%s' "$1" | jq -Rs .)"
  exit 0
}

# Gate the trees being pushed, not merely the project directory.
resolve_push_target "$COMMAND" "$REPO_ROOT" "${START_CWD:-$PWD}"
[ -z "$PUSH_BLOCK" ] || block "$PUSH_BLOCK"

# `-x` (exists AND executable) matches the contract documented in the
# /triangulate skill phase docs. Projects shipping pre-pr.sh without an
# exec bit must `chmod +x` it; this is a one-time fix and avoids the
# "looks present but silently skipped" ambiguity of `-r`. A project that has
# the script must not lose the gate because the pushed worktree lacks it.
REPO_HAS_SCRIPT=0
[ -x "$REPO_ROOT/scripts/pre-pr.sh" ] && REPO_HAS_SCRIPT=1
GATE_TREES=()
for TREE in "${PUSH_TREES[@]}"; do
  if [ -x "$TREE/scripts/pre-pr.sh" ]; then
    GATE_TREES+=("$TREE")
  elif [ "$REPO_HAS_SCRIPT" -eq 1 ]; then
    block "$(printf '%s\n%s' \
      "check-pre-pr: the push runs in $TREE, which has no executable scripts/pre-pr.sh although $REPO_ROOT has one — push blocked." \
      "Rebase the branch onto a base that has the script, or export SKIP_PRE_PR_GATE=1 to bypass for one session.")"
  fi
done
[ "${#GATE_TREES[@]}" -gt 0 ] || exit 0

# Unless the command plainly pushes other trees only, the project directory is
# gated as a safety net (see resolve_push_target). Run it last, so a failure in a tree the command
# does push is reported first, and name it as the safety net when it fails.
PROJECT_TREE=$(cd "$REPO_ROOT" 2>/dev/null && pwd -P || printf '%s' "$REPO_ROOT")
if [ "${#GATE_TREES[@]}" -gt 1 ] && [ "${GATE_TREES[0]}" = "$PROJECT_TREE" ]; then
  GATE_TREES=("${GATE_TREES[@]:1}" "$PROJECT_TREE")
fi

if [ "${#GATE_TREES[@]}" -gt 1 ] || [ "${GATE_TREES[0]}" != "$PROJECT_TREE" ]; then
  printf 'check-pre-pr: gating the pushed tree(s): %s\n' "${GATE_TREES[*]}" >&2
fi

OUTPUT_FILE=""
trap '[ -z "$OUTPUT_FILE" ] || rm -f "$OUTPUT_FILE"' EXIT

for TREE in "${GATE_TREES[@]}"; do
  SCRIPT="$TREE/scripts/pre-pr.sh"

  # Skip the (whole-tree) fingerprint computation entirely when caching is
  # not opted in — the default-off path must add no per-push cost.
  FP_PRE=""
  if [ "$(_cache_ttl "$TREE")" -gt 0 ]; then
    FP_PRE=$(compute_fingerprint "$TREE") || FP_PRE=""
  fi
  if [ -n "$FP_PRE" ] && cache_fresh "$TREE" "$FP_PRE"; then
    cache_breadcrumb "$CACHE_HIT_AGE"
    continue
  fi

  # Run the script with stdin closed to prevent interactive prompts from
  # hanging the hook. Capture combined stdout+stderr for the block reason.
  OUTPUT_FILE=$(mktemp -t pre-pr-gate.XXXXXX)
  if (cd "$TREE" && bash "$SCRIPT" </dev/null) >"$OUTPUT_FILE" 2>&1; then
    FP_POST=$(compute_fingerprint "$TREE") || FP_POST=""
    if [ -n "$FP_PRE" ] && [ -n "$FP_POST" ] && [ "$FP_PRE" = "$FP_POST" ]; then
      cache_record "$TREE" "$FP_POST" || true
    fi
    rm -f "$OUTPUT_FILE"
    OUTPUT_FILE=""
    continue
  fi

  # Tail-limit the captured output so the block reason stays readable.
  TAIL_BYTES=4000
  SIZE=$(wc -c <"$OUTPUT_FILE")
  if [ "$SIZE" -gt "$TAIL_BYTES" ]; then
    # Use basename only in the user-visible note so the transcript does
    # not leak $TMPDIR layout (e.g., /var/folders/.../<username>/...).
    TRUNC_NOTE="(output truncated to last $TAIL_BYTES bytes; full log preserved in \$TMPDIR/$(basename "$OUTPUT_FILE"))"
    TAIL=$(tail -c "$TAIL_BYTES" "$OUTPUT_FILE")
    # Preserve the temp file for inspection on failure.
    trap - EXIT
  else
    TRUNC_NOTE=""
    TAIL=$(cat "$OUTPUT_FILE")
  fi
  WHERE=""
  if [ "${#GATE_TREES[@]}" -gt 1 ]; then
    if [ "$TREE" = "$PROJECT_TREE" ] && [ "$PROJECT_PUSHED" -eq 0 ]; then
      WHERE=" (in the project directory $TREE: the other tree(s) passed, but the project directory is gated too, since the hook cannot prove from the command text that it is not what gets pushed)"
    else
      WHERE=" (in $TREE)"
    fi
  fi
  REASON=$(printf 'scripts/pre-pr.sh failed (exit non-zero)%s — push/PR blocked.\nFix the failures below and retry. To bypass for one session: export SKIP_PRE_PR_GATE=1\n%s\n--- pre-pr.sh output ---\n%s' "$WHERE" "$TRUNC_NOTE" "$TAIL")
  block "$REASON"
done
exit 0

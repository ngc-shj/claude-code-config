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
# Timeout: registered at 1800s in settings.json. The hook itself has no
# internal timeout — pre-pr.sh aggregate scripts routinely run for minutes
# (full lint + test + build + repo-specific gates). 1800s is sized for
# the worst-case full run on a slow machine; a hung script (interactive
# prompt slipped past </dev/null, network stall) will still wait the full
# budget. If your project's pre-pr.sh is short, this is overhead-free.
#
# Secrets warning: combined stdout+stderr of pre-pr.sh is captured into
# the block reason that appears in the Claude Code conversation
# transcript. Authors of scripts/pre-pr.sh MUST avoid `set -x`, `env`
# dumps, and echoing secret-bearing tokens on failure paths — the
# transcript may be shared via /bug reports or session exports.

set -euo pipefail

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

# --- push target: is the tree pre-pr.sh checks the one being pushed? ---
#
# pre-pr.sh runs against a checked-out tree, so the gate only means something
# for the commit that tree has at HEAD. Two pushes used to be gated on the
# wrong tree, green for code the script never ran on:
#   - a push run from another worktree of the same repository (`cd <wt> &&
#     git push`, `git -C <wt> push`): the script ran in $CLAUDE_PROJECT_DIR.
#     That one is retargeted: the script runs in the worktree being pushed.
#   - a refspec or `gh pr create --head` naming a local branch whose tip is not
#     the pushing worktree's HEAD. No checked-out tree holds that commit, so
#     nothing can verify it: blocked, with what to do instead.
# Best-effort parse of the first push segment. Whatever it cannot resolve (a
# directory that is not a worktree of this repository, a name that is not a
# local branch, a glob refspec, --all/--mirror/--delete) keeps the previous
# behaviour, running the script in REPO_ROOT, rather than being blocked.

# _git_common_dir <dir> -> stdout: absolute git common dir, or fail.
_git_common_dir() {
  local d
  d=$(git -C "$1" rev-parse --git-common-dir 2>/dev/null) || return 1
  (cd "$1" && cd "$d" 2>/dev/null && pwd -P)
}

# _branch_tip <dir> <name> -> stdout: commit of local branch <name>, or fail.
_branch_tip() {
  local name="${2#refs/heads/}"
  git -C "$1" rev-parse -q --verify "refs/heads/${name}^{commit}" 2>/dev/null
}

# _describe_head <dir> -> stdout: "<short sha> (<branch or detached HEAD>)".
_describe_head() {
  local sha branch
  sha=$(git -C "$1" rev-parse --short HEAD 2>/dev/null || echo '?')
  branch=$(git -C "$1" symbolic-ref -q --short HEAD 2>/dev/null || echo 'detached HEAD')
  printf '%s (%s)' "$sha" "$branch"
}

# resolve_push_target <command> <repo_root>
# Sets PUSH_ROOT (the tree to run pre-pr.sh in; defaults to <repo_root>) and
# PUSH_BLOCK (non-empty: the block reason). Always returns 0.
resolve_push_target() {
  local command="$1" repo_root="$2"
  PUSH_ROOT="$repo_root"
  PUSH_BLOCK=""

  local flat line dir="" verb="" i j n gdir sep
  local -a words args=()
  # One segment per line: split on shell separators, drop quotes. The
  # command text is only word-split, never evaluated. Parameter expansion,
  # not sed: BSD sed writes a literal `n` for `\n` in a replacement.
  flat="${command//\"/}"
  flat="${flat//\'/}"
  for sep in '&&' '||' ';' '|' '&' '(' ')'; do
    flat="${flat//"$sep"/$'\n'}"
  done
  while IFS= read -r line; do
    read -ra words <<<"$line" || true
    n=${#words[@]}
    [ "$n" -gt 0 ] || continue
    if [ "${words[0]}" = cd ]; then
      [ "$n" -ge 2 ] && dir="${words[1]}"
      continue
    fi
    for ((i = 0; i < n; i++)); do
      if [ "${words[i]}" = git ]; then
        # git [-C <dir>] [-c k=v] [--opt] push ...
        j=$((i + 1))
        gdir=""
        while [ "$j" -lt "$n" ]; do
          case "${words[j]}" in
            -C) gdir="${words[j + 1]:-}"; j=$((j + 2)) ;;
            -c) j=$((j + 2)) ;;
            -*) j=$((j + 1)) ;;
            *) break ;;
          esac
        done
        if [ "${words[j]:-}" = push ]; then
          verb=push
          [ -n "$gdir" ] && dir="$gdir"
          args=("${words[@]:j+1}")
          break
        fi
      elif [ "${words[i]}" = gh ] && [ "${words[i + 1]:-}" = pr ] && [ "${words[i + 2]:-}" = create ]; then
        verb=pr
        args=("${words[@]:i+3}")
        break
      fi
    done
    [ -n "$verb" ] && break
  done <<<"$flat"
  [ -n "$verb" ] || return 0

  # Which worktree does the push run in? A `cd`/`-C` target, else our cwd.
  case "$dir" in "~") dir="$HOME" ;; "~/"*) dir="$HOME/${dir#\~/}" ;; esac
  [ -n "$dir" ] || dir="$PWD"
  local push_top repo_common push_common push_head
  push_top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || return 0
  repo_common=$(_git_common_dir "$repo_root") || return 0
  push_common=$(_git_common_dir "$push_top") || return 0
  # Another repository altogether: not ours to judge.
  [ "$push_common" = "$repo_common" ] || return 0
  # Compared as toplevels: REPO_ROOT may spell the same tree differently.
  [ "$push_top" = "$(git -C "$repo_root" rev-parse --show-toplevel 2>/dev/null)" ] || PUSH_ROOT="$push_top"
  push_head=$(git -C "$push_top" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null) || return 0

  # Source branches the push sends.
  local -a srcs=()
  local positional=0 skip_next=0 want_head=0 a
  for a in "${args[@]+"${args[@]}"}"; do
    if [ "$skip_next" -eq 1 ]; then skip_next=0; continue; fi
    if [ "$want_head" -eq 1 ]; then want_head=0; srcs+=("$a"); continue; fi
    if [ "$verb" = push ]; then
      case "$a" in
        --delete|-d|--all|--mirror|--branches) return 0 ;;
        --repo|-o|--push-option|--receive-pack|--exec) skip_next=1 ;;
        -*) ;;
        *)
          # First positional is the remote; the rest are refspecs.
          positional=$((positional + 1))
          if [ "$positional" -gt 1 ]; then
            a="${a#+}"
            srcs+=("${a%%:*}")
          fi
          ;;
      esac
    else
      case "$a" in
        --head|-H) want_head=1 ;;
        --head=*) srcs+=("${a#--head=}") ;;
      esac
    fi
  done

  local src tip
  for src in "${srcs[@]+"${srcs[@]}"}"; do
    # gh accepts <owner>:<branch>.
    [ "$verb" = pr ] && src="${src##*:}"
    case "$src" in ""|HEAD|*'*'*) continue ;; esac
    tip=$(_branch_tip "$push_top" "$src") || continue
    if [ "$tip" != "$push_head" ]; then
      PUSH_BLOCK=$(printf '%s\n%s\n%s' \
        "check-pre-pr: this push sends branch '$src' ($(git -C "$push_top" rev-parse --short "$tip")), but scripts/pre-pr.sh can only verify the checked-out HEAD of $push_top: $(_describe_head "$push_top"). Push blocked." \
        "Check the branch out first (git switch $src, or cd into the worktree that has it) and push it from there." \
        "To bypass for one session: export SKIP_PRE_PR_GATE=1")
      return 0
    fi
  done
  return 0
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
if ! PARSED=$(echo "$INPUT" | jq -rj '(.tool_name // ""), "", (.tool_input.command // "")' 2>/dev/null); then
  exit 0
fi
TOOL_NAME="${PARSED%%$'\x1f'*}"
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
# Global options may sit between `git` and `push` (`git -C <dir> push`,
# `git -c k=v push`, `git --no-pager push`); without them in the pattern
# those pushes were never gated at all.
PUSH_REGEX='(^|[^a-zA-Z0-9_-])git([[:space:]]+-[Cc][[:space:]]+[^[:space:]]+|[[:space:]]+--?[a-zA-Z][^[:space:]]*)*[[:space:]]+push($|[^a-zA-Z0-9_-])|(^|[^a-zA-Z0-9_-])gh[[:space:]]+pr[[:space:]]+create($|[^a-zA-Z0-9_-])'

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

# Gate the tree being pushed, not merely the project directory (see
# resolve_push_target). Runs before the script lookup so a retarget also
# picks up the pushed worktree's own copy of scripts/pre-pr.sh.
resolve_push_target "$COMMAND" "$REPO_ROOT"
if [ -n "$PUSH_BLOCK" ]; then
  printf '{"decision":"block","reason":%s}\n' "$(printf '%s' "$PUSH_BLOCK" | jq -Rs .)"
  exit 0
fi
if [ "$PUSH_ROOT" != "$REPO_ROOT" ]; then
  printf 'check-pre-pr: the push runs in %s; running its scripts/pre-pr.sh there instead of in %s\n' "$PUSH_ROOT" "$REPO_ROOT" >&2
  REPO_ROOT="$PUSH_ROOT"
fi

SCRIPT="$REPO_ROOT/scripts/pre-pr.sh"
# `-x` (exists AND executable) matches the contract documented in the
# /triangulate skill phase docs. Projects shipping pre-pr.sh without an
# exec bit must `chmod +x` it; this is a one-time fix and avoids the
# "looks present but silently skipped" ambiguity of `-r`.
if [ ! -x "$SCRIPT" ]; then
  exit 0
fi

# Skip the (whole-tree) fingerprint computation entirely when caching is
# not opted in — the default-off path must add no per-push cost.
FP_PRE=""
if [ "$(_cache_ttl "$REPO_ROOT")" -gt 0 ]; then
  FP_PRE=$(compute_fingerprint "$REPO_ROOT") || FP_PRE=""
fi
if [ -n "$FP_PRE" ] && cache_fresh "$REPO_ROOT" "$FP_PRE"; then
  cache_breadcrumb "$CACHE_HIT_AGE"
  exit 0
fi

# Run the script with stdin closed to prevent interactive prompts from
# hanging the hook. Capture combined stdout+stderr for the block reason.
OUTPUT_FILE=$(mktemp -t pre-pr-gate.XXXXXX)
trap 'rm -f "$OUTPUT_FILE"' EXIT

if (cd "$REPO_ROOT" && bash "$SCRIPT" </dev/null) >"$OUTPUT_FILE" 2>&1; then
  FP_POST=$(compute_fingerprint "$REPO_ROOT") || FP_POST=""
  if [ -n "$FP_PRE" ] && [ -n "$FP_POST" ] && [ "$FP_PRE" = "$FP_POST" ]; then
    cache_record "$REPO_ROOT" "$FP_POST" || true
  fi
  exit 0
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

REASON=$(printf 'scripts/pre-pr.sh failed (exit non-zero) — push/PR blocked.\nFix the failures below and retry. To bypass for one session: export SKIP_PRE_PR_GATE=1\n%s\n--- pre-pr.sh output ---\n%s' "$TRUNC_NOTE" "$TAIL")
printf '{"decision":"block","reason":%s}\n' "$(printf '%s' "$REASON" | jq -Rs .)"
exit 0

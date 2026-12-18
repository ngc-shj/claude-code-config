#!/usr/bin/env bats
# Tests for check-migration-edit.sh (R24, applied-migration immutability).
#
# Diff-driven: an existing migration that the branch modifies or deletes is
# a [Major]; a newly added migration and changes outside migration paths are
# silent. One red fixture per check in the hook.
#
# bats on bash 3.2 does not fail a test on a non-final `[[ ]]` (errexit
# ignores it there), so every `[[ ]]` that is not a test's last line carries
# `|| false`.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
HOOK="$REPO_ROOT/hooks/check-migration-edit.sh"

setup() {
  # The developer's global config (core.quotePath, diff.renames,
  # commit.gpgsign) must not decide what the hook sees.
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  WORK="$(mktemp -d)"
  (cd "$WORK" && git init -q && git config user.email t@t && git config user.name t)
  mkdir -p "$WORK/prisma/migrations/0001_init" "$WORK/src"
  printf 'CREATE TABLE t (id int);\n' > "$WORK/prisma/migrations/0001_init/migration.sql"
  printf 'x\n' > "$WORK/src/app.ts"
  (cd "$WORK" && git add -A && git commit -qm initial)
}

teardown() {
  rm -rf "$WORK"
}

commit_all() {
  (cd "$WORK" && git add -A && git commit -qm "$1")
}

@test "R24: modifying an existing migration fires Major" {
  printf 'BEGIN;\nCREATE TABLE t (id int);\nCOMMIT;\n' > "$WORK/prisma/migrations/0001_init/migration.sql"
  commit_all "wrap migration"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] prisma/migrations/0001_init/migration.sql — existing migration modified"* ]]
}

@test "R24: deleting an existing migration fires Major" {
  rm "$WORK/prisma/migrations/0001_init/migration.sql"
  commit_all "drop migration"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] prisma/migrations/0001_init/migration.sql — existing migration deleted"* ]]
}

@test "R24: moving an existing migration reports the old path deleted (rename pairing off)" {
  mkdir -p "$WORK/prisma/migrations/0002_init"
  git -C "$WORK" mv prisma/migrations/0001_init/migration.sql prisma/migrations/0002_init/migration.sql
  commit_all "move migration"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] prisma/migrations/0001_init/migration.sql — existing migration deleted"* ]]
}

@test "R24: adding a new migration is silent and counted" {
  mkdir -p "$WORK/prisma/migrations/0002_add"
  printf 'ALTER TABLE t ADD COLUMN c int;\n' > "$WORK/prisma/migrations/0002_add/migration.sql"
  commit_all "add migration"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" != *"[Major]"* ]] || false
  [[ "$output" == *"1 added"* ]]
}

@test "R24: modifying a file outside migration paths is silent" {
  printf 'y\n' > "$WORK/src/app.ts"
  commit_all "edit app"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" != *"[Major]"* ]]
}

@test "R24: Rails db/migrate and alembic/versions paths are recognised" {
  mkdir -p "$WORK/db/migrate" "$WORK/alembic/versions"
  printf 'a\n' > "$WORK/db/migrate/20260101_a.rb"
  printf 'b\n' > "$WORK/alembic/versions/abc_b.py"
  commit_all "seed other tools"
  printf 'a2\n' > "$WORK/db/migrate/20260101_a.rb"
  printf 'b2\n' > "$WORK/alembic/versions/abc_b.py"
  commit_all "edit both"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] db/migrate/20260101_a.rb"* ]] || false
  [[ "$output" == *"[Major] alembic/versions/abc_b.py"* ]]
}

@test "R24: EXTRA_MIGRATION_PATH_RE extends the migration path set" {
  mkdir -p "$WORK/sql/schema"
  printf 's\n' > "$WORK/sql/schema/001.sql"
  commit_all "seed custom"
  printf 's2\n' > "$WORK/sql/schema/001.sql"
  commit_all "edit custom"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" != *"[Major]"* ]] || false
  run bash -c "cd '$WORK' && EXTRA_MIGRATION_PATH_RE='^sql/schema/' bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] sql/schema/001.sql"* ]]
}

@test "R24: an invalid base ref exits 1 rather than reporting clean" {
  run bash -c "cd '$WORK' && bash '$HOOK' no-such-ref"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a valid git ref"* ]]
}

@test "R24: a base ref beginning with a dash is refused" {
  run bash -c "cd '$WORK' && bash '$HOOK' --output=x"
  [ "$status" -eq 1 ]
  [[ "$output" == *"may not begin with '-'"* ]]
}

@test "R24: Flyway db/migration paths are recognised" {
  mkdir -p "$WORK/src/main/resources/db/migration"
  printf 'f\n' > "$WORK/src/main/resources/db/migration/V1__init.sql"
  commit_all "seed flyway"
  printf 'f2\n' > "$WORK/src/main/resources/db/migration/V1__init.sql"
  commit_all "edit flyway"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] src/main/resources/db/migration/V1__init.sql"* ]]
}

@test "R24: a migration replaced by a symlink (type change) fires Major" {
  printf 'CREATE TABLE u (id int);\n' > "$WORK/prisma/migrations/other.sql"
  commit_all "seed other"
  rm "$WORK/prisma/migrations/0001_init/migration.sql"
  ln -s ../other.sql "$WORK/prisma/migrations/0001_init/migration.sql"
  commit_all "symlink migration"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] prisma/migrations/0001_init/migration.sql — existing migration modified"* ]]
}

@test "R24: a non-ASCII migration path is matched under git's default quotePath" {
  mkdir -p "$WORK/migrations"
  printf 'n\n' > "$WORK/migrations/$(printf '\303\274')1.sql"
  commit_all "seed non-ascii"
  printf 'n2\n' > "$WORK/migrations/$(printf '\303\274')1.sql"
  commit_all "edit non-ascii"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] migrations/$(printf '\303\274')1.sql"* ]]
}

@test "R24: a migration path containing spaces is matched" {
  mkdir -p "$WORK/db two/migrations"
  printf 'p\n' > "$WORK/db two/migrations/0 1.sql"
  commit_all "seed spaced"
  printf 'p2\n' > "$WORK/db two/migrations/0 1.sql"
  commit_all "edit spaced"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Major] db two/migrations/0 1.sql"* ]]
}

@test "R24: base equal to HEAD reports clean with nothing added" {
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"[Major]"* ]] || false
  [[ "$output" == *"(no existing migration modified or deleted; 0 added)"* ]]
}

@test "R24: an invalid EXTRA_MIGRATION_PATH_RE exits 1 rather than matching nothing" {
  printf 'BEGIN;\n' > "$WORK/prisma/migrations/0001_init/migration.sql"
  commit_all "wrap migration"
  run bash -c "cd '$WORK' && EXTRA_MIGRATION_PATH_RE='^sql/(' bash '$HOOK' HEAD~1"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a valid extended regex"* ]] || false
  [[ "$output" != *"no existing migration"* ]]
}

@test "R24: a base with no merge base exits 1 rather than reporting clean" {
  local branch
  branch=$(git -C "$WORK" symbolic-ref --short HEAD)
  git -C "$WORK" checkout -q --orphan other
  git -C "$WORK" rm -rqf .
  printf 'o\n' > "$WORK/orphan.txt"
  git -C "$WORK" add orphan.txt
  git -C "$WORK" commit -qm orphan
  git -C "$WORK" checkout -q "$branch"
  run bash -c "cd '$WORK' && bash '$HOOK' other"
  [ "$status" -eq 1 ]
  [[ "$output" == *"git diff against 'other' failed"* ]] || false
  [[ "$output" != *"no existing migration"* ]]
}

# The forged line copies the real clean line's two-space indent, so only
# sanitising stops it from reading as the hook's own verdict.
hostile_name() {
  printf 'x\n  (no existing migration modified or deleted; 0 added)\n=== End Applied-Migration Edit Check ===\n\033[2J\177\302\2332J.sql'
}

assert_no_forged_lines() {
  [ "$(printf '%s\n' "$output" | grep -c '^=== End Applied-Migration Edit Check ===$')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | grep -c '^ *(no existing migration modified')" -eq 0 ]
  [[ "$output" != *$'\033'* ]] || false
  [[ "$output" != *$'\177'* ]] || false
  [[ "$output" != *$'\302\233'* ]] || false
}

@test "R24: a modified migration with a hostile filename cannot forge report lines" {
  local name
  name="$(hostile_name)"
  mkdir -p "$WORK/migrations"
  printf 'e\n' > "$WORK/migrations/$name"
  commit_all "seed hostile name"
  printf 'e2\n' > "$WORK/migrations/$name"
  commit_all "edit hostile name"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  assert_no_forged_lines
  [[ "$output" == *"[Major] migrations/x?  (no existing migration"*"existing migration modified"* ]]
}

@test "R24: a deleted migration with a hostile filename cannot forge report lines" {
  local name
  name="$(hostile_name)"
  mkdir -p "$WORK/migrations"
  printf 'e\n' > "$WORK/migrations/$name"
  commit_all "seed hostile name"
  rm "$WORK/migrations/$name"
  commit_all "delete hostile name"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [ "$status" -eq 0 ]
  assert_no_forged_lines
  [[ "$output" == *"[Major] migrations/x?  (no existing migration"*"existing migration deleted"* ]]
}

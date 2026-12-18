#!/usr/bin/env bats
# Tests for check-migration-edit.sh (R24, applied-migration immutability).
#
# Diff-driven: an existing migration that the branch modifies or deletes is
# a [Major]; a newly added migration and changes outside migration paths are
# silent. One red fixture per check in the hook.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
HOOK="$REPO_ROOT/hooks/check-migration-edit.sh"

setup() {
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
  [[ "$output" != *"[Major]"* ]]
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
  [[ "$output" == *"[Major] db/migrate/20260101_a.rb"* ]]
  [[ "$output" == *"[Major] alembic/versions/abc_b.py"* ]]
}

@test "R24: EXTRA_MIGRATION_PATH_RE extends the migration path set" {
  mkdir -p "$WORK/sql/schema"
  printf 's\n' > "$WORK/sql/schema/001.sql"
  commit_all "seed custom"
  printf 's2\n' > "$WORK/sql/schema/001.sql"
  commit_all "edit custom"
  run bash -c "cd '$WORK' && bash '$HOOK' HEAD~1"
  [[ "$output" != *"[Major]"* ]]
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

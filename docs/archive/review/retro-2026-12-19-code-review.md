# Code Review: retro-2026-12-19
Date: 2026-12-19
Review round: 1

## Changes from Previous Round
Initial review of the retrospective fold (commit ed2c87e). Ollama was unavailable, so no
seed findings and no local pre-screen; all three experts ran a full-diff review.

## Functionality Findings (round 1)
F1 [Major] hooks/check-migration-edit.sh:55,72 — invalid EXTRA_MIGRATION_PATH_RE disables all detection, reports clean (converges Sec F1).
F2 [Major] common-rules.md R58 row + template — trigger/N/A exclude implicit-lock-only changes (FK-checked insert, upsert, trigger) that motivated the rule.
F3 [Major] phases/phase-2-coding.md:381 — R24 MANUAL CHECK still titled "Migration split", mirrors only the narrow trigger (folding item 6).
F4 [Minor] hook ignores T status, misparses C-quoted paths; use -z (converges Sec F2/F3).
F5 [Minor] default path set misses Flyway db/migration/; migration_lock.toml false positive.
F6 [Minor] R24 template Checked branch unsatisfiable when a hook hit is legitimately dismissed.
F7 [Minor] R24 compact row "Never edit an applied migration" absolute vs detail's exception.
F8 [Minor] Perspective Convergence lead-in contradicts item 5.
F9 [Minor] R5 severity lacks Critical tier for security side-effect shapes; folding item 2 unrecorded.
Recurring Issue Check: R1-R58 recorded by the expert (findings at R5, R12, R24, R44, R50, R58).
Seed Finding Disposition: Seed unavailable — no dispositions to record.

## Security Findings (round 1)
F1 [Minor] hooks/check-migration-edit.sh:72 — invalid EXTRA_MIGRATION_PATH_RE: grep exits 2 per line, `|| continue` reads it as non-match; hook prints clean and exits 0 (fail-open, R44). Reproduced with EXTRA_MIGRATION_PATH_RE='['. Fix: validate regex before loop, exit 1.
F2 [Minor] hooks/check-migration-edit.sh:60 — non-ASCII paths are C-quoted under default core.quotePath=true; leading `"` defeats the anchored regex for top-level migrations/. Reproduced. Fix: git -c core.quotePath=false or -z parsing.
F3 [Minor] hooks/check-migration-edit.sh:73 — typechange (T) under a migration path is ignored; no default branch. Reproduced. Fix: treat T like M; default branch flags unknown status.
F4 [Minor][Adjacent] tests/check-migration-edit.bats — no red fixture for F1–F3 (claims dash/invalid ref unpinned).
Notes: allowlist entries match sibling convention; sibling hooks (check-deployment-artifact.sh, check-propagation.sh) lack ^{commit}/-* guard and fail open on diff error (outside diff); R24 "rename to re-sort" applies only to never-applied branch migrations — tie to immutability clause; retro doc leaks no names.
Recurring Issue Check: R1-R58 / RS1-RS7 recorded by the expert; findings at R12 (F3), R40/R47 (F2), R44/R41/RS3 (F1); others Checked or N/A.
Seed Finding Disposition: Seed unavailable — no dispositions to record.

## Testing Findings (round 1)
F1 [Major] tests/check-migration-edit.bats:62,85,94 — non-final [[ ]] vacuous on bash 3.2 (Rails-drop mutation stays green).
F2 [Major] hooks/check-migration-edit.sh:59 — git-diff-failure exit-1 branch untested (orphan base: no merge base).
F3 [Minor] no tests for base==HEAD and path with spaces.
F4 [Minor][Adjacent] quoted non-ASCII paths and T status silent (converges Func F4, Sec F2/F3).
F5 [Minor] fixture not isolated from global git config.
F6 [Minor] RT8.md exclusion conflicts with check-vacuous-denial.sh (audit positive witness flagged).
F7 [Minor] test-gen obligation 11 weaker than RT8.md (dispatch-after, shared state, positive witness).
Mutations run: --no-renames removal -> not ok 3; M case -> 1,6,7; D -> 2,3; added counter -> 4; filter -> 5; EXTRA -> 7; alembic -> 6; Rails drop -> green (F1); diff check neutered -> green (F2).
Deleted preflight freeze test: correct; README "Both pass today" stale; retro doc rerun claim overstated.
Recurring Issue Check: R1-R58 / RT1-RT11 recorded by the expert.
Seed Finding Disposition: Seed unavailable — no dispositions to record.

## Adjacent Findings
- Sec F4 / Test F4 (detector failure modes) — merged into the detector fixes below.
- Sec note: sibling hooks `check-deployment-artifact.sh` and `check-propagation.sh` verify
  the base ref without `^{commit}` or a leading-dash guard and run `git diff ... 2>/dev/null`,
  which fails open on a diff error. Not in this diff; see Resolution Status.

## Quality Warnings
None. Every finding carried a file, line and reproduction.

## Environment Verification Report
N/A — no environment constraints declared.

## Resolution Status

### Convergent: detector fails open (Func F1 Major, Sec F1, Test F2 Major)
- Action: the combined regex is compiled once before the loop and an invalid one exits 1;
  the diff-failure exit is pinned by a no-merge-base test.
- Modified file: hooks/check-migration-edit.sh, tests/check-migration-edit.bats
- Red-proof: neutering the regex guard reds test 15; ignoring the diff's exit status reds 16
  alone.

### Convergent: quoted paths and T status (Func F4, Sec F2/F3, Test F4)
- Action: diff read with `-z` (paths verbatim); `T` treated as `M`; any other status under a
  migration path is reported, never dropped.
- Red-proof: the pre-fix hook reds tests 11 (symlink) and 12 (non-ASCII under default
  quotePath); dropping `T` reds 11.

### Test F1 Major — non-final `[[ ]]` vacuous on bash 3.2
- Action: `|| false` on every non-final `[[ ]]`; status check added before test 7's control.
- Red-proof: dropping the Rails `migrate` alternative now reds test 6 (was green).

### Func F2 Major — R58 missed implicit-lock-only changes
- Action: trigger and N/A branch widened to implicit locks and new FK/trigger/upsert writes.
- Modified file: skills/triangulate/common-rules.md (R58 row, 1161 bytes; template line)

### Func F3 Major — Phase 2 R24 manual check mirrored the old trigger
- Action: retitled "Migration rollout safety", rollout-window and apply-order checks added.
- Modified file: skills/triangulate/phases/phase-2-coding.md

### Minors applied
- Func F5: Flyway `db/migration/` added (test 10); header states the path set is a heuristic.
- Func F6/F7: R24 Checked branch and compact row admit the documented exception.
- Func F8: convergence lead-in bounded by item 5.
- Func F9: R5 gained a Critical tier (row and rule-details).
- Test F3: base==HEAD and spaced-path cases added (tests 13, 14).
- Test F5: fixtures export `GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1`.
- Test F6: RT8.md names the audit-witness false positive of `check-vacuous-denial.sh`.
- Test F7: test-gen obligation 11 adds dispatch-after, no shared state, positive witness.
- Sec note (R24 rename to re-sort): limited to never-applied branch migrations.
- Test note: round-24 README and retro doc §17 no longer overstate preflight rerun-ability.

### Sibling hooks' base-ref handling (Sec adjacent note) — Out of scope
- Anti-Deferral check: out of scope (files not in this diff; the change is a retrospective fold).
- Justification: worst case, an unrelated base ref makes those two advisory hooks print a
  clean report; likelihood low (callers pass `main` or a branch ref); cost-to-fix is a
  separate hook change with its own tests.
- Orchestrator sign-off: recorded for a follow-up hardening PR across `check-*.sh`.

---

# Review round 2
Date: 2026-12-19

## Changes from Previous Round
Round 1 fixes (commit b24f9d5) verified by all three experts. Every claimed red-proof
reproduced; each round-1 finding is resolved. Round 2 raised Minors only.

## Findings
- Func N1 / Sec S6 [Minor, convergent] — the R24 row and template exception dropped
  "unavoidable" (looser than rule-details/R24.md) and the row omitted that a stored-checksum
  rewrite on a shared environment is R31. R43 check: the old wording refused every edit; the
  detail file still refuses an avoidable one, and so now do the row and template.
- Func N2 [Minor] — the Phase 2 R24 pre-step lacked the never-applied dismissal.
- Sec S5 [Minor] — `-z` returns filenames verbatim, so a name carrying a newline or an
  escape sequence could forge report lines (a fake clean line, a fake end marker) and reach
  the terminal.
- Sec note — SIGTERM/SIGHUP left the 0600 temp files behind under bash 3.2.
- Test T2-1 [Minor] — the round-1 log overstated the diff-status red-proof.
- Test T2-2 [Minor] — test-gen obligation 11 still omitted RT8's "a wait the denied outcome
  satisfies" and "an earlier lifecycle signal" exclusions.
- Test note — the `*)` branch is unreachable for a commit-to-commit diff with
  `--no-renames` (only A/D/M/T); it is kept as a defensive branch, untested.

## Resolution Status
- N1/S6: row and template now require "the edit is unavoidable"; row names R31.
- N2: pre-step lists the never-applied dismissal.
- S5: the displayed path has control bytes replaced by `?`; matching still uses the raw
  path. Test 17 pins it: one end marker, no forged clean line, no ESC byte. Red-proof:
  printing the raw path again reds test 17 alone.
- Signals: `trap 'exit 1' HUP INT TERM` routes them through the EXIT cleanup.
- T2-1: log corrected. T2-2: obligation 11 extended.

---

# Review round 3
Date: 2026-12-19

## Changes from Previous Round
All round-2 fixes verified by the three experts (N1/S6, N2, S5, signal cleanup, T2-1, T2-2
resolved). Round 3 found the new forged-line test partly vacuous.

## Findings
- Test T3-1 [Critical] / Sec S8 [Minor], convergent — test 17's forged-clean-line
  assertion anchored on a two-space indent the fixture's forged line lacked, so it passed
  against the unsanitised hook (kept alone, it stayed green under the raw-path mutation).
- Test T3-2 [Minor] — the hostile-name fixture exercised only the M branch and carried no
  DEL byte; a raw path in the D branch, or dropping DEL from the filter, stayed green.
- Sec S7 [Minor] — UTF-8-encoded C1 controls (e.g. `\xc2\x9b`, CSI) passed the filter.
- Func F3-1 [Minor] — the hook's own M/T message still offered the looser exception the
  R24 row and pre-step had dropped.

## Resolution Status
- T3-1/S8: the forged line now copies the real clean line's indent and the assertion
  matches any indent. T3-2: the name carries DEL and a C1 CSI, and a deletion case was
  added (test 18); both share one assertion helper.
- S7: `sed $'s/\xc2[\x80-\x9f]/?/g'` after the `tr`.
- F3-1: the M/T message matches the row (new migration / never applied / unavoidable).
- Red-proofs (single mutations, scratch copy, tree unchanged): raw path everywhere → 17,
  18; raw path in the D branch only → 18; DEL dropped → 17, 18; C1 filter dropped → 17, 18;
  newline kept → 17, 18.
- Full suite before these test-only changes: 1341 tests, 7 failures, all pre-existing
  (identical on main); `check-migration-edit.bats` 18/18 after them.

---

# Review round 4
Date: 2026-12-19

## Changes from Previous Round
Round-3 fixes verified. Functionality and Security: No findings. Testing reproduced every
round-3 red-proof and showed each `assert_no_forged_lines` assertion, and each final
assertion, goes red alone under a single mutation; BSD `sed` under `LC_ALL=C` replaces only
U+0080–U+009F and leaves other multibyte UTF-8 byte-identical.

## Findings
- Test T4-1 [Minor] — reverting the `*)` branch alone to the raw path stays green.

## Resolution Status
### T4-1 [Minor] unexpected-status branch sanitisation untested — Accepted
- Anti-Deferral check: acceptable risk.
- Justification: worst case, a hostile filename forges report lines only through a status
  git does not emit here; likelihood nil for a commit-to-commit diff with `--no-renames`
  (A/D/M/T only, confirmed in rounds 2 and 4); cost-to-fix is a PATH-shimmed fake `git`,
  a test of a fake rather than of git's real output.
- Orchestrator sign-off: the branch stays defensive and uses `$shown` like the others.

## Termination
Round 4 raised no Critical or Major finding and the only Minor is accepted above. Residuals
recorded as outside the threat model: a raw single 8-bit C1 byte (invalid UTF-8, not acted
on by a UTF-8 terminal) and bidi/format characters (change rendering, cannot add a line).
Review complete.

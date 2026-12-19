---
sources: [artifacts]
cursors:
  # Per-repo MINIMUM, per pipeline.md Step 4 — a scalar cannot reconstruct
  # the per-repo map, and only the minimum is safe in the recovery direction.
  artifacts: 2026-07-11T00:00:00Z
---

# Retrospective: artifacts source mining (2026-12-19)

Date: 2026-12-19
Source: `artifacts` (review documents in configured sibling repositories; 413 candidate
files, ~9.3 MB, spanning two repositories). The corpus was ordered by modification time and
cut into 24 partitions of ~400 KB each. One read-only mining sub-agent ran per partition
against the R1–R57 / RS1–RS6 / RT1–RT11 digest, and the orchestrator re-checked `git status
--porcelain` after each returned. No working tree gained anything. Four agents (P01, P10,
P17, P24) were not given a Grep tool and searched with read-only shell commands
(`grep`/`sed`/`cut`) instead. That is a deviation from the enumerated tool set. The tree
check after each of them was clean.

Threads are described below by mechanism, not by artifact filename: the sibling
repositories' filenames carry product vocabulary that does not belong in a committed file
here. Partition IDs (P01–P24) are cited as provenance.

The run also picked up an earlier, uncommitted partial fold of four lessons (R33 trigger
filter, R38 budget composition, R43 widening without a predicate, RT3 property under test).
It was stashed, re-applied on this branch, and is re-dispositioned below against the mined
corpus: each of the four converged with at least two partitions, so it is kept.

Roughly 1,250 candidate lessons were returned. About 1,120 mapped onto existing rows
(`Covered`). That is the expected outcome for a corpus this size against a 75-rule set.
Thirteen mechanisms are folded here: two `Novel` rows (R58, RS7), ten `Extends`, and one
`Extends` to the Perspective Convergence section. Every folded item was raised
independently in two or more partitions. The single-partition remainder is recorded in §15
as deferred.

## 1. A CI trigger filter that omits the gate's own inputs (Extends R33)

**Symptom.** A test or gate was added to a CI job behind a path filter or a change detector.
The filter listed the source tree but not the gate's other inputs: shared constants, a
runbook's SQL, generated infrastructure, the workflow file itself. A change to one of those
inputs could break the property the gate checks, and the job never ran. Four instances
appeared in one partition alone.

**Root cause.** R33 framed reach as "a CI config change must be copied to every duplicate
config". Here no CI file is in the diff, so R33 never fired.

**Fix.** R33 now has two branches. Branch (2), step 6 of `rule-details/R33.md` (new): for
every added or changed gate in a filtered job, list every file that can change its verdict
and confirm each is inside the trigger set. Red-prove it with a one-input diff.

**Disposition.** `Extends-R33`. Converged across P17 A1, P20 A2 and P09 A3; P14 covered.
Procedure extracted to `rule-details/R33.md`.

## 2. Nested deadlines that do not compose (Extends R38 Part 1)

**Symptom.** Work runs inside an enclosing deadline: a processing lease a reaper enforces, a
transaction timeout, a held lock. The per-stage bounds summed past it. A claim lease shorter
than ⌈batch/concurrency⌉ × worst-case item time was reclaimed mid-batch. A per-lock wait,
counted once per statement, multiplied past the transaction timeout. A remaining-budget
computation reached ≤ 0 and was passed downstream as "unlimited". A `Promise.race` timeout
rejected the caller while the operation kept its resources.

**Root cause.** Each bound was reviewed locally. Nothing required the worst-case sum to be
written out against the deadline that encloses it.

**Fix.** R38 Part 1 step 6, "Budget composition": write the worst case as a formula, confirm
it fits, check that work assumed to run in parallel actually does, and reject a non-positive
remaining budget rather than forwarding it.

**Disposition.** `Extends-R38`. Converged across P22 A5, P17 A2, P13 A2, P10 A6, P03 A4 and
P11 A5.

## 3. A widening that no predicate shows (Extends R43)

**Symptom.** A fix repaired a failing path. The old failure (a row invisible to the caller, a
lookup miss, a uniqueness violation) had been the only thing refusing an input class.
Separately, a fix deleted an early check as "redundant" without listing the side effects that
commit between the check's old and new positions.

**Root cause.** R43 fired on a changed boundary predicate. Neither shape changes a predicate,
yet both widen what is accepted.

**Fix.** The R43 row and its template line now include "a failing or denying path made to
succeed" and "a check removed as redundant". Each input the old failure refused must be
refused by a named deliberate control. A uniqueness check is never authority.

**Disposition.** `Extends-R43`. Converged across P03 A2 and P01 A1.

## 4. A test that imports the constant it should pin (Extends RT3)

**Symptom.** A test imported the shared constant whose value was the requirement (a limit,
a timeout, a size). A change to that value then changed the expectation in step, and the
test stayed green.

**Root cause.** RT3 pushed every hardcoded literal in tests toward the shared constant,
including the one case where the literal is the point of the test.

**Fix.** RT3 carve-out: when the value is a requirement, add one literal value-pin beside
the imported use.

**Disposition.** `Extends-RT3`. Converged across P06 A1 and P14 A5.

## 5. Migration rollout safety beyond the additive/strict split (Extends R24, with detector)

**Symptom.** Several distinct shapes appeared, all about the deploy window rather than the
schema:
- A migration-first rolling deploy ran a backfill that missed rows the still-running old
  release kept writing.
- A constraint the old code still needed was dropped in the expand step.
- A `NOT VALID` constraint was assumed inert, yet it was still checked on every update of
  old rows.
- A merge from the base branch reordered timestamped migrations around the branch's own
  state change.
- An already-applied migration was edited (a comment, a fix). Its ledger checksum then
  diverged on every environment that had applied it. In two threads, the "fix" was to
  rewrite the ledger checksum on a shared environment.

**Root cause.** R24 covered only the additive/strict mix inside one migration. Because it was
a `no-inspector` rule in the baseline, a repeat `Extends` could not be folded as prose alone
(folding.md).

**Fix.** R24 was renamed "Migration rollout safety" and extracted to `rule-details/R24.md`.
It covers:
- the mixed-version window (a)–(d), including old-row writers under `NOT VALID`
- applied-migration immutability (a checksum rewrite on a shared environment is an R31
  action)
- integration order after a base merge

The immutability clause got a detector, `hooks/check-migration-edit.sh [base-ref]`. It
reports `M`, `T` and `D` entries under migration paths in `base...HEAD` with `--no-renames`,
so a move shows up as a delete. It reads the diff NUL-separated, so paths are matched
verbatim, and it exits 1 on an invalid ref, a failing diff, or an invalid
`EXTRA_MIGRATION_PATH_RE` rather than reporting clean. It is wired into Phase 2 as a
pre-step, allowed in `settings.json`, and tested by `tests/check-migration-edit.bats` (16
cases). The Phase 2 R24 manual check was widened to the rollout-window clauses, and the `R24
no-inspector` line was removed from the baseline.

**Disposition.** `Extends-R24`. Converged across P12 A2, P22 A3, P20 A4, P04 A1, P03 (extra),
P18 A5, P09 A5 and P23 A2.

## 6. Parity of migration roles and process environment (Extends R16)

**Symptom.** A data migration ran under the production migrate role, which does not bypass
row-level security under `FORCE`. The migration saw zero rows and succeeded doing nothing. CI
migrated as a superuser, so nothing noticed. Separately, a test depended on an environment
variable being absent. The CI job set it, so the test passed or failed for reasons the
developer could not reproduce.

**Fix.** R16 gained two divergence classes, **Migration DML** and **Process environment**.
Every migration data step is run as a production-attribute role and must show a non-zero
effect. Env-dependent tests stub their own environment.

**Disposition.** `Extends-R16`. Converged across P21 A2, P02 A5 and P11 A1.

## 7. Gate verdict aggregation and suppression (Extends R44)

**Symptom.** Four shapes of a gate whose failure did not reach its verdict:
- A parallel harness lost failures in the join: counters in a subshell, errexit cutting the
  join short, a unit never dispatched.
- A runner's retry aggregate laundered an intermittent failure into a pass.
- The gate ran in an errexit-suppressed context (an `if`/`while` condition, either side of
  an AND/OR list). An exhausted retry loop then fell through to a verifier with no subject.
- A hard exit after asynchronous pipe writes truncated the findings report.

**Fix.** `rule-details/R44.md` "Aggregation and suppression" sub-clause (1)–(4):
- the executed-unit set must equal the declared set
- no retry or suppressed context may sit between gate and verdict
- a report needs a terminal marker

**Disposition.** `Extends-R44`. Converged across P10 A1/A2, P13 A5 and P23 A1.

## 8. Denial-path absence: what to exclude, and when to assert (Extends RT8)

**Symptom.** A "must not be called" spy set included the audit write that the denial branch
must itself emit, so the correct implementation failed the test. Separately, an asynchronous
absence was asserted after a fixed sleep, or after a wait that the denied outcome also
satisfies. Such a test passes whether or not the gate works.

**Fix.** `rule-details/RT8.md` gained "What the not-executed set excludes" (derive it from the
denial branch) and "When the absence may be asserted": order it behind a distinguishable
positive control, never a fixed wait.

**Disposition.** `Extends-RT8`. Converged across P16 A1, P19 A6 and P08 A2.

## 9. Supersession tokens captured too late (Extends R38 Part 2)

**Symptom.** A generation token guarding a deferred task (debounce, timer, animation frame)
was read inside the callback, not at enqueue. The task therefore saw the already-bumped value
and ran as the newest request. A teardown superseded only tasks already running. Separately,
two schedulers assumed to keep their nominal order did not: a paused frame callback in a
hidden tab, an early timer, a delay over 2³¹−1 ms clamped to 1 ms.

**Fix.** R38 Part 2 step 4a:
- capture the token at enqueue
- every superseding mutator cancels pending deferred tasks
- never rely on cross-scheduler order
- test teardown before the callback fires

**Disposition.** `Extends-R38`. Converged across P08 A1, P06 A2 and P14 A1.

## 10. Side effects decoupled from the write they depend on (Extends R5)

**Symptom.** Four shapes:
- **Retry reachability:** a post-commit security side effect never ran on retry, because the
  transition guard saw the write as already applied.
- **Returned rows:** effects after a compare-and-swap were keyed on the pre-read set, not on
  the rows the write returned.
- **Winner gating:** a side effect after a dedup insert (`ON CONFLICT DO NOTHING`) was gated
  on "processed" rather than "this call won", so a webhook fired twice.
- **Coupling direction:** a best-effort effect, joined atomically with a self-healing safety
  transition, rolled the safety transition back when it failed.

**Fix.** R5 was renamed to cover side-effect coupling and extracted to `rule-details/R5.md`
with shapes (a)–(d) and their tests. Its severity gained a Critical tier for a security
transition (revocation, containment, its audit record) that never runs or is rolled back.

**Disposition.** `Extends-R5`. Converged across P22 A1/A2, P13 A3 and P14 A2.

## 11. Lock acquisition order not derived (Novel → R58)

**Symptom.** Concurrent writers deadlocked or timed out on locks that no line in the diff
takes explicitly: a foreign-key check's share lock on the parent row, a deferred trigger's
lock at COMMIT, an upsert's conflict lock, an advisory lock taken inside a trigger. In
another thread, one advisory-lock key (a bare entity id) was reused for two unrelated
purposes, so one purpose's hold time ran into the other's timeout. A test harness's own
holders also used the production key prefix.

**Root cause.** No rule required the lock sequence of each participating transaction to be
written out. R5 and R51 cover the read/write interval, not ordering between writers.

**Fix.** New **R58**. It fires on implicit locks too, so a diff that only adds an
FK-checked write, an upsert, or a trigger cannot answer N/A:
- write every writer's lock sequence, including implicit locks
- one global order must hold
- coordination keys are purpose-namespaced
- hold time is checked against the waiter's timeout
- the harness uses its own key prefix
- a race cell parks one transaction between its locks and observes the wait

Severity is Major, or Critical when the victim is a security writer.

**Disposition.** `Novel`. Converged across P22 A6, P20 A1 and P18 A4. Grep evidence: R5, R38
and R51 contain no lock-order obligation.

## 12. Secrets carried through observable channels (Novel → RS7)

**Symptom.** A secret reached a sink that another principal or a later process can read:
- argv, and with it the process list
- environment inherited by children
- shell xtrace
- the receiver's statement log, error log and query-statistics view (a role password as a
  literal in DDL)
- dry-run stderr and build artifacts
- error messages that embed the rejected input: a decrypted payload's parse error, a
  third-party error string carrying identifiers

**Root cause.** RS1–RS6 cover storage, comparison and transport of secrets. None covers the
side channels a secret crosses on its way to the intended consumer. The receiver's own logging
is the one most often missed.

**Fix.** New **RS7**: list every channel the secret crosses, keep only closed enumerations in
privileged sinks, and test with a sentinel secret plus a positive control. Severity is Major,
or Critical when another principal can read the sink or it outlives the process.

**Disposition.** `Novel`. Converged across P05 A1, P16 A3, P03 A1, P02 A3 and P23 A4.

## 13. Convergence corroborates the finding, not its mechanism (Extends Perspective Convergence)

**Symptom.** Two experts agreed on a finding and on its cause. Both had read the same
misleading comment or queried the same incomplete source. The cause was wrong and the
agreed-upon remedy was a no-op.

**Fix.** Perspective Convergence item 5: agreement shows a defect exists at the location. It
does not verify a shared causal claim or a commonly derived fix; verify the mechanism
independently.

**Disposition.** `Extends`, against a section rather than a rule ID. Converged across P09 A4
and P02 A4.

## 14. Out of scope: plan over-specification and review saturation

Six partitions (P12 A4, P10 A7, P13 A7, P01 A7, P15 A6, P05 A4) reported the same process
pattern. Plans were grown until review found defects in the plan's own machinery. Later
rounds found defects in the previous round's fixes. Rising Criticals all traced to one
sub-contract that should have been split. This is the saturation guidance already in
`phases/phase-1-plan.md` (folded by the 2026-08-02 run). Dispositioned `Covered`, with no
change.

P23 A5 (a stop trigger in R47 not acted on) is the same process shape, also `Covered`.

## 15. Deferred — real, non-convergent, recorded for a later run

Each was raised in one partition only, or targets a rule that cannot take prose. Recorded
so the next run does not re-litigate.

| # | Target | Mechanism | Provenance |
|---|---|---|---|
| D1 | R55 | Producer side, and removal: a generator fills the key whose absence is the signal; removing an overloaded failure value drops an incidental guard. **R55 is `no-inspector`**: a repeat `Extends` needs a detector first. | P18 A3, P01 A2 |
| D2 | Novel | A committed mutation reported as failed; an indeterminate outcome treated as a refusal. Classify three ways: definite refusal, committed, unknown → resync. | P24 A2 |
| D3 | Novel | A re-auth check comparing a value derivable from session state (a tautology). | P24 A3 |
| D4 | R7 | A deletion gate built on `git diff` misses removals hidden by rename pairing. | P24 A1 |
| D5 | Novel | A detection signal behind a runtime emission threshold: zero events means silenced. | P21 A1 |
| D6 | R47 | A shape gate pinning platform config that the platform's own validator rejects (the accept direction). | P21 A3 |
| D7 | Novel | A restore writes the selector (version tag, key id) without its governed tuple. | P07 A2 |
| D8 | Novel | Zero-lifetime state: new persisted state destroyed by a sibling sweep in the same cycle. | P07 A3 |
| D9 | R25 | A cache-hit early return with a looser hydrate schema bypasses fail-closed normalisation. | P07 A1 |
| D10 | Novel | A bearer credential sent to a non-issuer host, including via redirect. | P22 A4 |
| D11 | Novel | A cross-tenant oracle: refusals discriminating on another principal's state. | P03 A3 |
| D12 | Novel / RS2 | Rate limiter: unbounded work on the refusal path; a key chosen by the client. | P01 A3, P14 A3 |
| D13 | Novel | An attempt counter stored where the failure undoes it (a rolled-back transaction). | P15 A1 |
| D14 | Novel | A positional relation (adjacent, nearest) computed over a filtered list. | P15 A3 |
| D15 | Novel | A security confirmation completable by input begun before arming. | P15 A5 |
| D16 | R38 | An error classifier whose permissive default overwrites a good persisted snapshot. | P15 A2 |
| D17 | R47 | A provenance guarantee enforced by a shape predicate or a caller-supplied anchor. | P04 A2 |
| D18 | Novel | A shipped build carrying gitignored files copied verbatim. | P08 A3 |
| D19 | Novel | A subject resolved in an auth hook that runs before the framework's binding check. | P17 A3 |
| D20 | R39 / R54 | A credential scope change checked only at issue; an ambient per-statement setting leaking to the rest of the transaction. | P17 A4, A5 |
| D21 | R18 | Gate allowlist entries not stale-checked nor keyed to the narrowest unit. | P16 A2 |
| D22 | Novel | A dependency that now executes in the build, outside the supply-chain gate's scope; a privileged CI job running third-party install code. | P10 A4, P13 A4 |
| D23 | R49 / RS3 | A review-gated allowance with unreviewed enforcing logic; a guard keyed on an optional companion field. | P10 A5, A3 |
| D24 | Novel | Fire-and-forget moved to a durable queue keeps send-time assumptions. | P13 A1 |
| D25 | Novel | Calendar arithmetic across TZ/DST; bulk re-scoping selected by container, not owner. | P19 A3, A4 |
| D26 | R14 / R35 | Non-DB runtime principals' grants; manual runbook steps bypassing the deploy entry point. | P19 A2, A1 |
| D27 | R40 / R14 | UTF-16 truncation producing a lone surrogate; a table-level REVOKE wiping column grants. | P11 A2, A3 |
| D28 | Novel | Attribution from an effective identity swapped during a cascade. | P11 A4 |
| D29 | R46 / R38 | A co-occurrence guard at container scope; a strictest-fallback policy on load failure. | P09 A1, A2 |
| D30 | R50 / RT7 | A deployed verifier healthy on zero subjects; a declarative Deny on an optional key binding nothing. | P18 A1, A2 |
| D31 | RT7 / R42 | A red-proof destroying shared backing state; derivation recall validated against a seed. | P02 A1, A2 |
| D32 | Novel | A plan's forbidden pattern matching the correct fix. | P02 A6 |
| D33 | R48 / R49 | A declarative overlap resolved by silent order; a refactor relocating the subject into a gate's blind spot; narrowing as the default overclaim remedy. | P05 A3, P14 A4, P05 A4 |
| D34 | Novel | Step-order and dry-run parity in sequential operator scripts. | P05 A2 |
| D35 | R29 | Post-change line ranges in multi-round artifacts going stale. | P01 A4 |
| D36 | Novel | A validator never exercised at its declared maximum size. | P23 A3 |
| D37 | RT11 | A deny test whose precondition is supplied by another suite's residue. | P20 A3 |
| D38 | Novel | A constraint-violation catch inside an interactive transaction that cannot recover. | P12 A1 |

Minor single-partition items (duplicate JSON keys, a secret file mode set only on create,
one error code for terminal vs transient outcomes, birthday collisions in random test ids, a
human wait held inside a transaction, and similar) are recorded in the partition reports
only.

## 16. Disposition summary

| Disposition | Count | Notes |
|---|---|---|
| `Covered-by-<id>` | ~1,120 | Per-partition counts are approximate. They include the process cluster of §14. |
| `Extends` folded | 11 | R33, R38 ×2, R43, RT3, R24, R16, R44, RT8, R5, Perspective Convergence. |
| `Novel` folded | 2 | R58, RS7. |
| Deferred | 38 rows (~55 candidates) | §15. |
| `Out-of-scope` | ~8 | Plan and review process (§14), plus branch-local notes. |

## 17. Standard pass 2 (non-primary skills) and pass 3 (cross-port)

**Pass 3: `test-gen`.** Obligation 11 (RT8) gained the two RT8 extensions as generation
obligations: leave out of the must-not-run set what the denial branch must emit, and order an
asynchronous absence behind a positive control, never a fixed wait. The RT3 value-pin is not
ported. test-gen has no obligation that pushes toward imported constants, so there is nothing
to carve out.

**No owner skill for the rest.** R58, RS7, R5, R24 and R16 describe production-code and
deployment shapes that no skill in `skills/` authors. They stay review-time obligations.

**Pass 2.** No non-primary skill consumes these lessons procedurally, so pass 2 made no
change.

**Test-suite housekeeping.** `tests/round-24-preflight.bats` pinned the live catalogue
to the Round 24 arm commit ("the live catalogue has not drifted from the arm commit"). That
assertion goes red on every fold by construction. Round 24 concluded, so the freeze test was
removed. The other preflight tests read the arm commit through `git show`, so they keep
passing; the preflight script itself cannot pass again once the round has run, and the
round's README now says so.

## 18. Mechanical detectability

- **R24 (applied-migration immutability)**: implemented, `hooks/check-migration-edit.sh`.
  Coverage bound: path-pattern based, so a project that keeps migrations elsewhere needs
  `EXTRA_MIGRATION_PATH_RE`. The rollout-window and integration-order clauses are semantic and
  not covered.
- **R58**: implicit locks are a property of the schema (FK, triggers) and the engine, not of
  the diff text. Lock order needs every concurrent writer, most of which are outside the diff.
- **RS7**: a secret is a value-flow property. Argv/env spellings are greppable per language,
  but a grep fires on every legitimate non-secret argument, and the receiver-side logging
  channel is not in the diff at all.
- **R33(2)**: deciding which files can change a gate's verdict needs the gate's dependency
  closure. Path filters are parseable, but the inputs they must cover are not.
- **R5, R38, R43, R16, RT3, RT8, Convergence item 5**: each is a semantic or runtime property
  (retry reachability, budget sums, a refusal-by-failure, the effective role, whether a
  constant is a requirement, the denial branch's own effects, shared reasoning) with no
  syntactic marker.
- **R44 sub-clause (3)**: errexit-suppressed contexts are syntactically visible in shell, but
  whether a gate's status reaches the verdict needs data-flow through the script. That is
  deferred, not implemented, because the false-positive rate on `if cmd; then` is the whole
  population.

## 19. Self-review (triangulate Phase 3)

Three experts reviewed the branch in one round; the log is
`docs/archive/review/retro-2026-12-19-code-review.md`. All three converged on the new
detector failing open: an invalid `EXTRA_MIGRATION_PATH_RE` made `grep` exit 2 on every
path, which the loop read as "not a migration", and a C-quoted non-ASCII path or a `T`
status went unreported. The testing expert found that a non-final `[[ ]]` cannot fail a bats
test on bash 3.2, which left the Rails path alternative unguarded, and that the diff-failure
exit was untested. The rule-text findings were R58 not firing on implicit-lock-only
changes, the Phase 2 R24 manual check still mirroring the old trigger, R24's absolute
"never edit" against its own documented exception, R5 lacking a Critical tier, and the
convergence lead-in contradicting the new item 5. All were fixed in the same round, each
detector change with a red-proved test.

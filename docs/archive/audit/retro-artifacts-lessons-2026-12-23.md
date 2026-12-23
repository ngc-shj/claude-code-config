---
sources: [artifacts]
cursors:
  # Per-repo MINIMUM, per pipeline.md Step 4 — a scalar cannot reconstruct
  # the per-repo map, and only the minimum is safe in the recovery direction.
  artifacts: 2026-12-16T16:11:38Z
---

# Retrospective: artifacts source mining (2026-12-23)

Date: 2026-12-23
Source: `artifacts` (review documents in configured sibling repositories).

## Scope, and why it is narrower than the prescreen

The prescreen returned 458 candidate files (~13.3 MB). Almost all of them were already
mined by the 2026-12-19 run (413 files, 24 partitions): that run never reached Step 9, so
the state file still held its August cursor and the prescreen re-offered the whole corpus.
Re-mining it would have cost ~30 sub-agents to rediscover what
`retro-artifacts-lessons-2026-12-19.md` already dispositioned.

This run mined only the files whose modification time is after the start of the
2026-12-19 run: 22 files, ~470 KB, in two partitions (P1: 11 files, P2: 11 files). Every
file at or before that point was on disk when the 12-19 run read the corpus, so nothing is
skipped. Step 9 of this run writes the prescreen's per-repo high water, which repairs the
stale cursor.

The local LLM was unreachable (the configured model was not served), so the prescreen
emitted a file list without summaries. Both mining agents were Explore agents: no Edit or
Write tool. Neither had Grep, so both checked coverage by reading the full table rows
instead. P1 had Bash available and was told not to use it. `git status --porcelain` over
this repository and the sibling repositories was unchanged after each agent returned.

Threads are described by mechanism, not by artifact filename, as in the 12-19 run.

## Lessons

### 1. Enforcement installed for future transitions leaves existing violators untouched

- **Symptom**: a migration added triggers that durably revoke a credential when its
  issuer loses authority. Credentials whose issuer had already lost authority before the
  deploy were only refused at read time, never revoked, so restoring the issuer's role
  later revived them. The fix-round backfill then had its own gap: a demotion committing
  between the backfill's snapshot and `CREATE TRIGGER` escaped both. That took a second
  review round to find.
- **Root cause**: the plan treated "the trigger enforces from now on" plus "the read-time
  check is the backstop" as complete. A refusal is not a revocation.
- **Fix**: the same migration backfills rows already in the state the enforcement would
  have produced, under a source-table lock taken before the backfill's snapshot and held
  until commit. Test that a pre-existing violator is backfilled, and pin from the
  migration text that the lock comes before the backfill.
- **Disposition**: `Extends-R24`. R24's rollout-window clauses cover rows written by old
  code during a mixed-version window. They do not cover a single-version migration whose
  enforcement acts only on future transitions. Provenance: P2.

### 2. A surviving mutant dismissed as "redundant layer" or "equivalent" without evidence

- **Symptom**: four survivors of a layered check were accepted as deliberate redundancy
  ("no fixture can produce a candidate only one layer refuses"). The next round built real
  repository state that one layer alone refuses, for three of the four. A survivor called
  equivalent ("differs only on inputs the shell rejects") was refuted two rounds later by
  a form the shell accepts, and that form failed open.
- **Root cause**: RT7's six proof criteria govern a red. Nothing governed how a green may
  be dismissed.
- **Fix**: dismissing a survivor requires a recorded attempt, per layer, to build an input
  only the mutated clause refuses. For "equivalent", the inputs claimed invalid must be
  executed against the authoritative interpreter.
- **Disposition**: `Extends-RT7`, as shape (h). A search of RT7's detail file for
  `equivalent|redundan|surviv` found nothing about dismissal. Provenance: P2.

### 3. An allow/skip branch that reads values the adversary can write

- **Symptom**: a control declared as a tripwire against a party able to write the
  database skipped the human's out-of-band confirmation whenever two stored fingerprints
  agreed. Both values were writable by that party. Plan review had flagged the circularity
  and fixed it on the create path, but it came back on the sibling refresh and bulk paths
  and was caught only in code review. In the same feature, the full expected answer of the
  confirmation was displayed on three other screens, so the check reduced to copy-paste.
- **Root cause**: R49 makes the reviewer declare the control's class and calibrate claims
  about it. It does not make the reviewer trace where the inputs of the control's
  shortcut branches come from.
- **Fix**: for a control declared against an adversary, trace every allow/skip-branch
  input to its writer, per branch and per entry point. For a knowledge check, list every
  surface of the checked channel that emits the expected answer.
- **Disposition**: `Extends-R49`, as clause (3). The re-emission half could also have been
  argued as `Covered-by-R3`. It is folded here because the member set (surfaces emitting
  the answer) is defined by the control, not by a code pattern. Grep evidence for
  `writable by|can write|skip branch` over the catalogue: the only hit is R51, which is
  about path traversal, not branch inputs. Provenance: P1.

### 4. A client deciding "changed" by different semantics than the server classifying by it

- **Symptom**: the server decided the authorization class of an update by what changed (a
  policy-gated edit versus a toggle that is always allowed). One client sent every field
  on every save. The other decided "changed" on trimmed values, so a record stored as
  padded text sent untouched fields on a toggle. The request was classified as the gated
  edit and refused, which made the containment action the policy guarantees unreachable.
  Sending every field also re-stamped a provenance column.
- **Root cause**: the client's notion of "changed" is a second adjudicator of the predicate
  the server's verdict depends on, with different semantics. Unit tests used canonical
  stored values, the region where the two agree.
- **Fix**: the client sends a minimal diff of raw input against the values it loaded. Test
  with stored values that are non-canonical under the client's normalisation.
- **Disposition**: `Extends-R48`, as a client-side predictor sub-clause. The mining agent
  proposed `Novel`. It is folded into R48 instead because the shape is R48's (one
  predicate, two semantics, the verdict following whichever ran). A grep for
  `request body|submitted field|changed field|minimal (diff|body)|authorization class`
  found no row. Provenance: P2.

### 5. An integrity context taken from the payload it authenticates

- **Symptom**: the client built its AEAD additional data and its unwrap context from the
  identifiers in the server's response. A substituted response carrying another object
  the same principal can decrypt passed, and the secret went to the variable mapped to a
  different object.
- **Fix**: binding-context values come from what the requester asked for, or must equal it
  before unwrap. Pair the test so that the swap is refused only because of the equality
  check.
- **Disposition**: `Extends-RS5`. RS5's remedy was a floor, maximum or whitelist, none of
  which bounds a binding context. RS5 sat on the extraction baseline with its procedure
  inline, so the fold extracts it into `rule-details/RS5.md` and drops it from the baseline
  rather than growing the inline row. Grep for `AAD|additional data|audience`: one hit, in
  R37's list of jargon terms. Provenance: P1.

### 6. The zero-filled buffer was not the one the primitive received

- **Symptom**: an unwrapped key was zero-filled in a `finally` block, but a conversion
  helper copied it before import, and the copy was never wiped. Removing the existing
  zero-fill left the suite green. Writing that missing test exposed the copy.
- **Fix**: follow the bytes to the primitive's argument. Wipe every copy, or pass a view.
  Test by capturing the argument the primitive receives.
- **Disposition**: `Extends-R39`. The intermediate-buffer sub-clause named kinds of buffer
  to wipe, not the copies made on the way. Grep for `conversion helper|copies`: one hit, in
  RT7 (mutation arms). R39's `N/A` branch ("no secret holders crossing lock/…") could also
  be answered for a diff that only has decode-time buffers, so it was tightened too.
  Provenance: P1.

### 7. Control bytes in untrusted strings reaching a line-oriented report

- **Symptom**: a hook in this repository printed file names verbatim, so a crafted name
  could forge report lines or reach the terminal. Closing it took three review rounds:
  first the raw print, then a vacuous forged-line test (an indentation mismatch), then C1
  controls in their UTF-8 encoding slipping past a byte filter.
- **Fix**: neutralise the whole control set (C0 including newline, DEL, C1 in 8-bit and
  UTF-8 encodings). Match on the raw value and display the sanitised one. Write one fixture
  per class, plus a forged line that copies the real format exactly.
- **Disposition**: `Extends-RS6`, with the pattern widened to "control bytes in
  line-oriented output". RS6 was about escape ordering only. The two share the
  incomplete-sanitization shape: a filter names some members of a class that is closed
  and enumerable. A grep for `control char|terminal escape|line injection` found no row.
  Provenance: P1.

## Not folded

- **Per-request identity mocked process-globally in a concurrency test** (P2): both
  requests in a race test answered the identity lookup from a shared mock, so they ran as
  one principal. The author caught it before review. Recorded as an `Extends-RT4`
  candidate, not folded: no review missed it, and nothing shows a round fixing it wrong.
- **Two fixture ids sharing one value** (P2): `Covered-by-RT1`, which requires an
  independently written expected value.
- **Config-relative paths resolved against the launcher's cwd** (P1): an unattended
  scheduler starts in `/`. The planned unattended manual run caught it, which is R35 doing
  its job. `Covered-by-R35`.
- **An error path resetting an irreversible choice to a valid default** (P1):
  `Out-of-scope`. This is product-UI semantics, Minor, and normal review caught it.
- **No prompt-injection content** was found in either partition.

Covered items, compact. P1 had 35 and P2 had 29. They included R2, R3, R5, R11, R12,
R16, R17, R19, R29, R33, R34, R35, R37, R38(3), R41, R42, R43, R44, R46, R47, R48, R50,
R51, R53, R54, R55, R58, RS7, RT1, RT2, RT4, RT5, RT7, RT8 and RT10. The detail stays in the
partition reports.

## Process observations (not rule rows)

1. **Late expert reports.** In two reviews an expert report arrived after the round's
   fixes were committed. In one of them, 10 of the late report's 13 repros still failed open
   against the committed head. The triangulate phase files have no step that holds a
   round's fix commit until every expert has reported. Recorded rather than folded: it is
   two instances, and the orchestration fix needs its own design.
2. **The R47 stop signal was not applied to a non-boundary lint.** A portability scanner
   reimplemented shell quoting over nine rounds while the sibling design pivoted to a
   monotone shape in round 2. R47's stop-patching signal already covers this. The lesson
   is that the reviewers cited it and did not act on it. That is a matter of attention,
   not of rule text.
3. **Self-seeding rounds** recurred in two plan reviews. The 2026-12-20 change to the
   review-loop stopping rule already addresses this, so nothing is added.
4. **Experts without Grep cannot extract single rows.** Both mining agents and two review
   experts read the whole rule table because no Grep tool was offered. The digest's
   extraction command assumes one. Recorded for the retrospect skill. The agent type is a
   host property, not something this repository's text controls.
5. **The local LLM seed and merge step was unavailable** in three reviews and in this
   prescreen. Deduplication was done by hand. This is a tooling reliability item.

## Cross-port (pass 3)

- RT7 (h) → `skills/test-gen/SKILL.md` obligation 16: a green mutant is reported as a gap,
  with the same evidence bar for "redundant" and "equivalent".
- R49 (3) → `phases/phase-1-plan.md`, beside the Control class field: when the plan names
  an adversary, it lists each allow/skip branch's inputs and their writers.
- R24 → `phases/phase-2-coding.md` R24 manual check.
- R39, R48, RS5, RS6: not ported to test-gen. Their test prescriptions (a spy on the
  primitive's argument, the server's real classifier fed the client's body, a paired swap
  test, one fixture per control class plus must-survive text) are specific to one kind of
  production code each, and test-gen's obligations are framework- and domain-agnostic
  generation rules; a reviewer applying the rule is where the prescription fires. RT7 (h)
  was ported because it governs every mutation claim test-gen makes.

## Detection hooks

None added. Lessons 1–6 turn on data flow (who writes an input, which buffer a primitive
receives, whether a context comes from the verified payload) or on a review-time decision
(lesson 2), which a diff scan cannot decide. Lesson 7 is partly decidable: a print of an
untrusted variable without a sanitiser. But "untrusted" is the inference no regex makes,
so a hook would either flag every `printf` or miss the case.

## Disposition summary

| Disposition | Count | Items |
|-------------|-------|-------|
| `Extends-<id>` (folded) | 7 | R24, RT7, R49, R48, RS5, R39, RS6 |
| `Extends-<id>` (recorded, not folded) | 1 | RT4 |
| `Covered-by-<id>` | ~66 | 64 partition-compact items plus the fixture-id and cwd items above; approximate |
| `Novel` | 0 | The one `Novel` proposal was re-dispositioned to `Extends-R48` |
| `Out-of-scope` | 1 | UI reset semantics |

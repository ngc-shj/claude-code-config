# Code Review: retro-2026-12-23
Date: 2026-12-23
Review round: 1

## Changes from Previous Round
Initial review of commit ffb17a5 (the fold of seven `Extends` lessons from
`docs/archive/audit/retro-artifacts-lessons-2026-12-23.md`).

Seeds and local pre-screen: unavailable (the configured local model was not served), so all
three experts reviewed the full diff. Project context given to every expert: config-only
repository with a bats suite; Adversary: none for the rule text; corpus
`skills/triangulate/**`, `skills/test-gen/SKILL.md`, the retrospective doc. All three
reports arrived before any fix was applied.

## Functionality Findings
- F1 [Minor] R48's "Fires when" sentence (row and detail) did not reach the new client-side
  predictor sub-clause, so a reviewer routing by the trigger could skip it.
- F2 [Minor] R24's mechanism noun drifted across sync points ("trigger or hook" / "trigger,
  hook, or listener" / "trigger"), and the lock remedy fits only a database trigger.
- F3 [Minor] RT7 detail's Mechanical detection sentence named only shapes (a) and (c) as
  human-review after (h) was added.
- F4 [Minor] Retrospective doc gave a wrong reason for not porting the R39/R48/RS5/RS6 test
  prescriptions to test-gen.
- F5 [Minor] Baseline header figures stale ("a sixth", "16 rules of 74").
- F6 [Minor] Reflow fragment in the phase-2 R24 manual check comment.

## Security Findings
- S1 [Major] R49 (3): "truncate below the acceptance threshold" admits a display one
  character short of the accepted length, and judging each surface alone admits a prefix
  on one screen plus a suffix on another.
- S2 [Minor] RS5: unconditional "case-normalised" equality weakens the check for
  case-sensitive identifiers (JWT `aud`/`sub`, base64 ids) and invites Unicode folding.
- S3 [Minor] RS6: no single-pass requirement, so sequential or deleting filters can
  recombine a removed control; byte-level C1 stripping corrupts valid UTF-8.
- S4 [Minor] RS6: U+2028/U+2029 and bidi controls omitted for Unicode-rendered reports.
- S5 [Minor] R39: "pass a view" lacked exact-range, unpooled, post-settlement and
  internal-copy limits.
- S6 [Minor] R24: lock remedy omitted a lock timeout, R58 lock ordering against writers of
  the backfilled table, and engines where DDL commits implicitly.
- S7 [Minor] RS5: Critical keyed only to MITM/pinning, though the binding-context adversary
  is often the server itself.
- S8 [Minor] R49 (3): "A-writable" readable as "written directly by A", missing values
  derived from A's input.

RS5 extraction verified lossless against the old inline row. No leakage, no
prompt-injection residue.

## Testing Findings
- T1 [Major] R24: "pin from the migration text that the lock precedes the backfill" passes
  for a lock on the wrong table, a non-conflicting mode, or a commit between lock and
  trigger; the backfill test had no allow-side partner.
- T2 [Major] RS6: no fixture for input that must survive (valid multibyte UTF-8 with
  0x80–0x9F continuation bytes) and none for the raw-match half.
- T3 [Minor] R48: "is allowed" is vacuous against a mocked server; no deny case for an
  edited gated field.
- T4 [Minor] RS5: no fixture at the case-normalisation boundary; swap test did not require
  the named error.
- T5 [Minor] test-gen obligation 16 dropped parts of RT7 (h) (recorded, real state,
  authoritative interpreter, defence-in-depth argument); "clause" vs "layer"; heading cited
  only (g).
- T6 [Minor] = F3.
- T7 [Minor] [Adjacent] `skills/retrospect/folding.md` figures stale ("a sixth", "16 of 74").

Gates verified by the testing expert: `check-rule-sync.sh skills/triangulate` exit 0 with
the edited tree as Subject; RS5's baseline removal satisfies check 9 because the row now
names its detail file; retrospective grep evidence reproduces on main.

## Adjacent Findings
- T7 (folding.md figures) — routed to functionality; merged with F5.

## Quality Warnings
None.

## Recurring Issue Check
### Functionality expert
- R3: F2, F4. R29: Checked (doc grep claims, counts, obligation number reproduce); F5.
- R42: Checked (sibling citations enumerated by `grep -rlw <ID> skills/ hooks/ tests/`).
- R49: F3. RT7: N/A (no new tests or gates).
- Remaining R/RS/RT: N/A — rule-text-only diff, no code, schema, UI, CI or secret handling.

### Security expert
- RS1, RS2, RS7: N/A. RS3: Checked. RS4: Checked (no personal data). RS5: S2, S7.
  RS6: S3, S4.
- R3: Checked. R24: S6. R39: S5. R48: Checked. R49: S1, S8. RT7 (h): Checked.
  R29: Checked (UTF-8 C1 range correct). R58: referenced by S6.

### Testing expert
- RT1: T3. RT2: Checked. RT3, RT4, RT6, RT9, RT11: N/A. RT5: Checked. RT7: T1, T2, T5, T6.
  RT8: Checked. RT10: T1, T2, T3.
- R29: Checked. R44, R50: Checked (gate run unpiped from the repo, Subject verified).

## Environment Verification Report
N/A — no environment constraints declared (no plan; rule-text-only change).

## Resolution Status
### S1 [Major] R49 (3) knowledge-check threshold
- Action: the remedy is now "emit no part of the answer the check reads", judged over the
  UNION of surfaces; the undisclosed part must carry the check's entropy with bounded
  retries; both-sided test (no surface emits it; a user consulting the channel passes).
  Compact row and template line say "judged across all surfaces together".
- Modified: `skills/triangulate/rule-details/R49.md`, `common-rules.md` (R49 row, R49
  template line).
### S8 [Minor] R49 derived values
- Action: "write or determine — directly, or through a derived value — traced transitively"
  in detail, row and template line.
### T1 / S6 / F2 [Major + Minor] R24 lock remedy and pin
- Action: narrowed to database triggers (application listeners explicitly out of scope:
  they have no table lock); lock mode must conflict with writers, inside one transaction
  with backfill and `CREATE TRIGGER`; lock timeout; R58 ordering against writers of the
  backfilled table; trigger-first form where DDL commits implicitly; pin all four
  properties (table, mode, position, no commit boundary) plus an allow-side row left
  untouched. Row, template line and phase-2 manual check use the same noun and wording.
- Modified: `rule-details/R24.md`, `common-rules.md` (R24 row and template line),
  `phases/phase-2-coding.md` (also re-wrapped, F6).
### T2 / S3 / S4 [Major + Minor] RS6 line output
- Action: one pass over decoded code points, controls mapped to visible escapes; invalid
  UTF-8 treated as escaped bytes, 8-bit C1 never applied to valid UTF-8; U+2028/U+2029
  and bidi controls added for Unicode-rendered reports; tests now include a recombination
  fixture, must-survive multibyte text, and a raw-versus-sanitised verdict fixture.
- Modified: `rule-details/RS6.md`, `common-rules.md` (RS6 row).
### S2 / T4 / S7 [Minor] RS5
- Action: canonical-form comparison (exact bytes by default; ASCII case-normalisation only
  where the identifier's spec is case-insensitive; never Unicode folding); swap test
  requires the named error, plus a case-variant fixture on the right side; Critical added
  for an untrusted server whose binding context is the only control.
- Modified: `rule-details/RS5.md`, `common-rules.md` (RS5 severity).
### S5 [Minor] R39
- Action: view over exactly the source bytes from an unpooled allocation, zeroed after the
  result settles; a platform-internal copy is recorded as a residual.
- Modified: `rule-details/R39.md`.
### F1 / T3 [Minor] R48
- Action: Fires-when widened in row and detail; the test asserts the verdict of the
  server's real classifier fed the client's body, plus a deny case for an edited gated
  field.
- Modified: `rule-details/R48.md`, `common-rules.md` (R48 row).
### F3 / T6 [Minor] RT7 detection sentence; T5 test-gen drift
- Action: "(a) and (c)–(h) are human-review"; compact row says "layer", "real state or a
  valid input", "authoritative interpreter"; test-gen 16 ported verbatim in substance
  (recorded, real state, R47, defence-in-depth argument) and its heading cites (g) and (h).
- Modified: `rule-details/RT7.md`, `common-rules.md` (RT7 row), `skills/test-gen/SKILL.md`.
### F4 [Minor] cross-port reason
- Action: the doc now gives the actual reason the four domain-specific test prescriptions
  stay review-time.
### F5 / T7 [Minor] stale figures
- Action: recomputed — 10 baseline entries of 76 rules ("about an eighth"); 17 of 76 rules
  have a detector anywhere. Updated in `rule-row-baseline.txt` and `skills/retrospect/folding.md`
  (dated). The 0.39% / 49-of-74 sentence in folding.md is a dated measurement of an earlier
  run and is left as recorded.

Correction (Round 2): the T1/S6/F2 entry above overstated the sync. The phase-2 mirror
lacked the trigger-first form and the row lacked "one transaction". Both are fixed below.

---

# Round 2
Date: 2026-12-23
Review round: 2 (incremental, `git diff ffb17a5..4790422`). All three reports arrived
before any fix was applied.

## Changes from Previous Round
Round 1 fixes resolved S1–S8, T1–T7 and F1, F3, F5, F6. F2 and F4 continued. Most new
findings are inside the Round 1 fix text, and one is an R43 narrowing that the fix itself
introduced.

## Findings
- N1 [Major] (functionality and security, converged) R24: narrowing to "database trigger"
  dropped the backfill obligation for hook- and listener-installed enforcement. Only the
  lock was trigger-specific (R43: an obligation dropped).
- N2 [Minor] (security) R24 trigger-first form was asserted safe without its conditions:
  open writers drained, a fresh primary snapshot, the backfill idempotent and required for
  completion.
- N3 [Minor] (security) RS5: after a canonical-form match, use the expected value downstream.
- N4 [Minor] (security; functionality N6) RS6: lone surrogates from surrogate-escaping
  decoders bypass the code-point set. The row dropped the invalid-UTF-8 case.
- N5 [Minor] (security; functionality N2; testing T9) the phase-2 R24 mirror lacked the
  trigger-first form.
- N6 [Minor] (security) R49: "determine" misses grinding a truncated fingerprint.
- F-N3 [Minor] (functionality) R49: the phase-1 mirror lacked "determine". The row dropped
  "any part of".
- F-N4 [Minor] (functionality) the cross-port reason contradicted test-gen obligations 13 and 18.
- F-N5 / T13 [Minor] test-gen's scope caveat still cited 16 as (g) only. folding.md had an
  over-long line.
- T8 [Minor] R24 pin omitted the lock timeout.
- T10 [Minor] RS6 recombination fixture could not be constructed at code-point level.
- T11 [Minor] R48 deny case could be met by a mocked server.
- T12 [Minor] RS5 refused case-variant lacked the named-error and equality attribution.
- T14 [Minor] "17 of 76 have a detector" counts the bold token. RT3 shares R2's hook. The
  baseline copy was undated.

## Recurring Issue Check
- Functionality: R3 N1–N3; R29 checked (76 / 10 / 17 / "Five further" reproduce), F-N4;
  R43 N1, N6; R49 F-N3; RT7 checked.
- Security: RS1–RS3, RS7 N/A; RS4 checked (no leakage); RS5 N3; RS6 N4; R24 N1, N2, N5;
  R39, R48, R58, RT7 (h) checked; R43 N1, N4; R49 N6.
- Testing: RT1 T11; RT2, RT5, RT8 checked; RT3, RT4, RT6, RT11 N/A; RT7 T8, T10, T12, T13;
  RT9 T9, T13; RT10 T11, T12; R29 checked, T14. No bats test pins the figures.

## Resolution Status
### N1 / N2 / N5 / T8 / T9 R24
- Action: (i) now applies to every mechanism (trigger, hook, listener). The backfill is
  idempotent with the enforcement, the change counts as incomplete until the backfill
  succeeds, and an allow-side row stays untouched. (ii) splits the install window by
  mechanism. A trigger with transactional DDL keeps the lock form, with the pin extended to
  five properties including the timeout. A trigger whose DDL commits implicitly, and an
  application listener, use install-first, then backfill from a fresh primary snapshot
  after the enforcement is live everywhere (Round 3 correction: only the ordering is pinnable,
  freshness is a stated precondition, and the listener case was restructured). The row, template
  line and phase-2 mirror carry the same split.
### N3 / T12 RS5
- Action: the expected value is used downstream after a match. The refused case-variant
  carries the named error and the equality attribution.
### N4 / T10 RS6
- Action: lone surrogates are added as escaped bytes. The recombination fixture is named at
  byte level (lead byte, control, continuation byte). The row says invalid UTF-8 is escaped
  as bytes.
### N6 / F-N3 R49
- Action: the detail, row, template line and phase-1 mirror say "write, determine, or
  choose among candidates for", with the entropy requirement where the adversary can only
  search. The row says "any part of whose answer".
### T11 R48
- Action: the deny case is refused "by the same real classifier".
### F-N4 cross-port reason
- Action: restated as the actual dependency. The prescriptions need design facts (which
  primitive, which classifier, which binding value) that test-gen lacks at generation time.
### F-N5 / T13 / T14 figures and cross-references
- Action: test-gen line 152 cites (g) and (h). The folding.md paragraph is re-wrapped and
  says "carry a `**Mechanical detection` paragraph", with the RT3 caveat. The baseline
  copy is dated.

Gates after fixes: `check-rule-sync.sh skills/triangulate` exit 0 (Subject: this repo's
tree), digest regenerated, `bats tests/` 1460/1460 exit 0.

---

# Round 3
Date: 2026-12-23
Review round: 3 (incremental, `git diff 4790422..1bec613`). All three reports arrived
before any fix was applied.

## Changes from Previous Round
Round 2 fixes resolved N3–N6, F-N4, F-N5 and T8–T13. Both Round 3 Majors sat inside the
listener extension that Round 2 added to R24, so the rounds were seeding their own
findings. The fix therefore does not add listener-specific machinery. It routes the
listener case to R24's existing mixed-version-window clause (a) and adds the one obligation
that clause lacks: enumerate the writers that bypass the hook.

## Findings
- FN-R3-1 [Major] (functionality) R24 template line: the N/A answer "no schema/migration
  changes" let a listener-only diff skip the backfill.
- S-R3-1 [Major] (security) R24: "after the rollout has reached every instance" does not
  drain previous-release writers (draining instances, separate workers, queued jobs), and a
  rollback reopens the window.
- S-R3-2 [Minor] (security) R24: writers that bypass the listener (bulk paths, other
  services, SQL scripts) were not enumerated.
- FN-R3-2 [Minor] (functionality) R24 (ii): application hooks matched neither branch.
- FN-R3-3 [Minor] (functionality) R43: "migrations run outside a transaction" was dropped
  from the trigger-first case.
- FN-R3-4 / S-R3-3 [Minor] R49: the search carve-out was missing from the row, template
  and phase-1 text, overlapped "choose among candidates", and ignored multi-target search.
- T15 [Minor] (testing) R24: "fresh primary snapshot" cannot be pinned from text or a test
  database.
- T16 [Minor] (testing) R24: "lock timeout is set" passes with a zero or default timeout, or
  a `SET LOCAL` outside the transaction.
- T17 [Minor] (testing) RS5: "remove the check and the swap decrypts" is false when the
  expected value is in the AAD, which N3 now requires.
- T18 [Minor] (testing) Baseline wording still said "have a detector", contradicting
  folding.md.

## Recurring Issue Check
- Functionality: R24 FN-R3-1..3; R43 FN-R3-3; R49 FN-R3-4; R29 checked (17/76, (g)/(h)
  citation, RT3 caveat reproduce).
- Security: R24 S-R3-1, S-R3-2; R49 S-R3-3; RS5, RS6, R58 checked; R43 checked (no
  narrowing found by security); RS4 checked (no leakage).
- Testing: RT7 T15, T17; RT9 T18; RT10 pairing checked; RT1 checked; remaining RT N/A.

## Resolution Status
### S-R3-1 / S-R3-2 / FN-R3-2 / FN-R3-3 / T15 / T16 R24
- Action: (ii) now has three cases.
  - Trigger with transactional DDL: the lock form, with a finite non-zero timeout in effect
    inside the transaction.
  - Trigger where DDL commits implicitly or the migration runs outside a transaction:
    create the trigger first, then backfill. The ordering is pinned and the fresh primary
    snapshot is a stated precondition.
  - Application hook or listener: routed to mixed-version window (a). Enumerate every writer
    of the table, re-run the backfill after previous-release writers drain and after any
    rollback, and list bypassing writers as uncovered.
- The row, template line (including the N/A answer for FN-R3-1) and the phase-2 mirror carry
  the same three cases.
### FN-R3-4 / S-R3-3 R49
- Action: "write, determine, or freely choose". A value the adversary can only search for
  holds only if the search is infeasible, counting compared bits less log2 of the values a
  match may hit. This is stated in the detail, row, template line and phase-1 mirror.
### T17 RS5
- Action: refusal is attributed by the named error rather than the primitive's. Removing
  the check yields the primitive's error, or a decrypt where the binding is not in the AAD.
### T18 baseline
- Action: wording now matches folding.md ("carry a **Mechanical detection paragraph";
  RT3 caveat).

# Round 4 (scope: the round-3 diff only)

## Findings
- S-R4-1 [Major] (security) R49 (3): replacing "choose among candidates" with "freely
  choose" let an adversary who selects a value already known to match (another user's
  published key) read as "searching", so the bit-count carve-out passed a zero-search match.
- S-R4-2 [Major] (security) R24 hook/listener: "re-run the backfill after any rollback" runs
  while the rolled-back release still serves, so everything it writes until the next
  roll-forward drains it escapes.
- FN-R4-1 [Minor] (functionality) R24 row and template named only "a trigger without
  transactional DDL"; the detail and phase-2 also cover a migration run outside a transaction.
- FN-R4-2 [Minor] (functionality) R24 hook branch dropped the fresh-primary-snapshot
  requirement for the re-run, and pointed at (a), which is scoped to migrate-first, then
  said "whatever the deploy order".
- FN-R4-3 / S-R4-3 [Minor] R24 row filed the hook case under "close the install window"
  although the detail says there is none; row, template and phase-2 omitted the
  enforce-in-the-database alternative, and phase-2 the bypassing-writer listing.
- FN-R4-4 [Minor] (functionality) R49 row: "a value … holds" — the control holds, not the
  value.
- Testing: no findings; check-rule-sync OK; the 17/76 count and the RT3 caveat reproduce.

## Recurring Issue Check
- Functionality: R24 FN-R4-1..3; R49 FN-R4-4; R29 checked.
- Security: R49 S-R4-1; R24 S-R4-2, S-R4-3; RS5 checked (no findings).
- Testing: RT7 checked (RS5 swap and case-variant tests not vacuous); RT9 checked.

## Resolution Status
### S-R4-1 / FN-R4-4 R49
- Action: "write, determine, or choose — freely, or by selecting a value already known to
  match"; the carve-out applies only where the adversary knows no matching value. Detail,
  row (subject fixed to "a control over a value"), template line and phase-1 mirror.
### S-R4-2 / FN-R4-1..3 / S-R4-3 R24
- Action: the re-run comes after previous-release writers drain and again after each
  roll-forward that follows a rollback, from a fresh primary snapshot. The hook branch
  describes the exposure as (a)'s under either deploy order instead of pointing at (a). Row
  and template name the untransacted case, say the hook has no install point, and carry the
  database-enforcement alternative and the bypassing-writer listing; phase-2 likewise.

## Termination note
S-R4-1 reverts a round-3 wording change (round 3 had dropped "choose among candidates" as
overlapping). Rounds 3 and 4 found defects in the previous round's fix text rather than in
the fold; round 4 added no new clause, only restored and re-scoped wording. Review stops
here with no open Critical or Major.

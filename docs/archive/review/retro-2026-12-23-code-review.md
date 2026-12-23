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

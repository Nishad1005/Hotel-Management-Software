# Design — configurable inspection templates (Gate 3a)

**Date:** 2026-12-03 · **Status:** approved 2026-12-03 (D1, D2 decided by the owner) · **PRD:** §4 Gate 3a, §8, §9, §14 criteria 20–23

## 1. Intent

The quality check at Terminal 1 stops being a fixed form. An administrator or the Food
Safety Officer builds the property's own inspection forms from an admin screen, with no
developer involved, and switches them on and off. One property inspects nothing beyond
expiry and temperature; another asks fifteen questions about every meat delivery. Both
are a setting, not a code change.

Why now: three of the five unmet Phase 1 acceptance criteria are this feature —
**20** (build, edit, version, switch off without a developer), **21** (every field
independently visible / mandatory / blocking) and **23** (editing a live template never
alters a past inspection). Criterion 22 (the floor survives everything switched off) is
already met by construction and must stay met.

## 2. Scope

**In — everything §3a tags `[P1]`:**

- Templates built, edited, versioned, cloned, previewed and switched off by ADMIN / OWNER / FSO
- Nine field types; three independent switches per field; numeric min / max / target
- Assignment by Global → Category (any depth) → Item, most specific wins
- Per delivery: ad-hoc photo and remark on any line; switching to another template where
  permitted, logged; Quick Mode, counted and reported
- Labels in English, Assamese and Hindi, entered per field
- Guardrails: a warning above 10 visible fields; median completion time per template
- The inspection lands in the inward check register with zero extra data entry (criterion 12)

**Out — later phases, but the data model leaves room:**

- Conditional logic (`[P2]`) — `mandatory_mode = CONDITIONAL` and `condition_expr` exist
  in the schema; publishing a version that uses them is refused until P2
- Vendor-tier scope (`[P3]` — `party` has no tier yet)
- The shipped template library (`[P2]`)
- The "answered identically on 100% of deliveries for 90 days" flag (`[P2]`, §8 self-audit)
- Chef asynchronous sign-off (ADR 0008) — a separate feature
- A full app-wide language switch (that is the gate local-language item, separate)

**Anti-goals — it fails even if it works when:**

- A storekeeper is asked for the same value twice (the floor's probe temperature asked
  again by a template is a violation of PRD §2 principle 3)
- A template can remove or weaken the non-negotiable floor
- Editing a template changes what a past inspection says it asked or found
- A device a week out of date cannot post a receipt because a template changed
- A "Block" switch exists that does nothing, or a Warn is a modal with a skip button
  (ADR 0008: "click-through with extra steps")
- The ten-line-delivery-in-four-minutes target (PRD §13) becomes unreachable by default

## 3. Constraints this touches

| Rule                                                 | How it is honoured                                                                                                                                                          |
| ---------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| CLAUDE.md 1–4b (tenancy)                             | Every new table carries `property_id`, RLS on, composite FKs `(property_id, x_id)`; writes only via role-checked `SECURITY DEFINER` RPCs that check affected rows           |
| CLAUDE.md 9 (`rule_config` ships RECORD_ONLY, no UI) | Untouched. Field blocking lives on `inspection_field`, not `rule_config` — see decision D1. CLAUDE.md gets one clarifying line so a reader does not think rule 9 was broken |
| CLAUDE.md 16 (domain has zero I/O)                   | Resolution and evaluation are pure functions in `packages/domain/src/inspection`                                                                                            |
| CLAUDE.md 19 (server timestamps)                     | Server stamps every row. Device-claimed start time and measured duration are stored as claims, beside the server's time, as `temperature_reading` already does              |
| CLAUDE.md 20 (sync additive, N−2)                    | The inspection rides inside each `post_grn` line as an optional key. An old build sends none and still posts                                                                |
| Composite-FK set-null trap                           | `on delete restrict` everywhere; nothing here is deleted                                                                                                                    |
| HOW_IT_WORKS in the same commit                      | Every phase updates it; CI enforces for new migrations and screens                                                                                                          |

## 4. Approaches considered

1. **Versioned templates as rows; answers as rows; written inside `post_grn`.** _Chosen._
   Matches the PRD §9 data model (`InspectionTemplate`, `InspectionField`,
   `QualityInspection`, `InspectionResult`). Per-field rows are what the reporting needs —
   median times now, the identical-answer flag at P2. Writing inside `post_grn` keeps the
   receipt one transaction, which matters because a posted GRN is immutable: a receipt
   whose inspection failed to write could never be repaired.
2. **Answers as one JSON blob on the line, with a snapshot of the template.** Simpler
   immutability, but per-field reporting becomes JSON archaeology, and validating a stale
   device's blob against a template it describes itself is weaker than validating it
   against an immutable version row. Rejected.
3. **Inspection as a second submission after the GRN posts.** Rejected: two queued items
   that must arrive in order, and a GRN that can post without its inspection — the exact
   half-written state `post_grn` exists to prevent.

## 5. Decisions

### Taken by the owner

- **D1 — Blocking is settable from day one (option A, 2026-12-03).** Every field ships
  `RECORD_ONLY`. An ADMIN, OWNER or FSO may raise a field to `WARN` or `BLOCK`; each
  publish is logged with who, when and a required note. Satisfies criterion 21.
  **A block never stops a receipt being recorded** — it stops that line being accepted.
- **D2 — An amendment may accept a line that failed a Block, as a recorded override
  (2026-12-03).** `amend_grn` already lets OWNER / ADMIN / GM turn a rejected line into an
  accepted one while the stock is still in the reject hold — that is how a typed 40 °C
  that should have been 4.0 is corrected. Where the line's inspection outcome was `BLOCK`
  and the amendment raises its accepted quantity, `amend_grn` additionally requires that
  the amender is **not the line's inspector** (PRD §11: the person who inspects cannot
  approve their own override), uses the amendment's reason as the override reason, and
  writes an override record. The register shows the line as accepted despite a failed
  Block, permanently. The inspection itself is never edited (C11).

### Calls made in design (check these)

- **C1 — A failed Block field forces the line to `REJECT`.** Not part-accept: a
  part-acceptance of a line whose temperature failed a Block lets the failing stock in by
  rejecting one unit. If part of a delivery is good, the storekeeper records it as two
  lines of the same item (already supported) — one passing and accepted, one rejected.
- **C2 — Warn is a visible amber mark on the line and in the register, never a modal.**
  The line can still be accepted.
- **C3 — A field can be bound to a value the line already captures, instead of asking
  again.** Bindings at P1: `PROBE_TEMP`, `BEST_BEFORE`, `MFG_DATE`, `BATCH_NO` — the
  values the PRD's own field-type examples name. A bound field **never adds a second
  input**: it makes the line's own input appear and, if mandatory, required (so a template
  can demand a probe reading on an item that is not flagged cold-chain). Only
  `PROBE_TEMP` has a pass rule at P1, and it uses **the item's own `temp_min_c` /
  `temp_max_c`** — the bound field carries no range of its own, so a Block and the FSSAI
  register's `temp_in_range` column can never disagree, and one Meat template cannot
  apply a chilled range to a frozen item. Where the item has no range, the field is
  `NOT_EVALUATED`. A minimum-shelf-life pass rule on `BEST_BEFORE` stays where the PRD puts
  it: `rule_config` `MIN_SHELF_LIFE_AT_RECEIPT`, P2.
- **C4 — Quick Mode is a per-vendor permission** (`party.quick_mode_allowed`, set by
  whoever holds `parties.edit`), standing in for the vendor tier the PRD ties it to until
  tiers exist at P3. Unregistered vendors never get it. Quick Mode completes the floor
  only; the template that would have applied is recorded alongside. **Quick Mode skips
  questions, not checks on values already captured**: bound fields are still evaluated,
  Block included, because they cost the storekeeper nothing. Quick Mode on a vendor
  without permission (a stale device) is recorded and flagged, not refused.
- **C5 — Substitution is permitted per template** (`allow_substitution` on the template
  being swapped away from), rather than one property-wide switch. The target must be
  another **active, published** template — not a switched-off one and not "no form"
  (Quick Mode is the no-form path, and it is permissioned). The inspection records both
  the template that resolved and the one used. A substitution the template does not allow
  (a stale device) is recorded and flagged, not refused.
- **C6 — A Signature field is a staff-card scan**, reusing Gate 8's card resolution with
  the photograph shown — not a drawn scrawl. PRD §4 Gate 8: "the scan replaces the
  signature." Offline it resolves from the cached staff master, as issue does. Any active
  card may sign at P1 (`person` carries no role). A mandatory signature is satisfied by a
  scan **or by Gate 8's recorded no-card reason**, so the dock never waits for a card —
  ADR 0008, and no cards are printed yet. A card stopped between the device caching the
  staff master and the receipt syncing is recorded and flagged, not refused: refusing would
  park a receipt whose van has gone.
- **C7 — Every posted line gets a `quality_inspection` row**, even with no template, so
  the report can count "lines with no form", "Quick Mode" and "template expected but none
  submitted" (an old build) — the gap is countable rather than invisible.
- **C8 — Switching a template on that covers the same scope as an active one switches the
  old one off**, logged. At most one active template per (property, scope).
- **C9 — Labels:** English is required; Assamese and Hindi optional. The dock shows the
  English label with the local one beneath it when present. The app has no language
  setting yet; that is not part of this feature.
- **C10 — A photo that cannot upload is recorded as not captured, and does not stop the
  receipt.** Photos need a network today (`components/photo-field.tsx` has no offline
  path; the cold-chain photo shares this gap). A mandatory photo field that the device
  could not upload is submitted as `NOT_CAPTURED_OFFLINE`, counted in the report, and
  does not block the line. Honest gap over a dock that stops when the network does.
- **C11 — Amendments do not re-inspect.** `amend_grn` corrects quantities and decisions;
  the inspection stays attached to the original line. `amend_grn` writes a fresh
  `grn_line` per original line with nothing linking the two today, so a nullable
  `grn_line.amends_line_id` is added and set by `amend_grn`; the register joins through it
  to show the original's inspection against the amendment. Amendment lines get no
  `quality_inspection` row of their own. This puts an `amend_grn` revision into IT-3.
- **C12 — Device-measured duration** (line opened → line added) is what "completion time"
  means. It is a duration claimed by the device, stored as such.
- **C13 — The Block switch is offered only on fields that can fail**: CHECK, NUMBER,
  RATING, SINGLE_SELECT, MULTI_SELECT and a `PROBE_TEMP`-bound field. DATE, TEXT, PHOTO and
  SIGNATURE have no fail value, so a Block on them would be a switch that does nothing
  (an anti-goal); the editor does not offer it and publishing refuses it. Criterion 21's
  "independently" holds for every field that can fail.
- **C14 — A line decided `REJECT` does not need the template's mandatory answers** — the
  floor and the reason are enough to turn a wrong or damaged item away on sight, and after
  a Block forces the reject the remaining answers no longer decide anything. Whatever was
  answered is recorded. `ACCEPT` and `ACCEPT_PARTIAL` need them.

## 6. Data model

New migration. All tables: `property_id not null`, RLS enabled and forced, `select` for any
member of the property, **no direct insert/update/delete grant to `authenticated`** — writes
go through RPCs, as `grn` does.

```
inspection_template        id, property_id, name, scope_type, scope_id?,
                           is_active, allow_substitution, created_by, created_at
                           -- scope_type: GLOBAL | CATEGORY | ITEM   (TIER added at P3)
                           -- unique active per (property_id, scope_type, scope_id)

inspection_template_version id, property_id, template_id, version_no,
                           status, published_at?, published_by?, created_by, created_at
                           -- status: DRAFT | PUBLISHED | SUPERSEDED
                           -- immutable once PUBLISHED, by trigger (as grn is)
                           -- at most one DRAFT and one PUBLISHED per template

inspection_field           id, property_id, version_id, sequence, field_type,
                           label (jsonb: {en, as?, hi?}), help?,
                           is_visible, mandatory_mode, blocking_mode,
                           min_value?, max_value?, target_value?,
                           options (jsonb: [{value, label{}, passes}])?,
                           binds_to?, condition_expr?
                           -- field_type: CHECK | NUMBER | DATE | TEXT | SINGLE_SELECT
                           --   | MULTI_SELECT | PHOTO | RATING | SIGNATURE
                           -- mandatory_mode: ALWAYS | CONDITIONAL | NEVER
                           -- blocking_mode: public.enforcement_mode (existing enum)
                           -- binds_to: PROBE_TEMP | BEST_BEFORE | MFG_DATE | BATCH_NO; null otherwise
                           -- immutable with its version

inspection_template_event  id, property_id, template_id, version_id?, event,
                           note, actor, actor_name, occurred_at
                           -- event: PUBLISHED | SWITCHED_ON | SWITCHED_OFF
                           -- append-only; note required on PUBLISHED and SWITCHED_OFF
                           -- this table IS the who/when/why log of D1

quality_inspection         id, property_id, grn_line_id, version_id?,
                           resolved_version_id?, substituted (bool),
                           quick_mode (bool), quick_mode_unpermitted (bool),
                           form_status, remark?, outcome,
                           device_started_at?, duration_seconds?,
                           inspector, inspector_name, created_at
                           -- form_status: COMPLETED | QUICK_MODE | NONE_RESOLVED
                           --   | EXPECTED_NOT_SUBMITTED
                           -- outcome: PASS | FAIL_RECORDED | WARN | BLOCK | NOT_EVALUATED
                           -- one per grn_line; immutable

inspection_result          id, property_id, inspection_id, field_id,
                           value (jsonb), status
                           -- status: PASS | FAIL | NOT_EVALUATED | NOT_ANSWERED
                           --   | NOT_CAPTURED_OFFLINE
                           -- server-computed; the device's own verdict is not stored
```

Also, additively:

- `party.quick_mode_allowed boolean not null default false` (C4)
- `document_kind` gains `INSPECTION`; inspection photos and ad-hoc photos are filed
  against `GRN_LINE` by `post_grn` itself, in the same transaction (the bytes are already
  in the bucket by content address — upload at shutter, as today)

## 7. Behaviour

### Resolution (domain + SQL)

For a line's item: an active template scoped to the **item**; else to the item's category,
then each parent category upward; else **global**; else none. Its current `PUBLISHED`
version is the form. Pure function in `packages/domain/src/inspection/resolve.ts`;
mirrored in SQL as `app.resolve_inspection_version(property_id, item_id)` so the server
can record `resolved_version_id` and detect `EXPECTED_NOT_SUBMITTED`.

### Evaluation (domain + SQL — one set of test cases for both)

| Type                                    | Pass rule                                                                      | Mandatory means                            |
| --------------------------------------- | ------------------------------------------------------------------------------ | ------------------------------------------ |
| CHECK                                   | yes = pass (the admin phrases it so: "No pest evidence")                       | answered                                   |
| NUMBER                                  | min ≤ value ≤ max (either bound optional); target is display only              | answered                                   |
| RATING 1–5                              | value ≥ min, if min set                                                        | answered                                   |
| SINGLE_SELECT                           | the chosen option's `passes`                                                   | answered                                   |
| MULTI_SELECT                            | fails if any chosen option has `passes = false`                                | at least one chosen                        |
| DATE, TEXT                              | not evaluated                                                                  | answered                                   |
| PHOTO                                   | not evaluated                                                                  | ≥ 1 photo, or `NOT_CAPTURED_OFFLINE` (C10) |
| SIGNATURE                               | not evaluated                                                                  | a valid, active card scanned (C6)          |
| bound PROBE_TEMP                        | the line's probe value against **the item's** `temp_min_c` / `temp_max_c` (C3) | the line's probe input is required         |
| bound BEST_BEFORE / MFG_DATE / BATCH_NO | not evaluated at P1                                                            | the line's own input is required           |

Hidden fields are not shown, not required, not evaluated — retained so a manager can
switch them back on in a new version. A failed field acts by its `blocking_mode`:
RECORD_ONLY records; WARN records and marks amber (C2); BLOCK forces `REJECT` (C1).

**Two implementations, one set of cases.** The device evaluates in TypeScript so the
storekeeper sees the outcome before posting, offline. The server re-evaluates in SQL
because it is the one that must be right. CLAUDE.md 16 warns these diverge. So the cases
live once, in `packages/domain/src/inspection/cases.json`; vitest runs them against the TS,
and a generator writes a pgTAP file from the same JSON, with a CI check that the generated
file is current. A divergence then fails CI rather than surfacing as an unexplained
rejection.

### `post_grn` — additive

Each element of `p_lines` may carry:

```json
"inspection": {
  "version_id": "…", "substituted": false, "quick_mode": false,
  "device_started_at": "…", "duration_seconds": 41, "remark": "…",
  "answers": [{ "field_id": "…", "value": … }],
  "photos": [{ "field_id": "…|null", "sha256": "…", "mime_type": "…", "byte_size": 0 }]
}
```

Per line, a helper `app.record_inspection(...)` — keeping `post_grn`'s own diff small:

- No `inspection` key → the line posts exactly as today; the row records
  `NONE_RESOLVED` or `EXPECTED_NOT_SUBMITTED` (old build) from server-side resolution.
- `version_id` must belong to the property and be `PUBLISHED` **or `SUPERSEDED`** — a stale
  device's version is valid, which is what versioning is for. A switched-off template's
  version is also accepted; it was live when the device loaded it.
- Quick Mode on a vendor without permission is **recorded and flagged**, not refused — a
  queued offline receipt that the server refuses is parked after the van has gone.
- Missing mandatory answers raise with the line number and field label, as the floor does.
- Any BLOCK failure with a decision other than `REJECT` raises: "Line 3 (Chicken): failed
  'Temperature 0–4 °C', which this property has set to block. Reject the line." This
  cannot normally reach the server: the device evaluated the same version first.
- Photos are filed into `document` against the new `grn_line`, kind `INSPECTION`.

### Admin RPCs (online only)

`save_inspection_draft`, `publish_inspection_version(note)`, `set_inspection_template_active(on, note)`,
`clone_inspection_template`. Each: first statement a role check (OWNER / ADMIN / FSO),
every id re-resolved against the property, affected-row counts checked (CLAUDE.md 4b).
Publishing validates the draft (§7 rules below) and supersedes the previous version.

Draft validation (domain, mirrored server-side): English label present; select types have
options with at least one passing; NUMBER `min ≤ max`; `CONDITIONAL` / `condition_expr`
refused until P2; `PROBE_TEMP` binds only a NUMBER field, `BEST_BEFORE` / `MFG_DATE` only
a DATE, `BATCH_NO` only a TEXT, and a bound field carries no min / max of its own; no Block
on a field that cannot fail (C13); warning (not refusal) above 10 visible fields.

## 8. Screens

**Admin — `/admin/inspection`** (new capability `inspection.manage` → OWNER, ADMIN, FSO):
list of templates by scope with active state; editor for the draft (fields, three switches
per field shown side by side, labels in three languages); preview exactly as the dock will
render it; publish with a required note; clone; switch off with a note; version history
with what changed in blocking modes between versions; the >10-fields warning with the
template's median completion time.

**Receiving — `receive/[entry].tsx`**: once an item is chosen, the resolved form renders
under the floor fields, `field` density (60 pt). Outcome shown live: green / amber /
"this line must be rejected". "Quick Mode" toggle when the vendor allows it. "Use a
different form" when the template allows it. "Add photo or note" on every line. Templates
load with the screen alongside the item master and survive a dropped network for the
session, as the staff master does on the issue screen.

**Registers and receipts**: the inward check register gains the template and version,
outcome, Quick Mode and form status per line; a receipt's detail shows each answer.
A small report: per template version, lines inspected, median duration, Quick Mode uses,
lines with no form, `EXPECTED_NOT_SUBMITTED`, `NOT_CAPTURED_OFFLINE`.

## 9. Testing

- **Domain unit tests first** (CLAUDE.md): resolution precedence and category climbing;
  every evaluation rule; draft validation; the shared `cases.json`.
- **pgTAP, as `authenticated`, two orgs × two properties**: ADMIN and FSO can build and
  publish, STOREKEEPER cannot; a published version and its fields refuse UPDATE/DELETE;
  a property cannot read or use another's template; `post_grn` with no inspection still
  posts; a stale `SUPERSEDED` version posts; a BLOCK failure with ACCEPT raises; Quick
  Mode unpermitted is recorded not refused; one active template per scope; the generated
  evaluation cases.
- **Browser verification** on the deployed build (the recipe in memory), using the
  throwaway property, retired afterwards.

## 10. Phases

Like the floor plan, one phase per PR to `ui-foundations`, stopping at each phase's done
line for the owner's go.

| Phase    | Builds                                                                                                                       | Done when                                                                                                                                                                    |
| -------- | ---------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **IT-1** | Migration, domain package, shared cases, admin RPCs, pgTAP. No UI                                                            | CI green incl. pgTAP; domain tests cover §7; HOW_IT_WORKS + CLAUDE.md line                                                                                                   |
| **IT-2** | Admin screen: build, edit, preview, publish, clone, switch off, history, labels                                              | An admin builds and publishes a template in the browser with no developer; criteria 20 and 21 demonstrable                                                                   |
| **IT-3** | `post_grn` extension, `amend_grn` revision (C11, D2), receive screen, Quick Mode, substitution, ad-hoc photo / note, offline | A delivery is received against a template online and offline; a Block failure forces reject; editing the template afterwards leaves that inspection unchanged (criterion 23) |
| **IT-4** | Register columns, receipt detail, the report, gap analysis updated (20, 21, 23)                                              | Inspection visible in the register with zero extra entry; ten-line timing re-measured                                                                                        |

## 11. Refinements made while planning IT-1

- **Scope is two columns, not one polymorphic `scope_id`:** `scope_category_id` and
  `scope_item_id`, each a composite FK `(property_id, …)` to its own table, with a check
  that exactly the one matching `scope_type` is set. A polymorphic id cannot carry a
  tenant-safe foreign key; two columns can.
- **`allow_substitution` lives on the version, not the template**, so changing it is a
  publish with a note — logged like every other change to how the form behaves (D1).
- **Line outcome gains `FAIL_RECORDED`** (`PASS | FAIL_RECORDED | WARN | BLOCK |
NOT_EVALUATED`). A record-only failure reported as `PASS` would be a false statement in
  the register.
- **A Block / Warn needs something that can fail.** A NUMBER with neither bound, a RATING
  with no minimum, or a select with no failing option cannot fail, so C13 refuses a
  raised mode on them too.
- **IT-1 creates only the template-side tables.** `quality_inspection`,
  `inspection_result`, `party.quick_mode_allowed`, `grn_line.amends_line_id` and the
  `INSPECTION` document kind arrive in IT-3 with the code that writes them, so each
  phase's migration is tested by its own behaviour. The two result enums
  (`inspection_result_status`, `inspection_outcome`) arrive in IT-1 because the shared
  evaluation functions return them.
- **Admin RPCs gate on the `RECEIVING` module** plus the OWNER / ADMIN / FSO role check —
  the forms configure receiving, and FSO already holds that module by default.

## 12. Left to the builder

Exact column types and index choices; RPC argument shapes; component structure on the
admin screen; how the version diff is displayed; the generator script's form; copy, in
the repo's established voice.

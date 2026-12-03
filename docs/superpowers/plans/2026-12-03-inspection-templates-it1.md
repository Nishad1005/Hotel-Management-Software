# Inspection templates — IT-1 (data, rules, admin RPCs) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The template side of the inspection engine exists in the database and the domain
package — versioned forms, their fields and three switches, resolution, evaluation and the
admin RPCs — with no screen yet and nothing in receiving using it.

**Architecture:** Pure rules in `packages/domain/src/inspection` (zero I/O). The same rules
in SQL (`app.inspection_*`) so `post_grn` can re-check them in IT-3. One JSON file of cases
drives both test suites; a generator turns it into a pgTAP file and CI fails if that file
is stale. Writes go only through role-checked `SECURITY DEFINER` RPCs; published versions
are immutable by trigger.

**Tech Stack:** Postgres 15+ / Supabase (plpgsql, RLS, pgTAP), TypeScript (vitest 4),
Node 24 scripts, pnpm + Turborepo.

**Spec:** [docs/superpowers/specs/2026-12-03-inspection-templates-design.md](../specs/2026-12-03-inspection-templates-design.md)
— read §5 (decisions C1–C14, D1, D2), §6, §7 and §11 before starting.

## Global Constraints

- Every new table: `property_id uuid not null`, RLS **enabled and forced**, `select` policy
  `property_id in (select app.accessible_properties())`, `revoke all … from public, anon, authenticated; grant select … to authenticated;` — no insert/update/delete grant to `authenticated`, no `service_role` grant.
- Every FK to a tenant table is composite `(property_id, x_id)` → `(property_id, id)`. Never
  `on delete set null`. `on delete restrict`, except `inspection_field → version` which is
  `on delete cascade` (discarding a draft).
- Every write function: `security definer`, `set search_path = ''`, first statement
  `perform app.require_inspection_admin(p_property_id)`, every id re-resolved against
  `p_property_id` (raise `42501`), affected-row counts checked (CLAUDE.md 4b), `revoke all … from public, anon; grant execute … to authenticated;`.
- Enum string values are identical in SQL and TypeScript (listed in Task 1).
- SQL jsonb shapes are snake_case; TypeScript is camelCase; the generator converts.
- Relative TS imports are extensionless.
- pgTAP files: start `begin; select plan(n);`, end `select finish(); rollback;`; fixtures seed two
  properties in two organisations; user-facing checks run under `set local role authenticated`.
- Before every push: `pnpm typecheck && pnpm test && pnpm build && pnpm format:check`,
  `node scripts/check-test-plans.mjs`, `node scripts/check-feature-docs.mjs origin/main`,
  `python scripts/parse-sql.py <changed .sql files>`.
- pgTAP runs only in CI (ADR 0013). A SQL task's red/green is CI's result for the pushed
  commit, read from `https://api.github.com/repos/Nishad1005/Hotel-Management-Software/commits/<full sha>/check-runs`
  and, on failure, `…/check-runs/<id>/annotations`. Poll sparingly (60 requests/hour).
- Wait for a push's CI to finish before the next push: CI cancels a superseded run on a
  feature branch, so pushing early throws away the previous task's only database test.
- Stage only the files the task names. Never `git add -A`.
- Commit messages: `feat(it-1): …` / `test(it-1): …`, ending with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **A number that arrives as text or as NaN** (`"4"` from a text box, `NaN` from a failed
   parse) must be `NOT_ANSWERED`, never `PASS` — pinned in Task 1's cases.
2. **A temperature exactly on a bound** (4.0 °C against a 0–4 range) must `PASS`; bounds are
   inclusive — pinned in Task 1's cases.
3. **A category loop in the item master** (A's parent is B, B's parent is A — the schema
   only forbids self-parenting) must not hang resolution — pinned in Task 2 and Task 4.
4. **Option values carrying quotes or duplicates** ("Grade 'A'", the same value twice) must
   round-trip through the generator's SQL literals, and duplicates must be refused — pinned
   in Task 1's cases, Task 3 and Task 6.
5. **An empty multi-select, or a multi-select answered with a bare string**, must be
   `NOT_ANSWERED`, not `PASS` — pinned in Task 1's cases.

---

### Task 1: Domain — inspection types, field evaluation, shared cases

**Files:**

- Create: `packages/domain/src/inspection/types.ts`
- Create: `packages/domain/src/inspection/evaluate.ts`
- Create: `packages/domain/src/inspection/cases.json`
- Create: `packages/domain/src/inspection/cases.test.ts`
- Create: `packages/domain/src/inspection/index.ts`
- Modify: `packages/domain/src/index.ts` (add `export * from "./inspection/index";`)

**Interfaces:**

- Consumes: `EnforcementMode` from `../perishables/enforcement-mode`.
- Produces (`types.ts`), each `as const` array plus its derived type:
  - `INSPECTION_FIELD_TYPES = ["CHECK","NUMBER","DATE","TEXT","SINGLE_SELECT","MULTI_SELECT","PHOTO","RATING","SIGNATURE"]` → `InspectionFieldType`
  - `INSPECTION_MANDATORY_MODES = ["ALWAYS","CONDITIONAL","NEVER"]` → `InspectionMandatoryMode`
  - `INSPECTION_BINDINGS = ["PROBE_TEMP","BEST_BEFORE","MFG_DATE","BATCH_NO"]` → `InspectionBinding`
  - `INSPECTION_SCOPES = ["GLOBAL","CATEGORY","ITEM"]` → `InspectionScope`
  - `INSPECTION_RESULT_STATUSES = ["PASS","FAIL","NOT_EVALUATED","NOT_ANSWERED","NOT_CAPTURED_OFFLINE"]` → `InspectionResultStatus`
  - `INSPECTION_OUTCOMES = ["PASS","FAIL_RECORDED","WARN","BLOCK","NOT_EVALUATED"]` → `InspectionOutcome`
  - `type InspectionLineDecision = "ACCEPT" | "ACCEPT_PARTIAL" | "REJECT"`
  - `NOT_CAPTURED_OFFLINE = "NOT_CAPTURED_OFFLINE"` (the PHOTO answer when upload failed, C10)
  - `interface LocalizedLabel { en: string; as?: string; hi?: string }`
  - `interface SelectOption { value: string; label: LocalizedLabel; passes: boolean }`
  - `interface InspectionFieldRule { fieldType: InspectionFieldType; isVisible: boolean; mandatoryMode: InspectionMandatoryMode; blockingMode: EnforcementMode; minValue: number | null; maxValue: number | null; options: readonly SelectOption[] | null; bindsTo: InspectionBinding | null }`
  - `interface InspectionFieldDraft extends InspectionFieldRule { sequence: number; label: LocalizedLabel; help: string | null; targetValue: number | null; conditionExpr: string | null }`
  - `interface LineFacts { receiptTempC: number | null; itemTempMinC: number | null; itemTempMaxC: number | null; bestBefore: string | null; mfgDate: string | null; batchNo: string | null }`
  - `type InspectionAnswer = boolean | number | string | readonly string[] | { personId: string } | { noCardReason: string } | null`
  - `interface InspectionResultForOutcome { status: InspectionResultStatus; blockingMode: EnforcementMode }`
- Produces (`evaluate.ts`):
  - `inspectionFieldStatus(field: InspectionFieldRule, value: InspectionAnswer | undefined, line: LineFacts): InspectionResultStatus`
  - `inspectionAnswerRequired(field: InspectionFieldRule, decision: InspectionLineDecision): boolean`
  - `inspectionLineOutcome(results: readonly InspectionResultForOutcome[]): InspectionOutcome`
- Produces (`cases.json`), consumed by Task 5's generator:
  `{ fieldDefaults: InspectionFieldRule, lineDefaults: LineFacts, status: [{name, field: Partial<InspectionFieldRule>, value, line?: Partial<LineFacts>, expected}], required: [{name, field, decision, expected: boolean}], outcome: [{name, results, expected}] }`.
  `fieldDefaults` = `{ fieldType: "CHECK", isVisible: true, mandatoryMode: "NEVER", blockingMode: "RECORD_ONLY", minValue: null, maxValue: null, options: null, bindsTo: null }`; `lineDefaults` = every fact `null`. Case objects carry only what differs.

The rules (spec §7, C3, C10, C14):

| Field                                                               | Status                                                                                                                                           |
| ------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| `isVisible: false`                                                  | `NOT_EVALUATED`, whatever the value                                                                                                              |
| `bindsTo: "PROBE_TEMP"`                                             | value ignored; `line.receiptTempC` null → `NOT_ANSWERED`; either item bound null → `NOT_EVALUATED`; `min ≤ t ≤ max` → `PASS` else `FAIL`         |
| `bindsTo` BEST_BEFORE / MFG_DATE / BATCH_NO                         | the line fact null or blank → `NOT_ANSWERED`, else `NOT_EVALUATED`                                                                               |
| any unbound field, value `undefined` / `null` / blank string / `[]` | `NOT_ANSWERED`                                                                                                                                   |
| CHECK                                                               | must be a boolean, else `NOT_ANSWERED`; `true` → `PASS`, `false` → `FAIL`                                                                        |
| NUMBER                                                              | must be a finite number, else `NOT_ANSWERED`; no bounds → `NOT_EVALUATED`; inclusive bounds                                                      |
| RATING                                                              | must be an integer 1–5, else `NOT_ANSWERED`; no `minValue` → `NOT_EVALUATED`; `value ≥ minValue` → `PASS`                                        |
| SINGLE_SELECT                                                       | must be a string matching an option's `value`, else `NOT_ANSWERED`; that option's `passes`                                                       |
| MULTI_SELECT                                                        | must be an array; known values only (unknown ignored); none known → `NOT_ANSWERED`; any chosen option with `passes: false` → `FAIL`, else `PASS` |
| DATE, TEXT                                                          | a non-blank string → `NOT_EVALUATED`                                                                                                             |
| PHOTO                                                               | `"NOT_CAPTURED_OFFLINE"` → `NOT_CAPTURED_OFFLINE`; non-empty array of strings → `NOT_EVALUATED`                                                  |
| SIGNATURE                                                           | `{personId}` non-blank or `{noCardReason}` non-blank → `NOT_EVALUATED`                                                                           |

`inspectionAnswerRequired` = `isVisible && mandatoryMode === "ALWAYS" && decision !== "REJECT"`.

`inspectionLineOutcome`: any `FAIL` with `BLOCK` → `BLOCK`; else any `FAIL` with `WARN` →
`WARN`; else any `FAIL` → `FAIL_RECORDED`; else any `PASS` → `PASS`; else `NOT_EVALUATED`.

- [ ] **Step 1: Write the cases and the runner (the failing test)**

`cases.test.ts` imports `cases.json`, and for each array runs one `test(case.name, …)`
merging defaults: `expect(inspectionFieldStatus({...fieldDefaults, ...c.field}, c.value, {...lineDefaults, ...c.line})).toBe(c.expected)`, and likewise for `required` and `outcome`.
`cases.json` holds at least these (names are the test names):

- status: `hidden field is not evaluated even when it would fail`; `check true passes`;
  `check false fails`; `check not answered`; `number inside 0-4 passes` (2);
  `number exactly on the upper bound passes` (4, max 4); `number exactly on the lower bound passes` (0, min 0);
  `number above range fails` (4.1); `number below range fails` (-0.5);
  `number sent as text is not an answer` (`"4"`); `number with no bounds is not evaluated` (7);
  `rating at the minimum passes` (3, min 3); `rating below the minimum fails` (2);
  `rating off the scale is not an answer` (6); `rating that is not whole is not an answer` (2.5);
  `rating with no minimum is not evaluated`; `single select passing option` (`"A"`);
  `single select failing option` (`"C"`); `single select unknown value is not an answer` (`"Z"`);
  `single select value with a quote round-trips` (option value `"Grade 'A'"`, passes → PASS);
  `multi select all passing` (`["none"]`); `multi select one failing fails` (`["none","mould"]`);
  `multi select empty is not an answer` (`[]`); `multi select bare string is not an answer` (`"mould"`);
  `date answered is not evaluated`; `text answered is not evaluated`; `blank text is not an answer` (`"  "`);
  `photo taken is not evaluated` (`["<64 hex chars>"]`); `photo not captured offline` (`"NOT_CAPTURED_OFFLINE"`);
  `photo empty is not an answer` (`[]`); `signature by card` (`{personId:"…"}`);
  `signature by no-card reason` (`{noCardReason:"Card left at home"}`);
  `signature with a blank reason is not an answer`;
  `bound probe inside the item range passes` (line 3.5, item 0..4);
  `bound probe outside the item range fails` (line 5);
  `bound probe ignores a value sent with it` (value 99, line 3 → PASS);
  `bound probe with no reading is not answered`; `bound probe on an item with no range is not evaluated`;
  `bound best before present is not evaluated`; `bound best before missing is not answered`.
  NaN cannot be written in JSON: put `number that is NaN is not an answer` as a plain vitest
  `test` in `cases.test.ts`, outside the shared file.
- required: `mandatory visible field on accept`→true; `… on part-accept`→true;
  `… on reject`→false; `optional field on accept`→false; `hidden mandatory field`→false.
- outcome: `nothing evaluated`→`NOT_EVALUATED` (`[]`); `a pass`→`PASS`;
  `a record-only failure is recorded, not passed`→`FAIL_RECORDED`;
  `a warn failure beside a pass`→`WARN`; `a block failure outranks a warn`→`BLOCK`;
  `an unanswered block field is not a failure`→`NOT_EVALUATED`.

- [ ] **Step 2: Run it to see it fail**

Run: `pnpm --filter @golai/domain exec vitest run src/inspection/cases.test.ts`
Expected: FAIL — `inspectionFieldStatus` is not exported.

- [ ] **Step 3: Implement `types.ts`, `evaluate.ts`, `index.ts`, and the export in `src/index.ts`**

- [ ] **Step 4: Run it to see it pass**

Run: `pnpm --filter @golai/domain exec vitest run src/inspection/cases.test.ts` → all pass.
Then `pnpm --filter @golai/domain typecheck` → no errors.

- [ ] **Step 5: Commit**

```bash
git add packages/domain/src/inspection/types.ts packages/domain/src/inspection/evaluate.ts packages/domain/src/inspection/cases.json packages/domain/src/inspection/cases.test.ts packages/domain/src/inspection/index.ts packages/domain/src/index.ts
git commit -m "feat(it-1): the inspection rules, and one set of cases for both implementations"
```

---

### Task 2: Domain — template resolution

**Files:**

- Create: `packages/domain/src/inspection/resolve.ts`
- Create: `packages/domain/src/inspection/resolve.test.ts`
- Modify: `packages/domain/src/inspection/index.ts`

**Interfaces:**

- Consumes: `InspectionScope` (Task 1).
- Produces:
  - `interface TemplateCandidate { templateId: string; versionId: string; scopeType: InspectionScope; scopeCategoryId: string | null; scopeItemId: string | null }` — the caller passes only **active templates that have a published version**.
  - `MAX_CATEGORY_DEPTH = 10`
  - `resolveInspectionTemplate(candidates: readonly TemplateCandidate[], item: { id: string; categoryId: string }, parentOf: ReadonlyMap<string, string | null>): TemplateCandidate | null` — item scope; else the item's category, then each parent up to `MAX_CATEGORY_DEPTH` steps; else `GLOBAL`; else `null`.

- [ ] **Step 1: Write the failing tests** — `resolve.test.ts`, fixture categories `MEAT` ← `POULTRY` (POULTRY's parent is MEAT), item `CHK` in POULTRY:
  - `an item-scoped template beats every category`
  - `the item's own category beats its parent`
  - `a parent category applies when the item's category has none`
  - `a global template applies when no category matches`
  - `no candidates resolves to null`
  - `a template for another item is ignored`
  - `a category loop terminates` — `parentOf` MEAT→POULTRY, POULTRY→MEAT, only a GLOBAL candidate → returns the GLOBAL one (the test completing is the assertion that it terminates; add `{ timeout: 1000 }`).

- [ ] **Step 2: Run** `pnpm --filter @golai/domain exec vitest run src/inspection/resolve.test.ts` — expected FAIL (not exported).
- [ ] **Step 3: Implement `resolveInspectionTemplate` and export it**
- [ ] **Step 4: Run** the same command — expected PASS.
- [ ] **Step 5: Commit**

```bash
git add packages/domain/src/inspection/resolve.ts packages/domain/src/inspection/resolve.test.ts packages/domain/src/inspection/index.ts
git commit -m "feat(it-1): which form applies to an item — item, then category upward, then global"
```

---

### Task 3: Domain — draft validation

**Files:**

- Create: `packages/domain/src/inspection/validate.ts`
- Create: `packages/domain/src/inspection/validate.test.ts`
- Modify: `packages/domain/src/inspection/index.ts`

**Interfaces:**

- Consumes: `InspectionFieldRule`, `InspectionFieldDraft` (Task 1).
- Produces:
  - `inspectionFieldCanFail(field: InspectionFieldRule): boolean` — `CHECK`; `NUMBER` bound to `PROBE_TEMP` or with a min or max; `RATING` with a min; `SINGLE_SELECT`/`MULTI_SELECT` with at least one option `passes: false`. Everything else `false`.
  - `type InspectionDraftIssueCode = "LABEL_EN_REQUIRED" | "OPTIONS_REQUIRED" | "OPTIONS_ON_WRONG_TYPE" | "OPTION_VALUES_INVALID" | "NO_PASSING_OPTION" | "RANGE_ON_WRONG_TYPE" | "RANGE_INVERTED" | "RATING_OUT_OF_SCALE" | "CONDITIONAL_NOT_YET" | "BINDING_WRONG_TYPE" | "BOUND_FIELD_HAS_RANGE" | "DUPLICATE_BINDING" | "DUPLICATE_SEQUENCE" | "BLOCK_ON_UNFAILABLE" | "TOO_MANY_VISIBLE_FIELDS"`
  - `interface InspectionDraftIssue { code: InspectionDraftIssueCode; sequence: number | null }`
  - `VISIBLE_FIELD_WARNING_THRESHOLD = 10`
  - `validateInspectionDraft(fields: readonly InspectionFieldDraft[]): { errors: InspectionDraftIssue[]; warnings: InspectionDraftIssue[] }` — `TOO_MANY_VISIBLE_FIELDS` is the only warning (more than 10 visible fields, `sequence: null`); every other code is an error. `OPTION_VALUES_INVALID` covers a blank or duplicated option value. `BINDING_WRONG_TYPE`: `PROBE_TEMP`→NUMBER, `BEST_BEFORE`/`MFG_DATE`→DATE, `BATCH_NO`→TEXT. `RANGE_ON_WRONG_TYPE` covers `minValue`/`maxValue`/`targetValue` on anything but NUMBER or RATING. `RATING_OUT_OF_SCALE`: a rating bound outside 1–5. `CONDITIONAL_NOT_YET`: `mandatoryMode === "CONDITIONAL"` or a non-null `conditionExpr`. `BLOCK_ON_UNFAILABLE`: `blockingMode !== "RECORD_ONLY"` and `!inspectionFieldCanFail(field)`.

- [ ] **Step 1: Write the failing tests** — one test per code, each building a minimal valid draft field and changing one thing, asserting `errors` equals `[{ code, sequence }]` exactly; plus:
  - `a valid two-field draft has no errors and no warnings`
  - `eleven visible fields warn; ten do not; hidden fields do not count`
  - `an option value with a quote is valid` (`"Grade 'A'"`)
  - `canFail` table: CHECK→true; NUMBER no bounds→false; NUMBER max only→true; NUMBER bound PROBE_TEMP→true; RATING no min→false; SINGLE_SELECT all passing→false; SINGLE_SELECT one failing→true; DATE/TEXT/PHOTO/SIGNATURE→false.
- [ ] **Step 2: Run** `pnpm --filter @golai/domain exec vitest run src/inspection/validate.test.ts` — expected FAIL.
- [ ] **Step 3: Implement and export**
- [ ] **Step 4: Run** the same command — PASS. Then `pnpm --filter @golai/domain test` — the whole package passes.
- [ ] **Step 5: Commit**

```bash
git add packages/domain/src/inspection/validate.ts packages/domain/src/inspection/validate.test.ts packages/domain/src/inspection/index.ts
git commit -m "feat(it-1): a draft form says what is wrong with it before it can be published"
```

---

### Task 4: Migration — the template tables, their guards, resolution in SQL

**Files:**

- Create: `scripts/parse-sql.py`
- Create: `supabase/migrations/<timestamp>_inspection_templates.sql` — via `pnpm exec supabase migration new inspection_templates`
- Create: `supabase/tests/038-inspection-templates.test.sql`
- Modify: `packages/db/src/types.ts` (Tables + Enums for the four tables)
- Modify: `docs/HOW_IT_WORKS.md` (new section; update the "What is deliberately not built" bullet)

**Interfaces:**

- Consumes: the enum values from Task 1; `public.enforcement_mode`; `app.accessible_properties()`.
- Produces (SQL):
  - Enums: `public.inspection_scope`, `public.inspection_version_status ('DRAFT','PUBLISHED','SUPERSEDED')`, `public.inspection_field_type`, `public.inspection_mandatory_mode`, `public.inspection_binding`, `public.inspection_template_event_kind ('PUBLISHED','SWITCHED_ON','SWITCHED_OFF')`, `public.inspection_result_status`, `public.inspection_outcome`.
  - `app.inspection_field_can_fail(p_field_type public.inspection_field_type, p_min numeric, p_max numeric, p_options jsonb, p_binds_to public.inspection_binding) returns boolean` — `immutable`; the same rule as `inspectionFieldCanFail`; used by a CHECK below.
  - `public.inspection_template (id, property_id, name, scope_type, scope_category_id, scope_item_id, is_active bool default false, created_by, created_at)` — check `inspection_template_scope_shape`: GLOBAL → both null; CATEGORY → category set, item null; ITEM → item set, category null. Composite FKs to `item_category` and `item`. Unique index `inspection_template_one_active_per_scope` on `(property_id, scope_type, scope_category_id, scope_item_id) nulls not distinct where is_active`. `unique (property_id, id)`. Trigger refusing any change to `property_id`, `scope_*`.
  - `public.inspection_template_version (id, property_id, template_id, version_no int, status default 'DRAFT', allow_substitution bool default false, published_at, published_by, created_by, created_at)` — `unique (template_id, version_no)`, partial unique `(template_id) where status = 'DRAFT'`, partial unique `(template_id) where status = 'PUBLISHED'`, `unique (property_id, id)`.
  - `public.inspection_field (id, property_id, version_id, sequence int, field_type, label jsonb, help text, is_visible bool default true, mandatory_mode default 'NEVER', blocking_mode public.enforcement_mode default 'RECORD_ONLY', min_value numeric(10,2), max_value numeric(10,2), target_value numeric(10,2), options jsonb, binds_to, condition_expr text)` — `unique (version_id, sequence)`, partial unique `(version_id, binds_to) where binds_to is not null`, and named checks:
    - `inspection_field_label_en`: `label ? 'en' and length(trim(label ->> 'en')) > 0`
    - `inspection_field_options_shape`: options present iff a select type; for selects a non-empty array with at least one `passes = true` (`jsonb_path_exists(options, '$[*] ? (@.passes == true)')`)
    - `inspection_field_range_type`: min / max / target only on NUMBER or RATING
    - `inspection_field_range_order`: `min_value <= max_value` when both set
    - `inspection_field_rating_scale`: rating bounds within 1–5
    - `inspection_field_no_conditional_yet`: `mandatory_mode <> 'CONDITIONAL' and condition_expr is null`
    - `inspection_field_binding_type`: as `BINDING_WRONG_TYPE`
    - `inspection_field_bound_has_no_range`: bound → min / max / target all null
    - `inspection_field_block_needs_a_fail`: `blocking_mode = 'RECORD_ONLY' or app.inspection_field_can_fail(field_type, min_value, max_value, options, binds_to)`
  - `public.inspection_template_event (id, property_id, template_id, version_id, event, note, actor, actor_name, occurred_at default now())` — check: `event = 'SWITCHED_ON' or length(trim(coalesce(note, ''))) > 0`.
  - Guards, all raising errcode `55000` with a sentence a person can act on:
    - `inspection_version_guard` (before update or delete): `DRAFT` rows may change or be deleted; `PUBLISHED → SUPERSEDED` with every other column unchanged is allowed; anything else refused ("A published inspection form cannot be changed. Edit it to make a new version.").
    - `inspection_field_guard` (before insert, update or delete): refused unless the parent version is `DRAFT`. If the parent is not found, allow — that is the cascade from discarding a draft, since non-draft versions cannot be deleted.
    - `inspection_template_event_guard`: refuses update and delete.
  - `app.resolve_inspection_version(p_property_id uuid, p_item_id uuid) returns uuid` — `stable`, `security definer`; the same precedence as `resolveInspectionTemplate`, over active templates whose version has `status = 'PUBLISHED'`; category climb by recursive CTE capped at depth 10. `revoke all … from public, anon, authenticated` (internal; `post_grn` calls it in IT-3).
  - Comments on each table and on the CHECK naming spec C13, as the repo's migrations do.

`scripts/parse-sql.py` — `python scripts/parse-sql.py FILE...`: `pglast.parse_sql` on the whole file; `pglast.parse_plpgsql` on each `create … function … language plpgsql` statement; `pglast.parse_sql` on every `$q$…$q$` body; print `file: ok` or `file: <statement start>: <error>` and exit 1 on any failure. A comment at the top cites the CLAUDE.md rule it exists for.

- [ ] **Step 1: Write `038-inspection-templates.test.sql`**

Fixture (as the superuser): users `a1@insp.test` and `b1@insp.test` in `auth.users`; `system.provision_property('a1@insp.test','Group IA','IA','Insp A')` and the same for `b1`/`IB`. In IA: category `POULTRY` (parent `MEAT`); items `CHK` (POULTRY, cold-chain, `temp_min_c` 0, `temp_max_c` 4, base unit KG) and `RICE` (PROVISIONS). Five templates inserted directly, each with a version inserted as `DRAFT`, given one valid CHECK field, then updated to `PUBLISHED` unless stated:
`T_GLOBAL` (GLOBAL, **active**), `T_MEAT` (CATEGORY MEAT), `T_ITEM` (ITEM CHK), `T_POULTRY_DRAFT` (CATEGORY POULTRY, left as DRAFT), `T_SPARE` (GLOBAL — the one the guard tests mutate, so resolution's fixtures stay intact). All but `T_GLOBAL` inactive. One `PUBLISHED` event row for `T_GLOBAL`. A `ctx` temp table carries every id; `grant select on ctx to authenticated`.

Assertions, in order:

1. `throws_ok` — a TEXT field with `blocking_mode 'BLOCK'` → `23514` · "a Block on a field that cannot fail is refused"
2. `throws_ok` — `mandatory_mode 'CONDITIONAL'` → `23514`
3. `throws_ok` — `binds_to 'PROBE_TEMP'` on a TEXT field → `23514`
4. `throws_ok` — SINGLE_SELECT whose only option has `passes: false` → `23514`
5. `throws_ok` — label `{"en":"  "}` → `23514`
6. `lives_ok` — a valid NUMBER field (0–4, WARN) into `T_POULTRY_DRAFT`'s DRAFT version
7. `throws_ok` — update `T_SPARE`'s published field → `55000`
8. `throws_ok` — insert a field into `T_SPARE`'s published version → `55000`
9. `throws_ok` — delete `T_SPARE`'s published version → `55000`
10. `lives_ok` — `T_SPARE` version `PUBLISHED → SUPERSEDED`, status only
11. `throws_ok` — change `published_at` on that SUPERSEDED row → `55000`
12. `throws_ok` — a second DRAFT for `T_POULTRY_DRAFT` → `23505`
13. `throws_ok` — set `T_SPARE.is_active = true` while `T_GLOBAL` is active → `23505`
14. `throws_ok` — an IA template scoped to an IB category id → `23503`
15. `throws_ok` — CATEGORY scope with `scope_item_id` set → `23514`
16. `throws_ok` — update the event row → `55000`
17. As `a1` (`set local role authenticated` + claims): `is(count(inspection_template), 5)`
18. As `a1`: `throws_ok` — direct insert into `inspection_template` → `42501`
19. As `b1`: `is(count(inspection_template), 0)` · "another property's forms are invisible"
20. `reset role`. With only `T_GLOBAL` active: `is(app.resolve_inspection_version(IA, CHK), <T_GLOBAL version>)`
21. Activate `T_MEAT`: resolves to `T_MEAT`'s version · "the parent category applies to a poultry item"
22. Activate `T_ITEM`: resolves to `T_ITEM`'s version
23. `is(app.resolve_inspection_version(IA, RICE), <T_GLOBAL version>)`
24. Activate `T_POULTRY_DRAFT` and deactivate `T_ITEM`: CHK resolves to `T_MEAT`'s · "an active form with no published version is skipped"
25. Deactivate `T_MEAT`; `set local statement_timeout = '2s'`; make MEAT's parent POULTRY (POULTRY's is already MEAT — a loop with nothing on it); `is(app.resolve_inspection_version(IA, CHK), <T_GLOBAL version>)` · "a category loop ends at the global form instead of hanging"

- [ ] **Step 2: Write the migration** to the Interfaces above.
- [ ] **Step 3: Add the four tables and eight enums to `packages/db/src/types.ts`**, in the shape of the `facility_room` entry (Row / Insert / Update / Relationships). No `Functions` entries yet — nothing in the app calls these until IT-2.
- [ ] **Step 4: Add the HOW_IT_WORKS section** "Inspection forms (Gate 3a)": what exists after IT-1 (versioned forms, three switches, the floor untouched, resolution order, the two implementations sharing one set of cases); **what it deliberately does not do yet**: no screen (IT-2), receiving does not use it (IT-3), no conditional logic or vendor-tier scope (P2 / P3). Rewrite the "Inspection templates" bullet under "What is deliberately not built" to match.
- [ ] **Step 5: Verify locally**

```bash
python scripts/parse-sql.py supabase/migrations/*_inspection_templates.sql supabase/tests/038-inspection-templates.test.sql
node scripts/check-test-plans.mjs
node scripts/check-feature-docs.mjs origin/main
pnpm typecheck && pnpm test && pnpm build && pnpm format:check
```

Expected: every file `ok`; plans match; feature docs pass; all green.

- [ ] **Step 6: Commit, push, read CI**

```bash
git add scripts/parse-sql.py supabase/migrations/<timestamp>_inspection_templates.sql supabase/tests/038-inspection-templates.test.sql packages/db/src/types.ts docs/HOW_IT_WORKS.md
git commit -m "feat(it-1): inspection forms as versioned rows, immutable once published"
git push origin ui-foundations
```

Expected: both CI jobs `success` for the pushed sha, including "Types cover the schema". On
failure, read the annotations, fix, push again.

---

### Task 5: Evaluation in SQL, and the generator that keeps it identical to the domain

**Files:**

- Create: `supabase/migrations/<timestamp>_inspection_evaluation.sql` — via `pnpm exec supabase migration new inspection_evaluation`
- Create: `scripts/gen-inspection-cases.mjs`
- Create: `supabase/tests/039-inspection-cases.test.sql` (generated — never edited by hand)
- Modify: `.github/workflows/ci.yml` (one step in `verify`, after "pgTAP plan counts")
- Modify: `docs/HOW_IT_WORKS.md` (one paragraph: the two implementations and the generated test)

**Interfaces:**

- Consumes: `cases.json` (Task 1); the enums from Task 4.
- Produces (all `immutable`, `security definer`, `set search_path = ''`, `revoke all … from public, anon, authenticated`):
  - `app.inspection_field_status(p_field jsonb, p_value jsonb, p_line jsonb) returns public.inspection_result_status` — `p_field` keys `field_type, is_visible, mandatory_mode, blocking_mode, min_value, max_value, options, binds_to` (so `to_jsonb(inspection_field_row)` fits in IT-3); `p_line` keys `receipt_temp_c, item_temp_min_c, item_temp_max_c, best_before, mfg_date, batch_no`; SIGNATURE values `{person_id}` / `{no_card_reason}`. SQL `NULL` and jsonb `null` are the same. A NUMBER must be `jsonb_typeof = 'number'`.
  - `app.inspection_answer_required(p_field jsonb, p_decision public.grn_line_decision) returns boolean`
  - `app.inspection_line_outcome(p_results jsonb) returns public.inspection_outcome` — `p_results` is `[{status, blocking_mode}]`
- Produces (`scripts/gen-inspection-cases.mjs`): `node scripts/gen-inspection-cases.mjs` writes `039`; with `--check` it writes nothing, exits 1 if the file is missing or differs, printing "039-inspection-cases.test.sql is stale — run node scripts/gen-inspection-cases.mjs". It merges `fieldDefaults` / `lineDefaults`, converts object keys camelCase → snake_case recursively (option keys `value`, `passes`, `label` and label keys are unaffected), emits `JSON.stringify(...)` with `'` doubled as `'…'::jsonb` literals, and one `select is(…)` per case using the case `name` as the description. The header line says the file is generated, from what, and by what. It ends `select finish(); rollback;`.

- [ ] **Step 1: Write the generator, then run it** — `node scripts/gen-inspection-cases.mjs`. Expected: `039` exists with `select plan(n)` equal to the number of cases in `cases.json`.
- [ ] **Step 2: Prove `--check` discriminates** — run `node scripts/gen-inspection-cases.mjs --check` → exit 0; change one `expected` in `039` by hand, run again → exit 1 with the stale message; restore with the generator. (CLAUDE.md: a check that can only return the answer you expect is not a check.)
- [ ] **Step 3: Write the migration** to the Interfaces above, the rules being Task 1's table verbatim.
- [ ] **Step 4: Add the CI step** in `verify`, after "pgTAP plan counts":

```yaml
# The inspection rules exist twice — TypeScript on the device, SQL on the server —
# and are tested from one file of cases. A stale generated test would let the two
# drift while both suites stayed green.
- name: Inspection cases are current
  run: node scripts/gen-inspection-cases.mjs --check
```

- [ ] **Step 5: Verify locally** — `python scripts/parse-sql.py` on the migration and `039`; `node scripts/check-test-plans.mjs`; `node scripts/gen-inspection-cases.mjs --check`; `pnpm format:check`.
- [ ] **Step 6: Commit, push, read CI**

```bash
git add supabase/migrations/<timestamp>_inspection_evaluation.sql scripts/gen-inspection-cases.mjs supabase/tests/039-inspection-cases.test.sql .github/workflows/ci.yml docs/HOW_IT_WORKS.md
git commit -m "feat(it-1): the server evaluates a form by the same cases the device does"
git push origin ui-foundations
```

Expected: CI green, including every `039` assertion and "Inspection cases are current".

---

### Task 6: The admin RPCs, and the capability that matches them

**Files:**

- Create: `supabase/migrations/<timestamp>_inspection_template_admin.sql` — via `pnpm exec supabase migration new inspection_template_admin`
- Create: `supabase/tests/040-inspection-template-admin.test.sql`
- Modify: `packages/domain/src/access/capabilities.ts` (add `"inspection.manage"`; grant to FSO — OWNER and ADMIN already hold every capability)
- Modify: `packages/domain/src/access/capabilities.test.ts`
- Modify: `CLAUDE.md` (one line under non-negotiable 9)
- Modify: `docs/HOW_IT_WORKS.md` (who may build forms, and the event log)

**Interfaces:**

- Consumes: Task 4's tables and guards; `app.require_module`, `app.has_property_role`.
- Produces:
  - `app.require_inspection_admin(p_property_id uuid) returns void` — `perform app.require_module(p_property_id, 'RECEIVING')`; then `OWNER`/`ADMIN`/`FSO` via `app.has_property_role`, else raise `42501` "Only an administrator or the food safety officer can change inspection forms."
  - `app.current_actor_name() returns text` — the `move_stock` snapshot rule: `full_name` from `raw_user_meta_data`, else email.
  - `public.create_inspection_template(p_property_id uuid, p_name text, p_scope_type public.inspection_scope, p_scope_category_id uuid, p_scope_item_id uuid) returns uuid` — inactive template plus an empty DRAFT v1.
  - `public.save_inspection_draft(p_property_id uuid, p_template_id uuid, p_allow_substitution boolean, p_fields jsonb) returns uuid` — creates the DRAFT (next `version_no`) if none; replaces all of its fields with `p_fields` (snake_case field objects, as in the Task 5 shape plus `sequence, label, help, target_value`); refuses duplicate or blank option values with `23514` before inserting; table checks refuse the rest. Returns the draft's id.
  - `public.discard_inspection_draft(p_property_id uuid, p_template_id uuid) returns void` — no draft → `55000`.
  - `public.publish_inspection_version(p_property_id uuid, p_template_id uuid, p_note text) returns uuid` — blank note → `23514`; no draft → `55000`; previous PUBLISHED → SUPERSEDED; draft → PUBLISHED with `published_at = now()`, `published_by = auth.uid()`; event `PUBLISHED` with note, `actor_name = app.current_actor_name()`.
  - `public.set_inspection_template_active(p_property_id uuid, p_template_id uuid, p_active boolean, p_note text) returns void` — on: needs a PUBLISHED version (else `55000`); any other active template on the same scope is switched off with event note "Replaced by <name>" (C8); event `SWITCHED_ON`. Off: blank note → `23514`; event `SWITCHED_OFF`.
  - `public.clone_inspection_template(p_property_id uuid, p_source_template_id uuid, p_name text, p_scope_type public.inspection_scope, p_scope_category_id uuid, p_scope_item_id uuid) returns uuid` — new inactive template; DRAFT v1 copying the source's PUBLISHED fields (its DRAFT if it has never been published) and `allow_substitution`.
  - Capability `"inspection.manage"`.
  - CLAUDE.md, under rule 9: "Inspection-form field blocking (`inspection_field.blocking_mode`) is the property's own form setting, settable by ADMIN / OWNER / FSO with a logged note — decided 2026-12-03 (design doc D1). It is not `rule_config`; rule 9 holds as written."

- [ ] **Step 1: Write the failing capability test** — `capabilities.test.ts`: `FSO can manage inspection forms`, `ADMIN can`, `STOREKEEPER cannot`, `GM cannot`. Run `pnpm --filter @golai/domain exec vitest run src/access/capabilities.test.ts` → FAIL. Add the capability → PASS.
- [ ] **Step 2: Write `040-inspection-template-admin.test.sql`**

Fixture: users `ad@itadm.test` (provisioned owner/admin of IA), `fso@itadm.test` (FSO, IA), `sk@itadm.test` (STOREKEEPER, IA), `gm@itadm.test` (GM, IA), `adb@itadm.test` (provisioned, IB); IA category `POULTRY` under `MEAT`; an IB category id in `ctx`. Ids created by the RPCs are found by name through `ctx`-style lookups under `reset role`.

1. As FSO: `ok(create_inspection_template(IA,'Meat check','GLOBAL',null,null) is not null)`
2. As STOREKEEPER: `throws_ok` create → `42501`
3. As GM: `throws_ok` create → `42501`
4. As FSO: `lives_ok` save draft — CHECK "Packaging intact" BLOCK, NUMBER "Core temp" 0–4 WARN
5. `throws_ok` save draft with two options sharing a value → `23514`
6. `throws_ok` publish with note `'  '` → `23514`
7. `lives_ok` publish with note "First version"
8. `is(status, published_by)` of v1 = `('PUBLISHED', fso id)`
9. `is(count of PUBLISHED events with note 'First version')`, 1
10. `lives_ok` switch on, note null
    (Then, as plain `select`s rather than assertions: save a second draft with three fields.)
11. `is(version_no of the DRAFT, 2)`
12. `is(count of fields on v1, 2)` · "editing the form never alters the published version" (criterion 23)
13. `lives_ok` publish v2, note "Added drip loss"
14. `is(status of v1, 'SUPERSEDED')`
15. `throws_ok` switch off with note `''` → `23514`
    (Plain `select`s: create a second GLOBAL template "Meat check v2", save a draft, publish it.)
16. `lives_ok` switch the second template on
17. `is(is_active of the first, false)` · "switching on a second form for the same scope switches the first off"
18. `is(count of SWITCHED_OFF events on the first with note like 'Replaced by%', 1)`
19. `throws_ok` switch on a template with no published version → `55000`
20. `throws_ok` publish with no draft → `55000`
21. `lives_ok` save a draft, then `discard_inspection_draft`
22. `is(count of DRAFT versions on that template, 0)`
23. `throws_ok` discard when there is no draft → `55000`
24. `ok(clone_inspection_template(IA, first, 'Meat check (poultry)', 'CATEGORY', POULTRY, null) is not null)`
25. `is(field count of the clone's DRAFT v1, 3)`
26. `is(is_active of the clone, false)`
27. As IB's admin: `throws_ok` publish IA's template id → `42501`
28. As IA's admin: `throws_ok` create a CATEGORY template with IB's category id → `42501`
29. `reset role`; switch IA's `RECEIVING` module off (`property_module` row, `enabled false`); as IA's admin `throws_ok` create → `42501` · "the module is part of the door"

- [ ] **Step 3: Write the migration** to the Interfaces above.
- [ ] **Step 4: Update CLAUDE.md and HOW_IT_WORKS** as listed.
- [ ] **Step 5: Verify locally** — `python scripts/parse-sql.py` on the migration and `040`; `node scripts/check-test-plans.mjs`; `pnpm typecheck && pnpm test && pnpm build && pnpm format:check`.
- [ ] **Step 6: Commit, push, read CI**

```bash
git add supabase/migrations/<timestamp>_inspection_template_admin.sql supabase/tests/040-inspection-template-admin.test.sql packages/domain/src/access/capabilities.ts packages/domain/src/access/capabilities.test.ts CLAUDE.md docs/HOW_IT_WORKS.md
git commit -m "feat(it-1): an administrator or the FSO builds, publishes and switches forms, with a note"
git push origin ui-foundations
```

Expected: CI green on the pushed sha.

---

### Task 7: Close the phase

**Files:**

- Modify: `C:\Users\nalaw\.claude\projects\c--Users-nalaw-Desktop-Hotel-Managment-Software\memory\golai-build-status.md` (IT-1 state)

- [ ] **Step 1: Check the done line** (spec §10, IT-1): CI green including pgTAP on the last pushed sha; domain tests cover every rule in spec §7; HOW_IT_WORKS and the CLAUDE.md line present. Re-read the CI result for the final sha; do not reuse an earlier run's.
- [ ] **Step 2: Confirm nothing reached production** — `main` is untouched; migrations reach production only when the owner merges. State that the three migrations are waiting in the PR.
- [ ] **Step 3: Update memory** — IT-1 done on `ui-foundations` at `<sha>`, not merged; next is IT-2 (the admin screen), waiting for the owner's go.
- [ ] **Step 4: Report** to the owner: what exists, what does not yet (no screen, receiving untouched), the CI evidence, and that IT-2 needs their go.

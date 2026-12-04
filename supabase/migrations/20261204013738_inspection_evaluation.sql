-- The inspection rules, on the server.
--
-- packages/domain/src/inspection/evaluate.ts judges answers on the device, so a
-- storekeeper sees a line's outcome before posting with no network. These are the same
-- judgements in SQL, because the server is the one that has to be right: post_grn calls
-- them in IT-3, and the device's own verdict is never what gets stored.
--
-- Two implementations of one rule drift (CLAUDE.md 16). These are tested from the same
-- cases as the TypeScript — supabase/tests/039-inspection-cases.test.sql is GENERATED from
-- packages/domain/src/inspection/cases.json, and CI fails if it is stale. Change a rule
-- here and not there and the generated test goes red.
--
-- Shapes, snake_case throughout so `to_jsonb(inspection_field_row)` fits directly:
--   p_field  {field_type, is_visible, mandatory_mode, blocking_mode, min_value, max_value,
--             options, binds_to}
--   p_line   {receipt_temp_c, item_temp_min_c, item_temp_max_c, best_before, mfg_date,
--             batch_no} — what the receipt line itself holds
--   p_value  the answer: boolean, number, string, array of strings, "NOT_CAPTURED_OFFLINE",
--            or {person_id} / {no_card_reason} for a signature
--
-- An answer of the wrong shape is NOT_ANSWERED rather than a guess. "4" sent to a number
-- field, a rating of 2.5, an option nobody defined: treating any of them as an answer
-- would let a malformed value satisfy a mandatory field or pass a check it never made.
--
-- Not SECURITY DEFINER: they read no table, so they need no one's privileges but the
-- caller's.

create or replace function app.inspection_field_status(p_field jsonb, p_value jsonb, p_line jsonb)
returns public.inspection_result_status
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_type    text := p_field ->> 'field_type';
  v_binds   text := p_field ->> 'binds_to';
  v_min     numeric := (p_field ->> 'min_value')::numeric;
  v_max     numeric := (p_field ->> 'max_value')::numeric;
  -- `-> 'options'` on a null option list is the jsonb scalar null, not SQL null, and
  -- jsonb_array_elements raises on a scalar. An empty array is the honest stand-in.
  v_options jsonb := case
                       when jsonb_typeof(p_field -> 'options') = 'array' then p_field -> 'options'
                       else '[]'::jsonb
                     end;
  v_value   jsonb := case
                       when p_value is null or jsonb_typeof(p_value) = 'null' then null
                       else p_value
                     end;
  v_temp    numeric;
  v_lo      numeric;
  v_hi      numeric;
  v_num     numeric;
  v_fact    text;
  v_passes  boolean;
  v_known   integer;
  v_failing integer;
begin
  if not coalesce((p_field ->> 'is_visible')::boolean, true) then
    return 'NOT_EVALUATED';
  end if;

  -- A bound field reads the line, never the answer: it was never shown as a second input.
  -- The temperature is judged against the item's own range, never one on the form, so a
  -- Block and the register's in-range column cannot disagree (design call C3).
  if v_binds = 'PROBE_TEMP' then
    v_temp := (p_line ->> 'receipt_temp_c')::numeric;
    v_lo   := (p_line ->> 'item_temp_min_c')::numeric;
    v_hi   := (p_line ->> 'item_temp_max_c')::numeric;
    if v_temp is null then return 'NOT_ANSWERED'; end if;
    if v_lo is null or v_hi is null then return 'NOT_EVALUATED'; end if;
    if v_temp >= v_lo and v_temp <= v_hi then return 'PASS'; end if;
    return 'FAIL';
  end if;

  if v_binds is not null then
    v_fact := p_line ->> case v_binds
                           when 'BEST_BEFORE' then 'best_before'
                           when 'MFG_DATE'    then 'mfg_date'
                           else 'batch_no'
                         end;
    if length(trim(coalesce(v_fact, ''))) = 0 then return 'NOT_ANSWERED'; end if;
    return 'NOT_EVALUATED';
  end if;

  if v_value is null then
    return 'NOT_ANSWERED';
  end if;

  case v_type
    when 'CHECK' then
      if jsonb_typeof(v_value) <> 'boolean' then return 'NOT_ANSWERED'; end if;
      if (v_value #>> '{}')::boolean then return 'PASS'; end if;
      return 'FAIL';

    when 'NUMBER' then
      if jsonb_typeof(v_value) <> 'number' then return 'NOT_ANSWERED'; end if;
      if v_min is null and v_max is null then return 'NOT_EVALUATED'; end if;
      v_num := (v_value #>> '{}')::numeric;
      -- Inclusive at both ends: 4.0 °C against 0–4 is in range.
      if (v_min is null or v_num >= v_min) and (v_max is null or v_num <= v_max) then
        return 'PASS';
      end if;
      return 'FAIL';

    when 'RATING' then
      if jsonb_typeof(v_value) <> 'number' then return 'NOT_ANSWERED'; end if;
      v_num := (v_value #>> '{}')::numeric;
      if v_num <> trunc(v_num) or v_num < 1 or v_num > 5 then return 'NOT_ANSWERED'; end if;
      if v_min is null then return 'NOT_EVALUATED'; end if;
      if v_num >= v_min then return 'PASS'; end if;
      return 'FAIL';

    when 'SINGLE_SELECT' then
      if jsonb_typeof(v_value) <> 'string' then return 'NOT_ANSWERED'; end if;
      select (o ->> 'passes')::boolean into v_passes
        from jsonb_array_elements(v_options) o
       where o ->> 'value' = v_value #>> '{}'
       limit 1;
      if not found then return 'NOT_ANSWERED'; end if;
      if v_passes then return 'PASS'; end if;
      return 'FAIL';

    when 'MULTI_SELECT' then
      if jsonb_typeof(v_value) <> 'array' then return 'NOT_ANSWERED'; end if;
      -- Only the options that were chosen; a chosen value nobody defined is ignored.
      select count(*), count(*) filter (where not coalesce((o ->> 'passes')::boolean, false))
        into v_known, v_failing
        from jsonb_array_elements(v_options) o
       where exists (
               select 1 from jsonb_array_elements(v_value) c
                where jsonb_typeof(c) = 'string' and c #>> '{}' = o ->> 'value'
             );
      if v_known = 0 then return 'NOT_ANSWERED'; end if;
      if v_failing > 0 then return 'FAIL'; end if;
      return 'PASS';

    when 'DATE', 'TEXT' then
      if jsonb_typeof(v_value) = 'string' and length(trim(v_value #>> '{}')) > 0 then
        return 'NOT_EVALUATED';
      end if;
      return 'NOT_ANSWERED';

    when 'PHOTO' then
      -- The device could not upload: an honest gap, not a fault in the goods (call C10).
      if jsonb_typeof(v_value) = 'string' and v_value #>> '{}' = 'NOT_CAPTURED_OFFLINE' then
        return 'NOT_CAPTURED_OFFLINE';
      end if;
      if jsonb_typeof(v_value) = 'array'
         and jsonb_array_length(v_value) > 0
         and not exists (
               select 1 from jsonb_array_elements(v_value) e
                where jsonb_typeof(e) <> 'string' or length(trim(e #>> '{}')) = 0
             ) then
        return 'NOT_EVALUATED';
      end if;
      return 'NOT_ANSWERED';

    when 'SIGNATURE' then
      -- A scanned card, or the reason there was none (call C6): the dock never waits for one.
      if jsonb_typeof(v_value) <> 'object' then return 'NOT_ANSWERED'; end if;
      if length(trim(coalesce(v_value ->> 'person_id', ''))) > 0
         or length(trim(coalesce(v_value ->> 'no_card_reason', ''))) > 0 then
        return 'NOT_EVALUATED';
      end if;
      return 'NOT_ANSWERED';

    else
      return 'NOT_ANSWERED';
  end case;
end;
$$;

comment on function app.inspection_field_status(jsonb, jsonb, jsonb) is
  'What one answer says against its field. Mirrors inspectionFieldStatus in packages/domain; both tested from cases.json.';

-- Not on a rejected line (design call C14): turning a wrong or damaged item away on sight
-- needs the floor and a reason, not a form about goods going back on the van.
create or replace function app.inspection_answer_required(
  p_field    jsonb,
  p_decision public.grn_line_decision
)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    coalesce((p_field ->> 'is_visible')::boolean, true)
      and p_field ->> 'mandatory_mode' = 'ALWAYS'
      and p_decision <> 'REJECT',
    false
  );
$$;

comment on function app.inspection_answer_required(jsonb, public.grn_line_decision) is
  'Whether a field must be answered before the line posts. Mirrors inspectionAnswerRequired in packages/domain.';

-- The worst failure on the line decides. Only a FAIL counts: an unanswered field is the
-- mandatory check's business, and a photograph that could not upload is not a failed
-- check. A record-only failure is FAIL_RECORDED, never PASS — the register must show it.
create or replace function app.inspection_line_outcome(p_results jsonb)
returns public.inspection_outcome
language sql
immutable
set search_path = ''
as $$
  with r as (
    select e ->> 'status' as status, e ->> 'blocking_mode' as blocking_mode
      from jsonb_array_elements(
             case when jsonb_typeof(p_results) = 'array' then p_results else '[]'::jsonb end
           ) e
  )
  select (case
    when exists (select 1 from r where status = 'FAIL' and blocking_mode = 'BLOCK') then 'BLOCK'
    when exists (select 1 from r where status = 'FAIL' and blocking_mode = 'WARN')  then 'WARN'
    when exists (select 1 from r where status = 'FAIL')                             then 'FAIL_RECORDED'
    when exists (select 1 from r where status = 'PASS')                             then 'PASS'
    else 'NOT_EVALUATED'
  end)::public.inspection_outcome;
$$;

comment on function app.inspection_line_outcome(jsonb) is
  'A line''s outcome from its results [{status, blocking_mode}]. Mirrors inspectionLineOutcome in packages/domain.';

revoke all on function app.inspection_field_status(jsonb, jsonb, jsonb) from public, anon, authenticated;
revoke all on function app.inspection_answer_required(jsonb, public.grn_line_decision) from public, anon, authenticated;
revoke all on function app.inspection_line_outcome(jsonb) from public, anon, authenticated;

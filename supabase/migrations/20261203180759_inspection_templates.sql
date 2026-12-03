-- Inspection forms — PRD section 4 Gate 3a. Design: docs/superpowers/specs/2026-12-03-inspection-templates-design.md
--
-- The quality check at Terminal 1 stops being a fixed form. A property builds its own,
-- per category or item, and switches them on and off without a developer. This migration
-- is the template side only: the forms, their versions, their fields, and a log of who
-- published or switched what. Nothing in receiving reads them yet (phase IT-3), and the
-- functions that write them arrive in the next two migrations.
--
-- Three things here are load-bearing, and each has a reason that is not obvious from the
-- DDL:
--
-- 1. A PUBLISHED VERSION NEVER CHANGES. Acceptance criterion 23: editing a live template
--    never alters a past inspection record. Inspections will point at a version, so the
--    version has to be the thing that cannot move. Editing makes a new draft; publishing
--    it supersedes the old one, which keeps every field it had. Enforced by trigger, as
--    GRN immutability is, so a stray UPDATE from a psql session fails loudly.
--
-- 2. A BLOCK MUST BE ABLE TO FIRE. A field with no failing answer — free text, a photo, a
--    number with no bounds — set to Block would be a switch that does nothing, and an
--    administrator who sees it believes a control exists. Refused by constraint (design
--    call C13), using the same rule the domain package uses.
--
-- 3. THE FLOOR IS NOT HERE. Item, quantity, best-before on perishables, probe temperature
--    on cold chain, and a reasoned accept/reject stay hard-coded in post_grn (criterion
--    22). A form adds checks above that floor; nothing in these tables can remove one.
--
-- Field blocking is the property's own setting on its own form (owner decision D1,
-- 2026-12-03). It is not rule_config, which still ships RECORD_ONLY with no UI.

-- ---------------------------------------------------------------------------
-- Vocabulary. The same strings as packages/domain/src/inspection/types.ts.
-- ---------------------------------------------------------------------------

create type public.inspection_scope as enum ('GLOBAL', 'CATEGORY', 'ITEM');

create type public.inspection_version_status as enum ('DRAFT', 'PUBLISHED', 'SUPERSEDED');

create type public.inspection_field_type as enum (
  'CHECK', 'NUMBER', 'DATE', 'TEXT', 'SINGLE_SELECT', 'MULTI_SELECT', 'PHOTO', 'RATING', 'SIGNATURE'
);

-- CONDITIONAL is here so the data model is right; a constraint refuses it until P2.
create type public.inspection_mandatory_mode as enum ('ALWAYS', 'CONDITIONAL', 'NEVER');

-- A value the receipt line already captures, which a field reads instead of asking for it
-- again (design call C3). Asking twice is what PRD section 2 says gets fabricated.
create type public.inspection_binding as enum ('PROBE_TEMP', 'BEST_BEFORE', 'MFG_DATE', 'BATCH_NO');

create type public.inspection_template_event_kind as enum ('PUBLISHED', 'SWITCHED_ON', 'SWITCHED_OFF');

-- Returned by the evaluation functions in the next migration, and stored per answer from
-- IT-3. Created here so the vocabulary lands in one place.
create type public.inspection_result_status as enum (
  'PASS', 'FAIL', 'NOT_EVALUATED', 'NOT_ANSWERED', 'NOT_CAPTURED_OFFLINE'
);

-- FAIL_RECORDED is not PASS: a record-only check that failed is still a failure the
-- register has to show.
create type public.inspection_outcome as enum ('PASS', 'FAIL_RECORDED', 'WARN', 'BLOCK', 'NOT_EVALUATED');

-- ---------------------------------------------------------------------------
-- Whether a field has any answer that counts as a failure
-- ---------------------------------------------------------------------------
--
-- `inspectionFieldCanFail` in the domain package, in SQL. A CHECK constraint below calls
-- it, so the rule that decides whether Block is allowed is one statement, not a copy per
-- constraint.

create or replace function app.inspection_field_can_fail(
  p_field_type public.inspection_field_type,
  p_min        numeric,
  p_max        numeric,
  p_options    jsonb,
  p_binds_to   public.inspection_binding
)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select case p_field_type
    when 'CHECK'         then true
    when 'NUMBER'        then p_binds_to is not distinct from 'PROBE_TEMP'
                              or p_min is not null or p_max is not null
    when 'RATING'        then p_min is not null
    when 'SINGLE_SELECT' then coalesce(jsonb_path_exists(p_options, '$[*] ? (@.passes == false)'), false)
    when 'MULTI_SELECT'  then coalesce(jsonb_path_exists(p_options, '$[*] ? (@.passes == false)'), false)
    else false
  end;
$$;

revoke all on function app.inspection_field_can_fail(
  public.inspection_field_type, numeric, numeric, jsonb, public.inspection_binding
) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- The form
-- ---------------------------------------------------------------------------
--
-- Scope is two columns rather than one polymorphic id, because a polymorphic id cannot
-- carry a foreign key, and a composite foreign key is what stops a form being scoped to
-- another property's category (CLAUDE.md 4). Vendor tier joins at P3.

create table public.inspection_template (
  id                uuid primary key default gen_random_uuid(),
  property_id       uuid not null references public.property (id) on delete cascade,
  name              text not null check (length(trim(name)) between 1 and 80),
  scope_type        public.inspection_scope not null,
  scope_category_id uuid,
  scope_item_id     uuid,
  is_active         boolean not null default false,
  created_by        uuid references auth.users (id) on delete set null,
  created_at        timestamptz not null default now(),

  constraint inspection_template_property_id_id_unique unique (property_id, id),

  constraint inspection_template_scope_shape check (
    case scope_type
      when 'GLOBAL'   then scope_category_id is null and scope_item_id is null
      when 'CATEGORY' then scope_category_id is not null and scope_item_id is null
      when 'ITEM'     then scope_item_id is not null and scope_category_id is null
    end
  ),

  constraint inspection_template_category_fk
    foreign key (property_id, scope_category_id)
    references public.item_category (property_id, id) on delete restrict,

  constraint inspection_template_item_fk
    foreign key (property_id, scope_item_id)
    references public.item (property_id, id) on delete restrict
);

comment on table public.inspection_template is
  'A property''s own inspection form for receiving (PRD section 4 Gate 3a). Its questions live on versions; this row is its identity, scope and on/off state.';

create index inspection_template_property_id_idx on public.inspection_template (property_id);

-- One live form per scope, so "which form applies" always has one answer. Switching a
-- second one on switches the first off, in the function that does it (design call C8).
create unique index inspection_template_one_active_per_scope
  on public.inspection_template (property_id, scope_type, scope_category_id, scope_item_id)
  nulls not distinct
  where is_active;

-- ---------------------------------------------------------------------------
-- Its versions
-- ---------------------------------------------------------------------------

create table public.inspection_template_version (
  id                 uuid primary key default gen_random_uuid(),
  property_id        uuid not null references public.property (id) on delete cascade,
  template_id        uuid not null,
  version_no         integer not null check (version_no > 0),
  status             public.inspection_version_status not null default 'DRAFT',
  -- On the version rather than the form, so changing it is a publish with a note, like
  -- every other change to how the form behaves.
  allow_substitution boolean not null default false,
  published_at       timestamptz,
  published_by       uuid references auth.users (id) on delete set null,
  created_by         uuid references auth.users (id) on delete set null,
  created_at         timestamptz not null default now(),

  constraint inspection_template_version_property_id_id_unique unique (property_id, id),
  constraint inspection_template_version_no_unique unique (template_id, version_no),
  constraint inspection_template_version_published_is_stamped
    check (status = 'DRAFT' or published_at is not null),

  constraint inspection_template_version_template_fk
    foreign key (property_id, template_id)
    references public.inspection_template (property_id, id) on delete restrict
);

comment on table public.inspection_template_version is
  'One version of a form. Fixed once published (criterion 23): editing makes a new draft, and publishing it supersedes this one with its fields intact.';

create index inspection_template_version_property_id_idx on public.inspection_template_version (property_id);

create unique index inspection_template_version_one_draft
  on public.inspection_template_version (template_id) where status = 'DRAFT';

create unique index inspection_template_version_one_published
  on public.inspection_template_version (template_id) where status = 'PUBLISHED';

-- ---------------------------------------------------------------------------
-- Its fields — three independent switches each
-- ---------------------------------------------------------------------------

create table public.inspection_field (
  id             uuid primary key default gen_random_uuid(),
  property_id    uuid not null references public.property (id) on delete cascade,
  version_id     uuid not null,
  sequence       integer not null check (sequence > 0),
  field_type     public.inspection_field_type not null,
  -- {"en": ..., "as": ..., "hi": ...}. English required; the dock shows the local label
  -- beneath it where one exists (design call C9).
  label          jsonb not null,
  help           text,

  -- The three switches of PRD section 4 Gate 3a, set independently (criterion 21).
  is_visible     boolean not null default true,
  mandatory_mode public.inspection_mandatory_mode not null default 'NEVER',
  blocking_mode  public.enforcement_mode not null default 'RECORD_ONLY',

  min_value      numeric(10, 2),
  max_value      numeric(10, 2),
  target_value   numeric(10, 2),
  -- [{"value": ..., "label": {...}, "passes": true|false}] on the two select types only.
  options        jsonb,
  binds_to       public.inspection_binding,
  condition_expr text,

  constraint inspection_field_version_sequence_unique unique (version_id, sequence),

  constraint inspection_field_version_fk
    foreign key (property_id, version_id)
    references public.inspection_template_version (property_id, id) on delete cascade,

  constraint inspection_field_label_en check (
    jsonb_typeof(label) = 'object' and length(trim(coalesce(label ->> 'en', ''))) > 0
  ),

  -- CASE, not AND: jsonb_array_length raises on a non-array, and AND does not promise to
  -- test the type first.
  constraint inspection_field_options_shape check (
    case
      when field_type in ('SINGLE_SELECT', 'MULTI_SELECT') then
        case
          when jsonb_typeof(options) = 'array' then
            jsonb_array_length(options) > 0
            and jsonb_path_exists(options, '$[*] ? (@.passes == true)')
          else false
        end
      else options is null
    end
  ),

  constraint inspection_field_range_type check (
    field_type in ('NUMBER', 'RATING')
    or (min_value is null and max_value is null and target_value is null)
  ),

  constraint inspection_field_range_order check (
    min_value is null or max_value is null or min_value <= max_value
  ),

  constraint inspection_field_rating_scale check (
    field_type <> 'RATING'
    or ((min_value is null or min_value between 1 and 5)
        and (max_value is null or max_value between 1 and 5)
        and (target_value is null or target_value between 1 and 5))
  ),

  constraint inspection_field_no_conditional_yet check (
    mandatory_mode <> 'CONDITIONAL' and condition_expr is null
  ),

  constraint inspection_field_binding_type check (
    binds_to is null
    or (binds_to = 'PROBE_TEMP' and field_type = 'NUMBER')
    or (binds_to in ('BEST_BEFORE', 'MFG_DATE') and field_type = 'DATE')
    or (binds_to = 'BATCH_NO' and field_type = 'TEXT')
  ),

  -- A bound temperature is judged against the item's own range, never the form's, so a
  -- Block and the FSSAI register's in-range column cannot disagree (design call C3).
  constraint inspection_field_bound_has_no_range check (
    binds_to is null or (min_value is null and max_value is null and target_value is null)
  ),

  constraint inspection_field_block_needs_a_fail check (
    blocking_mode = 'RECORD_ONLY'
    or app.inspection_field_can_fail(field_type, min_value, max_value, options, binds_to)
  )
);

comment on table public.inspection_field is
  'A question on one version of a form: visible, mandatory and blocking set independently (criterion 21). Fixed with its version once published.';

comment on constraint inspection_field_block_needs_a_fail on public.inspection_field is
  'Design call C13. A Warn or Block on a field that can never fail is a switch that does nothing, and an administrator who sees it believes a control exists.';

create index inspection_field_property_id_idx on public.inspection_field (property_id);

-- One field per binding per version. Two fields reading the same probe value is the
-- second question the binding exists to avoid.
create unique index inspection_field_one_per_binding
  on public.inspection_field (version_id, binds_to) where binds_to is not null;

-- ---------------------------------------------------------------------------
-- Who published and switched what
-- ---------------------------------------------------------------------------
--
-- Owner decision D1: a Block is settable from day one, and every change is logged with
-- who, when and why. A publish carries the note; so does switching a form off. Switching
-- one on needs no reason, because nothing is being removed.

create table public.inspection_template_event (
  id          uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.property (id) on delete cascade,
  template_id uuid not null,
  version_id  uuid,
  event       public.inspection_template_event_kind not null,
  note        text,
  actor       uuid references auth.users (id) on delete set null,
  -- Snapshotted, never a join: who the person was when they acted, which is what an audit
  -- asks, and which survives the login being deleted.
  actor_name  text,
  occurred_at timestamptz not null default now(),

  constraint inspection_template_event_has_a_reason
    check (event = 'SWITCHED_ON' or length(trim(coalesce(note, ''))) > 0),

  constraint inspection_template_event_template_fk
    foreign key (property_id, template_id)
    references public.inspection_template (property_id, id) on delete restrict,

  constraint inspection_template_event_version_fk
    foreign key (property_id, version_id)
    references public.inspection_template_version (property_id, id) on delete restrict
);

comment on table public.inspection_template_event is
  'Append-only. Every publish and every switch of a form, with who and why (owner decision D1).';

create index inspection_template_event_property_id_idx on public.inspection_template_event (property_id);
create index inspection_template_event_template_id_idx on public.inspection_template_event (template_id);

-- ---------------------------------------------------------------------------
-- Guards
-- ---------------------------------------------------------------------------
--
-- Each refuses with 55000 (object not in prerequisite state) and a sentence a person can
-- act on. The one change every guard lets through is a deleted login's id becoming null:
-- `on delete set null` is an UPDATE, and refusing it would make anybody who ever
-- published a form impossible to erase (ADR 0012) — with an error naming this table
-- rather than the user being deleted.

create or replace function app.inspection_template_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (new.property_id, new.scope_type, new.scope_category_id, new.scope_item_id)
     is distinct from (old.property_id, old.scope_type, old.scope_category_id, old.scope_item_id) then
    raise exception 'A form''s scope cannot be changed. Clone it with the new scope instead.'
      using errcode = '55000';
  end if;
  return new;
end;
$$;

create trigger inspection_template_guard
  before update on public.inspection_template
  for each row execute function app.inspection_template_guard();

create or replace function app.inspection_version_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_old jsonb := to_jsonb(old) - 'published_by' - 'created_by';
  v_new jsonb;
begin
  if old.status = 'DRAFT' then
    if tg_op = 'UPDATE' and new.status = 'SUPERSEDED' then
      raise exception 'A draft is published or discarded, never superseded.' using errcode = '55000';
    end if;
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  if tg_op = 'UPDATE' then
    v_new := to_jsonb(new) - 'published_by' - 'created_by';

    -- Erasure: only a user id going to null.
    if v_new = v_old
       and (new.published_by is null or new.published_by = old.published_by)
       and (new.created_by is null or new.created_by = old.created_by) then
      return new;
    end if;

    -- Superseding: status alone moves from PUBLISHED to SUPERSEDED.
    if old.status = 'PUBLISHED' and new.status = 'SUPERSEDED'
       and (v_new - 'status') = (v_old - 'status')
       and new.published_by is not distinct from old.published_by
       and new.created_by is not distinct from old.created_by then
      return new;
    end if;
  end if;

  raise exception 'A published inspection form cannot be changed. Edit it to make a new version.'
    using errcode = '55000';
end;
$$;

create trigger inspection_version_guard
  before update or delete on public.inspection_template_version
  for each row execute function app.inspection_version_guard();

create or replace function app.inspection_field_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_status public.inspection_version_status;
begin
  -- Both ends of an update, so a field cannot be moved out of a draft into a published
  -- version either.
  if tg_op in ('UPDATE', 'DELETE') then
    select status into v_status from public.inspection_template_version where id = old.version_id;
    -- Not found means the parent is being deleted in this statement — the cascade from
    -- discarding a draft, since nothing else can delete a version.
    if v_status is not null and v_status <> 'DRAFT' then
      raise exception 'A published inspection form cannot be changed. Edit it to make a new version.'
        using errcode = '55000';
    end if;
  end if;

  if tg_op in ('INSERT', 'UPDATE') then
    select status into v_status from public.inspection_template_version where id = new.version_id;
    if v_status is distinct from 'DRAFT' then
      raise exception 'A published inspection form cannot be changed. Edit it to make a new version.'
        using errcode = '55000';
    end if;
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

create trigger inspection_field_guard
  before insert or update or delete on public.inspection_field
  for each row execute function app.inspection_field_guard();

create or replace function app.inspection_template_event_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE'
     and (to_jsonb(new) - 'actor') = (to_jsonb(old) - 'actor')
     and new.actor is null then
    return new;
  end if;

  raise exception 'The form log is append-only.' using errcode = '55000';
end;
$$;

create trigger inspection_template_event_guard
  before update or delete on public.inspection_template_event
  for each row execute function app.inspection_template_event_guard();

-- ---------------------------------------------------------------------------
-- Which form applies to an item
-- ---------------------------------------------------------------------------
--
-- `resolveInspectionTemplate` in the domain package, in SQL — post_grn calls this in
-- IT-3 to record which form should have applied. Item, then the item's category and each
-- parent upward, then the property-wide form. Only active forms with a published
-- version: one switched on with nothing published asks nothing, and skipping it lets the
-- next most specific form apply.
--
-- The climb stops at ten levels, the domain's MAX_CATEGORY_DEPTH. The schema forbids a
-- category being its own parent but not a longer loop, and a bound is what makes a loop
-- end at the global form instead of recursing until the statement times out.

create or replace function app.resolve_inspection_version(p_property_id uuid, p_item_id uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  with recursive
    the_item as (
      select i.id, i.category_id
        from public.item i
       where i.property_id = p_property_id and i.id = p_item_id
    ),
    climb (category_id, depth) as (
      select category_id, 0 from the_item
      union all
      select c.parent_id, climb.depth + 1
        from climb
        join public.item_category c
          on c.property_id = p_property_id and c.id = climb.category_id
       where c.parent_id is not null and climb.depth + 1 < 10
    ),
    live as (
      select t.scope_type, t.scope_category_id, t.scope_item_id, v.id as version_id
        from public.inspection_template t
        join public.inspection_template_version v
          on v.template_id = t.id and v.property_id = t.property_id and v.status = 'PUBLISHED'
       where t.property_id = p_property_id and t.is_active
    )
  select ranked.version_id
    from (
      select l.version_id, 0 as rank
        from live l join the_item i on l.scope_type = 'ITEM' and l.scope_item_id = i.id
      union all
      select l.version_id, 1 + c.depth
        from live l join climb c on l.scope_type = 'CATEGORY' and l.scope_category_id = c.category_id
      union all
      select l.version_id, 1000
        from live l where l.scope_type = 'GLOBAL'
    ) ranked
   order by ranked.rank
   limit 1;
$$;

revoke all on function app.resolve_inspection_version(uuid, uuid) from public, anon, authenticated;

comment on function app.resolve_inspection_version(uuid, uuid) is
  'Which published form applies to an item: item, then category upward (ten levels at most), then property-wide. Mirrors resolveInspectionTemplate in packages/domain.';

-- ---------------------------------------------------------------------------
-- Row level security and privileges
-- ---------------------------------------------------------------------------
--
-- Everyone at the property reads the forms — the storekeeper's screen renders them.
-- Nobody writes them directly: the admin functions are the only way in, and they check
-- the role and the module before anything else.

alter table public.inspection_template         enable row level security;
alter table public.inspection_template_version enable row level security;
alter table public.inspection_field            enable row level security;
alter table public.inspection_template_event   enable row level security;

alter table public.inspection_template         force row level security;
alter table public.inspection_template_version force row level security;
alter table public.inspection_field            force row level security;
alter table public.inspection_template_event   force row level security;

create policy inspection_template_select on public.inspection_template
  for select to authenticated
  using (property_id in (select app.accessible_properties()));

create policy inspection_template_version_select on public.inspection_template_version
  for select to authenticated
  using (property_id in (select app.accessible_properties()));

create policy inspection_field_select on public.inspection_field
  for select to authenticated
  using (property_id in (select app.accessible_properties()));

create policy inspection_template_event_select on public.inspection_template_event
  for select to authenticated
  using (property_id in (select app.accessible_properties()));

revoke all on public.inspection_template         from public, anon, authenticated;
revoke all on public.inspection_template_version from public, anon, authenticated;
revoke all on public.inspection_field            from public, anon, authenticated;
revoke all on public.inspection_template_event   from public, anon, authenticated;

grant select on public.inspection_template         to authenticated;
grant select on public.inspection_template_version to authenticated;
grant select on public.inspection_field            to authenticated;
grant select on public.inspection_template_event   to authenticated;

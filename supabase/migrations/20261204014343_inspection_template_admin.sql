-- Building, publishing and switching inspection forms.
--
-- The only way a form is written. `authenticated` holds no insert, update or delete on the
-- four inspection tables; these functions are the door, and each one checks, before it
-- touches anything:
--
--   1. the RECEIVING module — the forms configure receiving, so a property without it has
--      nobody building forms for it, and a member narrowed out of it cannot either;
--   2. the role — OWNER, ADMIN or FSO. PRD section 4 Gate 3a: "built and edited by the
--      Administrator or Food Safety Officer. No developer involvement, ever." The same
--      list `inspection.manage` grants in packages/domain/src/access/capabilities.ts;
--      where the two disagree this one wins and the app has a bug;
--   3. that every id handed in belongs to the property named (CLAUDE.md 4 — SECURITY
--      DEFINER has already bypassed RLS, so nothing can be assumed).
--
-- Owner decision D1 (2026-12-03): a field may Warn or Block from day one, and every change
-- is logged with who, when and why. So a publish needs a note, a switch-off needs a note,
-- and both write to inspection_template_event. Switching a form ON needs none: nothing is
-- being taken away.
--
-- And CLAUDE.md 4b: where an UPDATE or DELETE could match nothing, the affected count is
-- checked. A publish that silently published nothing would be the worst kind of success.

-- ---------------------------------------------------------------------------
-- The two checks every function makes first
-- ---------------------------------------------------------------------------

create or replace function app.require_inspection_admin(p_property_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform app.require_module(p_property_id, 'RECEIVING');

  if not app.has_property_role(
       p_property_id,
       array['OWNER', 'ADMIN', 'FSO']::public.membership_role[]
     ) then
    raise exception 'Only an administrator or the food safety officer can change inspection forms.'
      using errcode = '42501';
  end if;
end;
$$;

revoke all on function app.require_inspection_admin(uuid) from public, anon, authenticated;

-- Who the person was when they acted — the move_stock rule. Snapshotted into the log,
-- because a join to auth.users answers "who is this account now", not "who did this".
create or replace function app.current_actor_name()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(nullif(trim(u.raw_user_meta_data ->> 'full_name'), ''), u.email)
    from auth.users u
   where u.id = (select auth.uid());
$$;

revoke all on function app.current_actor_name() from public, anon, authenticated;

-- A form, re-resolved against the property it was handed. Raising here rather than in
-- each function keeps the refusal one sentence everywhere.
create or replace function app.inspection_template_of(p_property_id uuid, p_template_id uuid)
returns public.inspection_template
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_template public.inspection_template%rowtype;
begin
  select * into v_template
    from public.inspection_template
   where id = p_template_id and property_id = p_property_id;

  if not found then
    raise exception 'That form does not belong to this property.' using errcode = '42501';
  end if;

  return v_template;
end;
$$;

revoke all on function app.inspection_template_of(uuid, uuid) from public, anon, authenticated;

create or replace function app.check_inspection_scope_ids(
  p_property_id       uuid,
  p_scope_category_id uuid,
  p_scope_item_id     uuid
)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_scope_category_id is not null and not exists (
       select 1 from public.item_category where property_id = p_property_id and id = p_scope_category_id) then
    raise exception 'That category does not belong to this property.' using errcode = '42501';
  end if;

  if p_scope_item_id is not null and not exists (
       select 1 from public.item where property_id = p_property_id and id = p_scope_item_id) then
    raise exception 'That item does not belong to this property.' using errcode = '42501';
  end if;
end;
$$;

revoke all on function app.check_inspection_scope_ids(uuid, uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Create
-- ---------------------------------------------------------------------------
--
-- A new form starts off, with an empty draft as version 1. Off, because a form nobody has
-- looked at must not start asking questions at the dock.

create or replace function public.create_inspection_template(
  p_property_id       uuid,
  p_name              text,
  p_scope_type        public.inspection_scope,
  p_scope_category_id uuid,
  p_scope_item_id     uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  perform app.require_inspection_admin(p_property_id);
  perform app.check_inspection_scope_ids(p_property_id, p_scope_category_id, p_scope_item_id);

  insert into public.inspection_template
    (property_id, name, scope_type, scope_category_id, scope_item_id, created_by)
  values
    (p_property_id, trim(p_name), p_scope_type, p_scope_category_id, p_scope_item_id, (select auth.uid()))
  returning id into v_id;

  insert into public.inspection_template_version (property_id, template_id, version_no, created_by)
  values (p_property_id, v_id, 1, (select auth.uid()));

  return v_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Save the draft
-- ---------------------------------------------------------------------------
--
-- Replaces every field of the draft with the list given — the editor holds the whole form
-- and saves it whole, so there is no partial state to reconcile. Opens a draft first if
-- the form has none, which is what "editing a published form" means: the published
-- version is never touched (criterion 23).
--
-- The table constraints refuse a malformed field. Blank or repeated option values are
-- checked here because a constraint cannot compare elements of one array: two options
-- sharing a value would make an answer that cannot say which was meant.

create or replace function public.save_inspection_draft(
  p_property_id        uuid,
  p_template_id        uuid,
  p_allow_substitution boolean,
  p_fields             jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_template public.inspection_template%rowtype;
  v_draft    uuid;
  v_count    integer;
begin
  perform app.require_inspection_admin(p_property_id);
  v_template := app.inspection_template_of(p_property_id, p_template_id);

  if p_fields is null or jsonb_typeof(p_fields) <> 'array' then
    raise exception 'A form''s questions must be sent as a list.' using errcode = '23514';
  end if;

  if exists (
       select 1
         from jsonb_array_elements(p_fields) with ordinality as f(field, n)
         cross join lateral jsonb_array_elements(
           case when jsonb_typeof(f.field -> 'options') = 'array' then f.field -> 'options' else '[]'::jsonb end
         ) as o(opt)
        group by f.n, trim(coalesce(o.opt ->> 'value', ''))
       having count(*) > 1 or trim(coalesce(o.opt ->> 'value', '')) = ''
     ) then
    raise exception 'Each option needs a value of its own — a blank or repeated value cannot be told apart from another.'
      using errcode = '23514';
  end if;

  select id into v_draft
    from public.inspection_template_version
   where template_id = v_template.id and status = 'DRAFT'
   for update;

  if v_draft is null then
    insert into public.inspection_template_version
      (property_id, template_id, version_no, allow_substitution, created_by)
    values (
      p_property_id,
      v_template.id,
      coalesce((select max(version_no) from public.inspection_template_version
                 where template_id = v_template.id), 0) + 1,
      coalesce(p_allow_substitution, false),
      (select auth.uid())
    )
    returning id into v_draft;
  else
    update public.inspection_template_version
       set allow_substitution = coalesce(p_allow_substitution, false)
     where id = v_draft;

    get diagnostics v_count = row_count;
    if v_count <> 1 then
      raise exception 'The draft could not be saved. Nothing was changed.' using errcode = '55000';
    end if;
  end if;

  delete from public.inspection_field where version_id = v_draft;

  insert into public.inspection_field (
    property_id, version_id, sequence, field_type, label, help,
    is_visible, mandatory_mode, blocking_mode,
    min_value, max_value, target_value, options, binds_to
  )
  select
    p_property_id,
    v_draft,
    (f ->> 'sequence')::integer,
    (f ->> 'field_type')::public.inspection_field_type,
    f -> 'label',
    nullif(trim(f ->> 'help'), ''),
    coalesce((f ->> 'is_visible')::boolean, true),
    coalesce((f ->> 'mandatory_mode')::public.inspection_mandatory_mode, 'NEVER'),
    coalesce((f ->> 'blocking_mode')::public.enforcement_mode, 'RECORD_ONLY'),
    (f ->> 'min_value')::numeric,
    (f ->> 'max_value')::numeric,
    (f ->> 'target_value')::numeric,
    case when jsonb_typeof(f -> 'options') = 'array' then f -> 'options' end,
    (f ->> 'binds_to')::public.inspection_binding
  from jsonb_array_elements(p_fields) as f;

  return v_draft;
end;
$$;

-- ---------------------------------------------------------------------------
-- Discard the draft
-- ---------------------------------------------------------------------------

create or replace function public.discard_inspection_draft(p_property_id uuid, p_template_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_template public.inspection_template%rowtype;
  v_count    integer;
begin
  perform app.require_inspection_admin(p_property_id);
  v_template := app.inspection_template_of(p_property_id, p_template_id);

  delete from public.inspection_template_version
   where template_id = v_template.id and status = 'DRAFT';

  get diagnostics v_count = row_count;
  if v_count = 0 then
    raise exception 'There is no draft of this form to discard.' using errcode = '55000';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Publish
-- ---------------------------------------------------------------------------
--
-- The draft becomes the published version; the previous published version is superseded
-- and keeps every field it had, so an inspection taken under it still says what it asked.
-- A draft with no questions is refused: an item's empty form would otherwise be the
-- "most specific" form and hide its category's real one, asking nothing in its place.

create or replace function public.publish_inspection_version(
  p_property_id uuid,
  p_template_id uuid,
  p_note        text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_template public.inspection_template%rowtype;
  v_draft    uuid;
  v_count    integer;
begin
  perform app.require_inspection_admin(p_property_id);
  v_template := app.inspection_template_of(p_property_id, p_template_id);

  if length(trim(coalesce(p_note, ''))) = 0 then
    raise exception 'Say what changed — every publish is logged with its reason.' using errcode = '23514';
  end if;

  select id into v_draft
    from public.inspection_template_version
   where template_id = v_template.id and status = 'DRAFT'
   for update;

  if v_draft is null then
    raise exception 'There is no draft of this form to publish. Edit it first.' using errcode = '55000';
  end if;

  if not exists (select 1 from public.inspection_field where version_id = v_draft) then
    raise exception 'A form needs at least one question before it can be published.' using errcode = '23514';
  end if;

  update public.inspection_template_version
     set status = 'SUPERSEDED'
   where template_id = v_template.id and status = 'PUBLISHED';

  update public.inspection_template_version
     set status = 'PUBLISHED', published_at = now(), published_by = (select auth.uid())
   where id = v_draft and status = 'DRAFT';

  get diagnostics v_count = row_count;
  if v_count <> 1 then
    raise exception 'The form could not be published. Nothing was changed.' using errcode = '55000';
  end if;

  insert into public.inspection_template_event
    (property_id, template_id, version_id, event, note, actor, actor_name)
  values
    (p_property_id, v_template.id, v_draft, 'PUBLISHED', trim(p_note), (select auth.uid()), app.current_actor_name());

  return v_draft;
end;
$$;

-- ---------------------------------------------------------------------------
-- Switch on or off
-- ---------------------------------------------------------------------------
--
-- One live form per scope (design call C8): switching one on switches off whichever other
-- form held that scope, and logs it against that form as replaced — so the property can
-- see why its old form stopped asking. Switching a form on or off that is already in that
-- state changes nothing and logs nothing.

create or replace function public.set_inspection_template_active(
  p_property_id uuid,
  p_template_id uuid,
  p_active      boolean,
  p_note        text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_template public.inspection_template%rowtype;
  v_other    record;
  v_count    integer;
begin
  perform app.require_inspection_admin(p_property_id);
  v_template := app.inspection_template_of(p_property_id, p_template_id);

  if p_active is null then
    raise exception 'Say whether the form is to be on or off.' using errcode = '23514';
  end if;

  if not p_active then
    if length(trim(coalesce(p_note, ''))) = 0 then
      raise exception 'Say why this form is being switched off — it is logged.' using errcode = '23514';
    end if;

    if not v_template.is_active then
      return;
    end if;

    update public.inspection_template set is_active = false where id = v_template.id and is_active;
    get diagnostics v_count = row_count;
    if v_count <> 1 then
      raise exception 'The form could not be switched off. Nothing was changed.' using errcode = '55000';
    end if;

    insert into public.inspection_template_event
      (property_id, template_id, event, note, actor, actor_name)
    values
      (p_property_id, v_template.id, 'SWITCHED_OFF', trim(p_note), (select auth.uid()), app.current_actor_name());
    return;
  end if;

  if not exists (
       select 1 from public.inspection_template_version
        where template_id = v_template.id and status = 'PUBLISHED') then
    raise exception 'Publish this form before switching it on — a form with nothing published asks nothing.'
      using errcode = '55000';
  end if;

  if v_template.is_active then
    return;
  end if;

  for v_other in
    select t.id
      from public.inspection_template t
     where t.property_id = p_property_id
       and t.id <> v_template.id
       and t.is_active
       and t.scope_type = v_template.scope_type
       and t.scope_category_id is not distinct from v_template.scope_category_id
       and t.scope_item_id is not distinct from v_template.scope_item_id
     for update
  loop
    update public.inspection_template set is_active = false where id = v_other.id;

    insert into public.inspection_template_event
      (property_id, template_id, event, note, actor, actor_name)
    values
      (p_property_id, v_other.id, 'SWITCHED_OFF', 'Replaced by ' || v_template.name,
       (select auth.uid()), app.current_actor_name());
  end loop;

  update public.inspection_template set is_active = true where id = v_template.id and not is_active;
  get diagnostics v_count = row_count;
  if v_count <> 1 then
    raise exception 'The form could not be switched on. Nothing was changed.' using errcode = '55000';
  end if;

  insert into public.inspection_template_event
    (property_id, template_id, event, note, actor, actor_name)
  values
    (p_property_id, v_template.id, 'SWITCHED_ON', nullif(trim(p_note), ''), (select auth.uid()), app.current_actor_name());
end;
$$;

-- ---------------------------------------------------------------------------
-- Clone
-- ---------------------------------------------------------------------------
--
-- A new form, off, whose first draft copies the source's published questions — or its
-- draft, if it has never been published. How a property gets "a different form for river
-- fish" without retyping the one it has (PRD section 4 Gate 3a: clone-and-edit).

create or replace function public.clone_inspection_template(
  p_property_id        uuid,
  p_source_template_id uuid,
  p_name               text,
  p_scope_type         public.inspection_scope,
  p_scope_category_id  uuid,
  p_scope_item_id      uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source  public.inspection_template%rowtype;
  v_from    public.inspection_template_version%rowtype;
  v_id      uuid;
  v_version uuid;
begin
  perform app.require_inspection_admin(p_property_id);
  v_source := app.inspection_template_of(p_property_id, p_source_template_id);
  perform app.check_inspection_scope_ids(p_property_id, p_scope_category_id, p_scope_item_id);

  select * into v_from
    from public.inspection_template_version
   where template_id = v_source.id and status in ('PUBLISHED', 'DRAFT')
   order by (status = 'PUBLISHED') desc
   limit 1;

  if not found then
    raise exception 'That form has nothing to copy.' using errcode = '55000';
  end if;

  insert into public.inspection_template
    (property_id, name, scope_type, scope_category_id, scope_item_id, created_by)
  values
    (p_property_id, trim(p_name), p_scope_type, p_scope_category_id, p_scope_item_id, (select auth.uid()))
  returning id into v_id;

  insert into public.inspection_template_version
    (property_id, template_id, version_no, allow_substitution, created_by)
  values
    (p_property_id, v_id, 1, v_from.allow_substitution, (select auth.uid()))
  returning id into v_version;

  insert into public.inspection_field (
    property_id, version_id, sequence, field_type, label, help,
    is_visible, mandatory_mode, blocking_mode,
    min_value, max_value, target_value, options, binds_to, condition_expr
  )
  select
    property_id, v_version, sequence, field_type, label, help,
    is_visible, mandatory_mode, blocking_mode,
    min_value, max_value, target_value, options, binds_to, condition_expr
  from public.inspection_field
  where version_id = v_from.id;

  return v_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------

revoke all on function public.create_inspection_template(uuid, text, public.inspection_scope, uuid, uuid) from public, anon;
revoke all on function public.save_inspection_draft(uuid, uuid, boolean, jsonb) from public, anon;
revoke all on function public.discard_inspection_draft(uuid, uuid) from public, anon;
revoke all on function public.publish_inspection_version(uuid, uuid, text) from public, anon;
revoke all on function public.set_inspection_template_active(uuid, uuid, boolean, text) from public, anon;
revoke all on function public.clone_inspection_template(uuid, uuid, text, public.inspection_scope, uuid, uuid) from public, anon;

grant execute on function public.create_inspection_template(uuid, text, public.inspection_scope, uuid, uuid) to authenticated;
grant execute on function public.save_inspection_draft(uuid, uuid, boolean, jsonb) to authenticated;
grant execute on function public.discard_inspection_draft(uuid, uuid) to authenticated;
grant execute on function public.publish_inspection_version(uuid, uuid, text) to authenticated;
grant execute on function public.set_inspection_template_active(uuid, uuid, boolean, text) to authenticated;
grant execute on function public.clone_inspection_template(uuid, uuid, text, public.inspection_scope, uuid, uuid) to authenticated;

comment on function public.publish_inspection_version(uuid, uuid, text) is
  'Publishes a form''s draft with a required note, superseding the previous version without altering it (criterion 23). OWNER, ADMIN or FSO, in the RECEIVING module.';
comment on function public.set_inspection_template_active(uuid, uuid, boolean, text) is
  'Switches a form on (replacing any other on the same scope, logged) or off (with a required note).';

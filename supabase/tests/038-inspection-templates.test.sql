-- Inspection forms as data — PRD section 4 Gate 3a; design doc 2026-12-03.
--
-- What these prove is mostly what a form may NOT become: a Block switch that can never
-- fire, a published version that quietly changes after inspections were taken under it
-- (criterion 23), a form borrowed across a tenant boundary, and a resolution that spins
-- forever on a category loop the schema does not forbid.
--
-- Rows are written directly as the superuser here, because the functions that write
-- them in the product arrive with their own test (040). The guards under test are
-- triggers and constraints, which bind the superuser exactly as they bind everyone.

begin;
select plan(27);

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, created_at, updated_at)
values
  ('00000000-0000-0000-0000-0000000038a1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'a1@insp.test', '', now(), now()),
  ('00000000-0000-0000-0000-0000000038b1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'b1@insp.test', '', now(), now()),
  -- Publishes a form and is then deleted: the right-to-erasure case.
  ('00000000-0000-0000-0000-0000000038c1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'gone@insp.test', '', now(), now());

select system.provision_property('a1@insp.test', 'Group IA', 'IA', 'Insp A');
select system.provision_property('b1@insp.test', 'Group IB', 'IB', 'Insp B');

-- Poultry sits under Meat, so a chicken's form can come from either level.
insert into public.item_category (property_id, code, name, parent_id)
select p.id, 'POULTRY', 'Poultry', c.id
  from public.property p
  join public.item_category c on c.property_id = p.id and c.code = 'MEAT'
 where p.code = 'IA';

insert into public.item (property_id, code, name, category_id, base_uom_id, is_cold_chain, temp_min_c, temp_max_c)
select p.id, 'CHK', 'Chicken', c.id, u.id, true, 0, 4
  from public.property p
  join public.item_category c on c.property_id = p.id and c.code = 'POULTRY'
  join public.uom u on u.property_id = p.id and u.code = 'KG'
 where p.code = 'IA';

insert into public.item (property_id, code, name, category_id, base_uom_id)
select p.id, 'RICE', 'Joha rice', c.id, u.id
  from public.property p
  join public.item_category c on c.property_id = p.id and c.code = 'PROVISIONS'
  join public.uom u on u.property_id = p.id and u.code = 'KG'
 where p.code = 'IA';

create temporary table ids as
select
  (select id from public.property where code = 'IA') as ia,
  (select c.id from public.item_category c join public.property p on p.id = c.property_id
     where p.code = 'IA' and c.code = 'MEAT')      as meat,
  (select c.id from public.item_category c join public.property p on p.id = c.property_id
     where p.code = 'IA' and c.code = 'POULTRY')   as poultry,
  (select c.id from public.item_category c join public.property p on p.id = c.property_id
     where p.code = 'IB' and c.code = 'MEAT')      as ib_meat,
  (select i.id from public.item i join public.property p on p.id = i.property_id
     where p.code = 'IA' and i.code = 'CHK')       as chk,
  (select i.id from public.item i join public.property p on p.id = i.property_id
     where p.code = 'IA' and i.code = 'RICE')      as rice;

-- Five forms. T_SPARE is the one the guard tests mutate, so the resolution tests below
-- run against forms nobody has touched.
insert into public.inspection_template (property_id, name, scope_type, scope_category_id, scope_item_id, is_active)
-- Everything is typed. A plain INSERT ... SELECT leaves a literal untyped until it meets
-- the column, but a UNION resolves each column first — untyped nulls and quoted enum
-- values both become text there, and text fits neither a uuid nor an enum column.
select ia, 'T_GLOBAL',        'GLOBAL'::public.inspection_scope,   null::uuid, null::uuid, true  from ids union all
select ia, 'T_MEAT',          'CATEGORY'::public.inspection_scope, meat,       null::uuid, false from ids union all
select ia, 'T_ITEM',          'ITEM'::public.inspection_scope,     null::uuid, chk,        false from ids union all
select ia, 'T_POULTRY_DRAFT', 'CATEGORY'::public.inspection_scope, poultry,    null::uuid, false from ids union all
select ia, 'T_SPARE',         'GLOBAL'::public.inspection_scope,   null::uuid, null::uuid, false from ids;

insert into public.inspection_template_version (property_id, template_id, version_no)
select property_id, id, 1 from public.inspection_template;

insert into public.inspection_field (property_id, version_id, sequence, field_type, label)
select property_id, id, 1, 'CHECK', '{"en": "Packaging intact"}'::jsonb
  from public.inspection_template_version;

update public.inspection_template_version v
   set status = 'PUBLISHED', published_at = now(),
       published_by = case when t.name = 'T_MEAT' then '00000000-0000-0000-0000-0000000038c1'::uuid end
  from public.inspection_template t
 where t.id = v.template_id and t.name <> 'T_POULTRY_DRAFT';

insert into public.inspection_template_event (property_id, template_id, version_id, event, note, actor, actor_name)
select t.property_id, t.id, v.id, 'PUBLISHED', 'First version', '00000000-0000-0000-0000-0000000038c1', 'Gone'
  from public.inspection_template t
  join public.inspection_template_version v on v.template_id = t.id
 where t.name = 'T_MEAT';

create temporary table ctx as
select ids.*,
  (select v.id from public.inspection_template_version v join public.inspection_template t on t.id = v.template_id
     where t.name = 'T_GLOBAL')        as v_global,
  (select v.id from public.inspection_template_version v join public.inspection_template t on t.id = v.template_id
     where t.name = 'T_MEAT')          as v_meat,
  (select v.id from public.inspection_template_version v join public.inspection_template t on t.id = v.template_id
     where t.name = 'T_ITEM')          as v_item,
  (select v.id from public.inspection_template_version v join public.inspection_template t on t.id = v.template_id
     where t.name = 'T_POULTRY_DRAFT') as v_poultry,
  (select v.id from public.inspection_template_version v join public.inspection_template t on t.id = v.template_id
     where t.name = 'T_SPARE')         as v_spare,
  (select id from public.inspection_template where name = 'T_POULTRY_DRAFT') as t_poultry,
  (select id from public.inspection_template where name = 'T_SPARE')         as t_spare,
  (select f.id from public.inspection_field f join public.inspection_template_version v on v.id = f.version_id
     join public.inspection_template t on t.id = v.template_id where t.name = 'T_SPARE') as f_spare,
  (select id from public.inspection_template_event limit 1) as ev
from ids;

grant select on ctx to authenticated;

-- ---------------------------------------------------------------------------
-- A field cannot be configured into something meaningless
-- ---------------------------------------------------------------------------

select throws_ok(
  $q$ insert into public.inspection_field (property_id, version_id, sequence, field_type, label, blocking_mode)
      select ia, v_poultry, 2, 'TEXT', '{"en": "Remarks"}'::jsonb, 'BLOCK' from ctx $q$,
  '23514', null,
  'a Block on a field that cannot fail is refused — it would be a switch that does nothing'
);

select throws_ok(
  $q$ insert into public.inspection_field (property_id, version_id, sequence, field_type, label, mandatory_mode)
      select ia, v_poultry, 3, 'CHECK', '{"en": "Vet mark present"}'::jsonb, 'CONDITIONAL' from ctx $q$,
  '23514', null,
  'conditional logic is refused until P2'
);

select throws_ok(
  $q$ insert into public.inspection_field (property_id, version_id, sequence, field_type, label, binds_to)
      select ia, v_poultry, 4, 'TEXT', '{"en": "Temperature"}'::jsonb, 'PROBE_TEMP' from ctx $q$,
  '23514', null,
  'the probe reading binds only to a number field'
);

select throws_ok(
  $q$ insert into public.inspection_field (property_id, version_id, sequence, field_type, label, options)
      select ia, v_poultry, 5, 'SINGLE_SELECT', '{"en": "Grade"}'::jsonb,
             '[{"value": "C", "label": {"en": "Grade C"}, "passes": false}]'::jsonb from ctx $q$,
  '23514', null,
  'a select with no passing option is refused — every delivery would fail it'
);

select throws_ok(
  $q$ insert into public.inspection_field (property_id, version_id, sequence, field_type, label)
      select ia, v_poultry, 6, 'CHECK', '{"en": "  ", "hi": "पैकिंग"}'::jsonb from ctx $q$,
  '23514', null,
  'a field with no English label is refused'
);

select lives_ok(
  $q$ insert into public.inspection_field
        (property_id, version_id, sequence, field_type, label, min_value, max_value, blocking_mode)
      select ia, v_poultry, 2, 'NUMBER', '{"en": "Core temperature"}'::jsonb, 0, 4, 'WARN' from ctx $q$,
  'a bounded number field with a Warn goes into a draft'
);

-- ---------------------------------------------------------------------------
-- A published version is fixed (criterion 23)
-- ---------------------------------------------------------------------------

select throws_ok(
  $q$ update public.inspection_field set label = '{"en": "Changed"}'::jsonb
       where id = (select f_spare from ctx) $q$,
  '55000', null,
  'a published field cannot be edited'
);

select throws_ok(
  $q$ insert into public.inspection_field (property_id, version_id, sequence, field_type, label)
      select ia, v_spare, 2, 'CHECK', '{"en": "Seal intact"}'::jsonb from ctx $q$,
  '55000', null,
  'a published version cannot gain a field'
);

select throws_ok(
  $q$ delete from public.inspection_template_version where id = (select v_spare from ctx) $q$,
  '55000', null,
  'a published version cannot be deleted'
);

select lives_ok(
  $q$ update public.inspection_template_version set status = 'SUPERSEDED'
       where id = (select v_spare from ctx) $q$,
  'a published version can be superseded, and nothing else about it changes'
);

select throws_ok(
  $q$ update public.inspection_template_version set published_at = now() - interval '1 day'
       where id = (select v_spare from ctx) $q$,
  '55000', null,
  'a superseded version cannot be rewritten either'
);

select throws_ok(
  $q$ insert into public.inspection_template_version (property_id, template_id, version_no)
      select ia, t_poultry, 2 from ctx $q$,
  '23505', null,
  'a form has at most one draft'
);

select throws_ok(
  $q$ update public.inspection_template set is_active = true where id = (select t_spare from ctx) $q$,
  '23505', null,
  'a property has at most one active form per scope'
);

select throws_ok(
  $q$ insert into public.inspection_template (property_id, name, scope_type, scope_category_id)
      select ia, 'Borrowed', 'CATEGORY', ib_meat from ctx $q$,
  '23503', null,
  'a form cannot be scoped to another property''s category'
);

select throws_ok(
  $q$ insert into public.inspection_template (property_id, name, scope_type, scope_category_id, scope_item_id)
      select ia, 'Both', 'CATEGORY', meat, chk from ctx $q$,
  '23514', null,
  'a category form cannot also name an item'
);

select throws_ok(
  $q$ update public.inspection_template_event set note = 'Rewritten' where id = (select ev from ctx) $q$,
  '55000', null,
  'the publish log is append-only'
);

-- ---------------------------------------------------------------------------
-- Who can see them
-- ---------------------------------------------------------------------------

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038a1","role":"authenticated"}';

select is(
  (select count(*)::int from public.inspection_template),
  5,
  'a member of the property reads its forms'
);

select throws_ok(
  $q$ insert into public.inspection_template (property_id, name, scope_type)
      select ia, 'Direct', 'GLOBAL' from ctx $q$,
  '42501', null,
  'and cannot write one directly — the admin functions are the only way in'
);

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000038b1","role":"authenticated"}';

select is(
  (select count(*)::int from public.inspection_template),
  0,
  'another property''s forms are invisible'
);

reset role;

-- ---------------------------------------------------------------------------
-- Which form applies
-- ---------------------------------------------------------------------------

select is(
  app.resolve_inspection_version((select ia from ctx), (select chk from ctx)),
  (select v_global from ctx),
  'with only the property-wide form on, a chicken gets it'
);

update public.inspection_template set is_active = true where name = 'T_MEAT';

select is(
  app.resolve_inspection_version((select ia from ctx), (select chk from ctx)),
  (select v_meat from ctx),
  'the parent category''s form applies to a poultry item'
);

update public.inspection_template set is_active = true where name = 'T_ITEM';

select is(
  app.resolve_inspection_version((select ia from ctx), (select chk from ctx)),
  (select v_item from ctx),
  'the item''s own form beats every category'
);

select is(
  app.resolve_inspection_version((select ia from ctx), (select rice from ctx)),
  (select v_global from ctx),
  'an item outside the meat tree still gets the property-wide form'
);

update public.inspection_template set is_active = true where name = 'T_POULTRY_DRAFT';
update public.inspection_template set is_active = false where name = 'T_ITEM';

select is(
  app.resolve_inspection_version((select ia from ctx), (select chk from ctx)),
  (select v_meat from ctx),
  'an active form with no published version is skipped, not applied as an empty form'
);

update public.inspection_template set is_active = false where name = 'T_MEAT';
set local statement_timeout = '2s';
update public.item_category set parent_id = (select poultry from ctx) where id = (select meat from ctx);

select is(
  app.resolve_inspection_version((select ia from ctx), (select chk from ctx)),
  (select v_global from ctx),
  'a category loop ends at the property-wide form instead of hanging'
);

set local statement_timeout = 0;

-- ---------------------------------------------------------------------------
-- Erasure
-- ---------------------------------------------------------------------------
--
-- Deleting a login sets its id to null on what it published. That is an UPDATE, and the
-- lock on a published version must let exactly that one through — otherwise nobody who
-- ever published a form could be erased (ADR 0012), and the refusal would name this
-- table rather than the user being deleted.

select lives_ok(
  $q$ delete from auth.users where id = '00000000-0000-0000-0000-0000000038c1' $q$,
  'a login that published a form can still be deleted'
);

select is(
  (select published_by from public.inspection_template_version where id = (select v_meat from ctx)),
  null,
  'and the version it published keeps everything but the id'
);

select finish();
rollback;

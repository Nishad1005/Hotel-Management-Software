-- Building, publishing and switching inspection forms — the admin functions.
--
-- Owner decision D1 (2026-12-03): a field may Block from day one, and every change is
-- logged with who, when and why. What these prove is the "who" and the "why": only an
-- administrator or the food safety officer builds forms, a publish and a switch-off each
-- need a reason, the log keeps it, and editing a live form never alters the version that
-- inspections were taken under (criterion 23).
--
-- Every call runs as `authenticated` with a real user's claims, because a superuser holds
-- every grant and would prove nothing about who may do this.

begin;
select plan(30);

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, created_at, updated_at)
values
  ('00000000-0000-0000-0000-0000000040a1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'ad@itadm.test',  '', now(), now()),
  ('00000000-0000-0000-0000-0000000040f1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'fso@itadm.test', '', now(), now()),
  ('00000000-0000-0000-0000-0000000040c1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sk@itadm.test',  '', now(), now()),
  ('00000000-0000-0000-0000-0000000040d1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'gm@itadm.test',  '', now(), now()),
  ('00000000-0000-0000-0000-0000000040b1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'adb@itadm.test', '', now(), now());

select system.provision_property('ad@itadm.test',  'Group TA', 'TA', 'Template A');
select system.provision_property('adb@itadm.test', 'Group TB', 'TB', 'Template B');
select system.grant_property_role('fso@itadm.test', 'TA', 'FSO');
select system.grant_property_role('sk@itadm.test',  'TA', 'STOREKEEPER');
select system.grant_property_role('gm@itadm.test',  'TA', 'GM');

insert into public.item_category (property_id, code, name, parent_id)
select p.id, 'POULTRY', 'Poultry', c.id
  from public.property p
  join public.item_category c on c.property_id = p.id and c.code = 'MEAT'
 where p.code = 'TA';

create temporary table ctx as
select
  (select id from public.property where code = 'TA') as ta,
  (select id from public.property where code = 'TB') as tb,
  (select c.id from public.item_category c join public.property p on p.id = c.property_id
     where p.code = 'TA' and c.code = 'POULTRY') as poultry,
  (select c.id from public.item_category c join public.property p on p.id = c.property_id
     where p.code = 'TB' and c.code = 'MEAT')    as tb_meat;

grant select on ctx to authenticated;

set local role authenticated;

-- ---------------------------------------------------------------------------
-- Who may build a form
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000040f1","role":"authenticated"}';

select ok(
  public.create_inspection_template((select ta from ctx), 'Meat check', 'GLOBAL', null, null) is not null,
  'the food safety officer creates a form'
);

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000040c1","role":"authenticated"}';

select throws_ok(
  $q$ select public.create_inspection_template((select ta from ctx), 'Mine', 'GLOBAL', null, null) $q$,
  '42501', null,
  'the storekeeper cannot — the person being checked does not write the check'
);

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000040d1","role":"authenticated"}';

select throws_ok(
  $q$ select public.create_inspection_template((select ta from ctx), 'Mine', 'GLOBAL', null, null) $q$,
  '42501', null,
  'nor can the GM, who holds enforcement but not the forms'
);

-- ---------------------------------------------------------------------------
-- Drafting and publishing, with a reason
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000040f1","role":"authenticated"}';

select lives_ok(
  $q$ select public.save_inspection_draft(
        (select ta from ctx),
        (select id from public.inspection_template where name = 'Meat check'),
        false,
        '[{"sequence": 1, "field_type": "CHECK", "label": {"en": "Packaging intact"},
           "mandatory_mode": "ALWAYS", "blocking_mode": "BLOCK"},
          {"sequence": 2, "field_type": "NUMBER", "label": {"en": "Core temperature"},
           "min_value": 0, "max_value": 4, "blocking_mode": "WARN"}]'::jsonb) $q$,
  'a draft with a blocking check and a warning temperature is saved'
);

select throws_ok(
  $q$ select public.save_inspection_draft(
        (select ta from ctx),
        (select id from public.inspection_template where name = 'Meat check'),
        false,
        '[{"sequence": 1, "field_type": "SINGLE_SELECT", "label": {"en": "Grade"},
           "options": [{"value": "A", "label": {"en": "Grade A"}, "passes": true},
                       {"value": "A", "label": {"en": "Also A"},  "passes": false}]}]'::jsonb) $q$,
  '23514', null,
  'two options sharing a value are refused — an answer could not say which was meant'
);

select throws_ok(
  $q$ select public.publish_inspection_version(
        (select ta from ctx), (select id from public.inspection_template where name = 'Meat check'), '  ') $q$,
  '23514', null,
  'publishing without saying why is refused'
);

select lives_ok(
  $q$ select public.publish_inspection_version(
        (select ta from ctx), (select id from public.inspection_template where name = 'Meat check'), 'First version') $q$,
  'publishing with a reason succeeds'
);

select is(
  (select v.status::text || '/' || v.published_by::text
     from public.inspection_template_version v
     join public.inspection_template t on t.id = v.template_id
    where t.name = 'Meat check' and v.version_no = 1),
  'PUBLISHED/00000000-0000-0000-0000-0000000040f1',
  'version 1 is published, stamped with who published it'
);

select is(
  (select count(*)::int
     from public.inspection_template_event e
     join public.inspection_template t on t.id = e.template_id
    where t.name = 'Meat check' and e.event = 'PUBLISHED' and e.note = 'First version'),
  1,
  'and the log carries the reason'
);

select lives_ok(
  $q$ select public.set_inspection_template_active(
        (select ta from ctx), (select id from public.inspection_template where name = 'Meat check'), true, null) $q$,
  'switching a published form on needs no reason — nothing is being removed'
);

-- ---------------------------------------------------------------------------
-- Editing a live form never alters the published version (criterion 23)
-- ---------------------------------------------------------------------------

select public.save_inspection_draft(
  (select ta from ctx),
  (select id from public.inspection_template where name = 'Meat check'),
  false,
  '[{"sequence": 1, "field_type": "CHECK", "label": {"en": "Packaging intact"}, "blocking_mode": "BLOCK"},
    {"sequence": 2, "field_type": "NUMBER", "label": {"en": "Core temperature"}, "min_value": 0, "max_value": 4},
    {"sequence": 3, "field_type": "NUMBER", "label": {"en": "Drip loss %"}, "max_value": 5}]'::jsonb
);

select is(
  (select v.version_no
     from public.inspection_template_version v
     join public.inspection_template t on t.id = v.template_id
    where t.name = 'Meat check' and v.status = 'DRAFT'),
  2,
  'editing a published form opens version 2 as a draft'
);

select is(
  (select count(*)::int
     from public.inspection_field f
     join public.inspection_template_version v on v.id = f.version_id
     join public.inspection_template t on t.id = v.template_id
    where t.name = 'Meat check' and v.version_no = 1),
  2,
  'and version 1 still has exactly the two fields it was published with'
);

select lives_ok(
  $q$ select public.publish_inspection_version(
        (select ta from ctx), (select id from public.inspection_template where name = 'Meat check'), 'Added drip loss') $q$,
  'version 2 is published'
);

select is(
  (select v.status::text
     from public.inspection_template_version v
     join public.inspection_template t on t.id = v.template_id
    where t.name = 'Meat check' and v.version_no = 1),
  'SUPERSEDED',
  'and version 1 is superseded, not overwritten'
);

-- ---------------------------------------------------------------------------
-- Switching, with the reason kept
-- ---------------------------------------------------------------------------

select throws_ok(
  $q$ select public.set_inspection_template_active(
        (select ta from ctx), (select id from public.inspection_template where name = 'Meat check'), false, '') $q$,
  '23514', null,
  'switching a form off without saying why is refused'
);

select public.create_inspection_template((select ta from ctx), 'Meat check v2', 'GLOBAL', null, null);
select public.save_inspection_draft(
  (select ta from ctx),
  (select id from public.inspection_template where name = 'Meat check v2'),
  false,
  '[{"sequence": 1, "field_type": "CHECK", "label": {"en": "Seal intact"}}]'::jsonb
);
select public.publish_inspection_version(
  (select ta from ctx), (select id from public.inspection_template where name = 'Meat check v2'), 'Replacement');

select lives_ok(
  $q$ select public.set_inspection_template_active(
        (select ta from ctx), (select id from public.inspection_template where name = 'Meat check v2'), true, null) $q$,
  'a second property-wide form is switched on'
);

select is(
  (select is_active from public.inspection_template where name = 'Meat check'),
  false,
  'which switches the first one off — one live form per scope'
);

select is(
  (select count(*)::int
     from public.inspection_template_event e
     join public.inspection_template t on t.id = e.template_id
    where t.name = 'Meat check' and e.event = 'SWITCHED_OFF' and e.note like 'Replaced by%'),
  1,
  'and the log says it was replaced, and by what'
);

select public.create_inspection_template((select ta from ctx), 'Unpublished', 'GLOBAL', null, null);

select throws_ok(
  $q$ select public.set_inspection_template_active(
        (select ta from ctx), (select id from public.inspection_template where name = 'Unpublished'), true, null) $q$,
  '55000', null,
  'a form with nothing published cannot be switched on — it would ask nothing'
);

select throws_ok(
  $q$ select public.publish_inspection_version(
        (select ta from ctx), (select id from public.inspection_template where name = 'Unpublished'), 'Empty') $q$,
  '23514', null,
  'a form with no questions cannot be published — it would hide the category form beneath it'
);

select throws_ok(
  $q$ select public.publish_inspection_version(
        (select ta from ctx), (select id from public.inspection_template where name = 'Meat check'), 'Again') $q$,
  '55000', null,
  'publishing when there is no draft is refused rather than quietly doing nothing'
);

-- ---------------------------------------------------------------------------
-- Discarding and cloning
-- ---------------------------------------------------------------------------

select public.save_inspection_draft(
  (select ta from ctx),
  (select id from public.inspection_template where name = 'Meat check'),
  false,
  '[{"sequence": 1, "field_type": "CHECK", "label": {"en": "Abandoned idea"}}]'::jsonb
);

select lives_ok(
  $q$ select public.discard_inspection_draft(
        (select ta from ctx), (select id from public.inspection_template where name = 'Meat check')) $q$,
  'a draft can be discarded'
);

select is(
  (select count(*)::int
     from public.inspection_template_version v
     join public.inspection_template t on t.id = v.template_id
    where t.name = 'Meat check' and v.status = 'DRAFT'),
  0,
  'and is gone'
);

select throws_ok(
  $q$ select public.discard_inspection_draft(
        (select ta from ctx), (select id from public.inspection_template where name = 'Meat check')) $q$,
  '55000', null,
  'discarding when there is no draft is refused rather than quietly doing nothing'
);

select ok(
  public.clone_inspection_template(
    (select ta from ctx),
    (select id from public.inspection_template where name = 'Meat check'),
    'Meat check (poultry)', 'CATEGORY', (select poultry from ctx), null) is not null,
  'a form is cloned to a narrower scope'
);

select is(
  (select count(*)::int
     from public.inspection_field f
     join public.inspection_template_version v on v.id = f.version_id
     join public.inspection_template t on t.id = v.template_id
    where t.name = 'Meat check (poultry)' and v.version_no = 1 and v.status = 'DRAFT'),
  3,
  'the clone is a draft with the source''s published questions'
);

select is(
  (select is_active from public.inspection_template where name = 'Meat check (poultry)'),
  false,
  'and is off until someone publishes and switches it on'
);

-- ---------------------------------------------------------------------------
-- The tenant boundary, and the module
-- ---------------------------------------------------------------------------

reset role;
create temporary table made as
select id from public.inspection_template where name = 'Meat check';
grant select on made to authenticated;
set local role authenticated;

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000040b1","role":"authenticated"}';

select throws_ok(
  $q$ select public.publish_inspection_version((select tb from ctx), (select id from made), 'Mine now') $q$,
  '42501', null,
  'another property''s administrator cannot publish this one''s form, even holding its id'
);

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000040a1","role":"authenticated"}';

select throws_ok(
  $q$ select public.create_inspection_template((select ta from ctx), 'Borrowed', 'CATEGORY', (select tb_meat from ctx), null) $q$,
  '42501', null,
  'a form cannot be scoped to another property''s category'
);

reset role;
insert into public.property_module (property_id, module_key, enabled, note)
select ta, 'RECEIVING', false, 'test: switched off' from ctx;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000040a1","role":"authenticated"}';

select throws_ok(
  $q$ select public.create_inspection_template((select ta from ctx), 'No module', 'GLOBAL', null, null) $q$,
  '42501', null,
  'with receiving switched off for the property, nobody builds forms for it — the module is part of the door'
);

select finish();
rollback;

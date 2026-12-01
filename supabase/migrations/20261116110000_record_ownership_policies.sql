-- Record ownership and per-record sharing (part 2 of 2: enforcement).
--
-- RUN ORDER: 20261116100000_record_ownership.sql FIRST (it creates created_by,
-- record_shares and public.can_edit_record), then this file.
--
-- This file replaces the UPDATE and DELETE policies on inspections,
-- maintenance_jobs, work_orders and schedule_tasks, and the write policies on
-- the tables that hang off them, with policies that ask public.can_edit_record.
-- INSERT stays open to every company member (and the inserter becomes the
-- owner); SELECT stays company-wide, so everyone can still VIEW everything.
--
-- WHAT CHANGES FOR USERS
--   * You can change a record only if you created it, you are an admin, it was
--     shared with you, it is a work order / schedule task assigned to you, or it
--     is a legacy record with no owner (every existing record, until an admin
--     sets an owner: nothing that works today stops working on day one).
--   * Supervisors and dispatchers are no longer able to edit other people's
--     records just because of their role. Give them access per record (Share
--     access) or make them admins.
--   * Deleting: inspections still need admin or dispatcher AND edit access;
--     maintenance jobs still need admin, supervisor or dispatcher AND edit
--     access (the old role rule is kept); schedule tasks need edit access.
--   * An edit the app queued offline that is refused now (42501) is marked
--     "Not saved: you no longer have edit access to this record" in the sync
--     centre, and does not block other items.
--
-- Not changed: inventory_movements and other stock ledger policies (anyone
-- allowed to issue stock can still issue it to a job someone else owns), the
-- storage bucket policy (files), project_tasks, form_responses.
--
-- SAFETY NET: after the new policies are created this file looks for any OTHER
-- update / delete / all policy left on the covered tables (for example one
-- added by hand in the dashboard). Permissive policies are OR-ed, so a leftover
-- one would silently defeat the rule. If one exists the whole file stops with a
-- message naming it and NOTHING is changed. Drop it, or if it is intended add
-- it to the expected list below, and run again.
--
-- Idempotent: safe to run more than once.
--
-- ROLLBACK: run the block between the two lines of dashes below (it restores
-- the policies exactly as they were before this file: inspections delete from
-- 20261110100000, the rest from voltcore_complete_schema.sql,
-- 20260823162511_phase2_work_orders.sql and 20261106120000_materials_phase_a.sql).
-- record_shares and created_by can stay; nothing reads them once the old
-- policies are back.
-- ---------------------------------------------------------------------------
-- begin;
-- drop policy if exists inspections_update on public.inspections;
-- create policy inspections_update on public.inspections for update
--   using (public.is_tenant_member(tenant_id)) with check (public.is_tenant_member(tenant_id));
-- drop policy if exists inspections_delete on public.inspections;
-- create policy inspections_delete on public.inspections for delete to authenticated
--   using ((select public.has_tenant_role(tenant_id, array['admin','dispatcher']::public.app_role[])));
-- drop policy if exists maintenance_jobs_update on public.maintenance_jobs;
-- create policy maintenance_jobs_update on public.maintenance_jobs for update
--   using (public.is_tenant_member(tenant_id)) with check (public.is_tenant_member(tenant_id));
-- drop policy if exists maintenance_jobs_delete on public.maintenance_jobs;
-- create policy maintenance_jobs_delete on public.maintenance_jobs for delete
--   using (public.can_manage_tenant_work(tenant_id));
-- drop policy if exists work_orders_update on public.work_orders;
-- create policy work_orders_update on public.work_orders for update to authenticated
--   using ((select public.is_tenant_member(tenant_id)))
--   with check ((select public.is_tenant_member(tenant_id)));
-- drop policy if exists schedule_tasks_member_update on public.schedule_tasks;
-- create policy schedule_tasks_member_update on public.schedule_tasks for update to authenticated
--   using (case when tenant_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
--     then public.is_tenant_member(tenant_id::uuid) else false end)
--   with check (case when tenant_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
--     then public.is_tenant_member(tenant_id::uuid) else false end);
-- drop policy if exists schedule_tasks_member_delete on public.schedule_tasks;
-- create policy schedule_tasks_member_delete on public.schedule_tasks for delete to authenticated
--   using (case when tenant_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
--     then public.is_tenant_member(tenant_id::uuid) else false end);
-- -- children: one FOR ALL policy each (as in voltcore_complete_schema.sql)
-- drop policy if exists nameplate_data_read on public.nameplate_data;
-- drop policy if exists nameplate_data_insert on public.nameplate_data;
-- drop policy if exists nameplate_data_update on public.nameplate_data;
-- drop policy if exists nameplate_data_delete on public.nameplate_data;
-- drop policy if exists nameplate_data_all on public.nameplate_data;
-- create policy nameplate_data_all on public.nameplate_data for all
--   using (public.is_tenant_member(tenant_id)) with check (public.is_tenant_member(tenant_id));
-- drop policy if exists test_intervals_read on public.test_intervals;
-- drop policy if exists test_intervals_insert on public.test_intervals;
-- drop policy if exists test_intervals_update on public.test_intervals;
-- drop policy if exists test_intervals_delete on public.test_intervals;
-- drop policy if exists test_intervals_all on public.test_intervals;
-- create policy test_intervals_all on public.test_intervals for all
--   using (public.is_tenant_member(tenant_id)) with check (public.is_tenant_member(tenant_id));
-- drop policy if exists maintenance_records_read on public.maintenance_records;
-- drop policy if exists maintenance_records_insert on public.maintenance_records;
-- drop policy if exists maintenance_records_update on public.maintenance_records;
-- drop policy if exists maintenance_records_delete on public.maintenance_records;
-- drop policy if exists maintenance_records_all on public.maintenance_records;
-- create policy maintenance_records_all on public.maintenance_records for all
--   using (public.is_tenant_member(tenant_id)) with check (public.is_tenant_member(tenant_id));
-- drop policy if exists maintenance_parts_read on public.maintenance_parts_used;
-- drop policy if exists maintenance_parts_insert on public.maintenance_parts_used;
-- drop policy if exists maintenance_parts_update on public.maintenance_parts_used;
-- drop policy if exists maintenance_parts_delete on public.maintenance_parts_used;
-- drop policy if exists maintenance_parts_all on public.maintenance_parts_used;
-- create policy maintenance_parts_all on public.maintenance_parts_used for all
--   using (public.is_tenant_member(tenant_id)) with check (public.is_tenant_member(tenant_id));
-- drop policy if exists maintenance_attachments_read on public.maintenance_attachments;
-- drop policy if exists maintenance_attachments_insert on public.maintenance_attachments;
-- drop policy if exists maintenance_attachments_update on public.maintenance_attachments;
-- drop policy if exists maintenance_attachments_delete on public.maintenance_attachments;
-- drop policy if exists maintenance_attachments_all on public.maintenance_attachments;
-- create policy maintenance_attachments_all on public.maintenance_attachments for all
--   using (public.is_tenant_member(tenant_id)) with check (public.is_tenant_member(tenant_id));
-- drop policy if exists job_material_lines_insert on public.job_material_lines;
-- create policy job_material_lines_insert on public.job_material_lines for insert to authenticated
--   with check (public.is_tenant_member(tenant_id));
-- drop policy if exists job_material_lines_update on public.job_material_lines;
-- create policy job_material_lines_update on public.job_material_lines for update to authenticated
--   using (public.is_tenant_member(tenant_id)) with check (public.is_tenant_member(tenant_id));
-- drop policy if exists job_material_lines_delete on public.job_material_lines;
-- create policy job_material_lines_delete on public.job_material_lines for delete to authenticated
--   using (public.is_tenant_member(tenant_id));
-- commit;
-- ---------------------------------------------------------------------------
-- Note on the dropped *_write policies (maintenance_attachments_write,
-- maintenance_parts_write, maintenance_records_write, nameplate_write,
-- intervals_write): hand-made FOR ALL policies found on the live database, never
-- recorded in a migration, so their exact text is unknown. The rollback block
-- above restores the equivalent company-wide *_all policies instead.
-- Note on schedule_tasks_member_delete: migration 0006 spelled its uuid pattern
-- with one group missing, so on a database that only ran 0006 that delete
-- policy matched nothing. The schema file (and the rollback above) has the
-- correct pattern; this file uses the correct one too.

begin;

-- ---------------------------------------------------------------------------
-- 1. The four record tables
-- ---------------------------------------------------------------------------
-- inspections: update needs edit access; delete needs edit access AND the
-- existing role rule (admin or dispatcher, from 20261110100000).
drop policy if exists inspections_update on public.inspections;
create policy inspections_update on public.inspections
  for update to authenticated
  using (public.can_edit_record(tenant_id, 'inspection', id, created_by))
  with check (public.can_edit_record(tenant_id, 'inspection', id, created_by));

drop policy if exists inspections_delete on public.inspections;
create policy inspections_delete on public.inspections
  for delete to authenticated
  using (
    public.can_edit_record(tenant_id, 'inspection', id, created_by)
    and (select public.has_tenant_role(
      tenant_id, array['admin', 'dispatcher']::public.app_role[]))
  );

-- maintenance_jobs: delete keeps its role rule (admin, supervisor, dispatcher).
drop policy if exists maintenance_jobs_update on public.maintenance_jobs;
create policy maintenance_jobs_update on public.maintenance_jobs
  for update to authenticated
  using (public.can_edit_record(tenant_id, 'maintenance', id, created_by))
  with check (public.can_edit_record(tenant_id, 'maintenance', id, created_by));

drop policy if exists maintenance_jobs_delete on public.maintenance_jobs;
create policy maintenance_jobs_delete on public.maintenance_jobs
  for delete to authenticated
  using (
    public.can_edit_record(tenant_id, 'maintenance', id, created_by)
    and public.can_manage_tenant_work(tenant_id)
  );

-- work_orders: there is no delete policy (work orders are cancelled, not deleted).
drop policy if exists work_orders_update on public.work_orders;
create policy work_orders_update on public.work_orders
  for update to authenticated
  using (public.can_edit_record(tenant_id, 'work_order', id, created_by))
  with check (public.can_edit_record(tenant_id, 'work_order', id, created_by));

-- schedule_tasks: tenant_id is text, so only a canonical uuid can pass.
drop policy if exists schedule_tasks_member_update on public.schedule_tasks;
create policy schedule_tasks_member_update on public.schedule_tasks
  for update to authenticated
  using (
    case
      when tenant_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then public.can_edit_record(tenant_id::uuid, 'schedule_task', id, created_by)
      else false
    end
  )
  with check (
    case
      when tenant_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then public.can_edit_record(tenant_id::uuid, 'schedule_task', id, created_by)
      else false
    end
  );

drop policy if exists schedule_tasks_member_delete on public.schedule_tasks;
create policy schedule_tasks_member_delete on public.schedule_tasks
  for delete to authenticated
  using (
    case
      when tenant_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then public.can_edit_record(tenant_id::uuid, 'schedule_task', id, created_by)
      else false
    end
  );

-- ---------------------------------------------------------------------------
-- 2. Child tables: read stays company-wide, writes follow the parent record
-- ---------------------------------------------------------------------------
-- The old FOR ALL policies are split so that reading stays open.
--
-- The live database also carries older FOR ALL policies named *_write on these
-- tables (they are not in any migration file: they were created by hand, and
-- the first run of this file stopped on them). A permissive policy is OR-ed
-- with the new ones, so each must go or it would defeat the rule. They added
-- nothing beyond the *_all policies replaced here (both were company-wide or
-- tied to can_manage_tenant_work), so dropping them removes no one's access
-- that the new policies do not grant again. Their exact definitions were not
-- recorded; if you ever need them back, restore the *_all policies from the
-- ROLLBACK block above, which gives the same access.
drop policy if exists maintenance_attachments_write on public.maintenance_attachments;
drop policy if exists maintenance_parts_write on public.maintenance_parts_used;
drop policy if exists maintenance_records_write on public.maintenance_records;
drop policy if exists nameplate_write on public.nameplate_data;
drop policy if exists intervals_write on public.test_intervals;

do $$
declare
  spec record;
begin
  for spec in
    select * from (values
      -- table,                    policy prefix,        parent type,   parent column
      ('nameplate_data',           'nameplate_data',     'inspection',  'inspection_id'),
      ('test_intervals',           'test_intervals',     'inspection',  'inspection_id'),
      ('maintenance_records',      'maintenance_records','maintenance', 'job_id'),
      ('maintenance_parts_used',   'maintenance_parts',  'maintenance', 'job_id'),
      ('maintenance_attachments',  'maintenance_attachments', 'maintenance', 'job_id')
    ) as v(tbl, prefix, ptype, pcol)
  loop
    execute format('drop policy if exists %I on public.%I', spec.prefix || '_all', spec.tbl);
    execute format('drop policy if exists %I on public.%I', spec.prefix || '_read', spec.tbl);
    execute format('drop policy if exists %I on public.%I', spec.prefix || '_insert', spec.tbl);
    execute format('drop policy if exists %I on public.%I', spec.prefix || '_update', spec.tbl);
    execute format('drop policy if exists %I on public.%I', spec.prefix || '_delete', spec.tbl);

    execute format(
      'create policy %I on public.%I for select to authenticated '
      'using ((select public.is_tenant_member(tenant_id)))',
      spec.prefix || '_read', spec.tbl);
    execute format(
      'create policy %I on public.%I for insert to authenticated '
      'with check (public.can_edit_parent_record(tenant_id, %L, %I::text))',
      spec.prefix || '_insert', spec.tbl, spec.ptype, spec.pcol);
    execute format(
      'create policy %I on public.%I for update to authenticated '
      'using (public.can_edit_parent_record(tenant_id, %L, %I::text)) '
      'with check (public.can_edit_parent_record(tenant_id, %L, %I::text))',
      spec.prefix || '_update', spec.tbl, spec.ptype, spec.pcol, spec.ptype, spec.pcol);
    execute format(
      'create policy %I on public.%I for delete to authenticated '
      'using (public.can_edit_parent_record(tenant_id, %L, %I::text))',
      spec.prefix || '_delete', spec.tbl, spec.ptype, spec.pcol);
  end loop;
end $$;

-- job_material_lines: already split (read / insert / update / delete). The job
-- is named by job_type + job_id (text).
drop policy if exists job_material_lines_insert on public.job_material_lines;
create policy job_material_lines_insert on public.job_material_lines
  for insert to authenticated
  with check (public.can_edit_parent_record(tenant_id, job_type, job_id));

drop policy if exists job_material_lines_update on public.job_material_lines;
create policy job_material_lines_update on public.job_material_lines
  for update to authenticated
  using (public.can_edit_parent_record(tenant_id, job_type, job_id))
  with check (public.can_edit_parent_record(tenant_id, job_type, job_id));

drop policy if exists job_material_lines_delete on public.job_material_lines;
create policy job_material_lines_delete on public.job_material_lines
  for delete to authenticated
  using (public.can_edit_parent_record(tenant_id, job_type, job_id));

-- ---------------------------------------------------------------------------
-- 3. Safety net: no other permissive write policy may remain
-- ---------------------------------------------------------------------------
do $$
declare
  v_extra text;
begin
  select string_agg(format('%s.%s (%s)', p.tablename, p.policyname, p.cmd), ', ')
    into v_extra
    from pg_policies p
   where p.schemaname = 'public'
     and p.cmd in ('UPDATE', 'DELETE', 'ALL')
     and (p.tablename, p.policyname) not in (values
       ('inspections', 'inspections_update'),
       ('inspections', 'inspections_delete'),
       ('maintenance_jobs', 'maintenance_jobs_update'),
       ('maintenance_jobs', 'maintenance_jobs_delete'),
       ('work_orders', 'work_orders_update'),
       ('schedule_tasks', 'schedule_tasks_member_update'),
       ('schedule_tasks', 'schedule_tasks_member_delete'),
       ('nameplate_data', 'nameplate_data_update'),
       ('nameplate_data', 'nameplate_data_delete'),
       ('test_intervals', 'test_intervals_update'),
       ('test_intervals', 'test_intervals_delete'),
       ('maintenance_records', 'maintenance_records_update'),
       ('maintenance_records', 'maintenance_records_delete'),
       ('maintenance_parts_used', 'maintenance_parts_update'),
       ('maintenance_parts_used', 'maintenance_parts_delete'),
       ('maintenance_attachments', 'maintenance_attachments_update'),
       ('maintenance_attachments', 'maintenance_attachments_delete'),
       ('job_material_lines', 'job_material_lines_update'),
       ('job_material_lines', 'job_material_lines_delete'))
     and p.tablename in (
       'inspections', 'maintenance_jobs', 'work_orders', 'schedule_tasks',
       'nameplate_data', 'test_intervals', 'maintenance_records',
       'maintenance_parts_used', 'maintenance_attachments',
       'job_material_lines');

  if v_extra is not null then
    raise exception
      'Record ownership NOT applied. Another update/delete/all policy exists and would let people edit around the rule: %. Drop it (drop policy "name" on public.table;) and run this file again.',
      v_extra;
  end if;
end $$;

commit;

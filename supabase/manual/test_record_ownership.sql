-- =====================================================================
-- VoltCore: test the record ownership rules (RLS) end to end.
--
-- WHEN: after BOTH 20261116100000_record_ownership.sql and
--       20261116110000_record_ownership_policies.sql have been run.
--
-- HOW:  Supabase dashboard -> SQL Editor -> New query -> paste this whole file
--       -> Run. It is safe on real data: it creates its own throwaway company,
--       users and records, and the transaction ends with ROLLBACK, so nothing
--       is kept. It never touches your real rows.
--
-- READING THE RESULT:
--   The run ENDS WITH AN ERROR ON PURPOSE. The script raises an exception whose
--   message is the report, for example
--       RECORD OWNERSHIP TESTS: 118 passed, 0 FAILED
--   (failing checks are listed under the count). An exception aborts the
--   transaction, so everything the script created is rolled back no matter
--   what; the ROLLBACK at the very end is a second guard. Every check should
--   pass. To see every check (not only failures) change v_show_all to true in
--   the last block.
--   To be sure nothing was kept, run afterwards:
--     select count(*) from public.tenants where slug like 'ro-test-%';
--   It must return 0.
--
-- WHAT IT SIMULATES: five kinds of signed-in user (via
--   `set local role authenticated` plus a JWT subject, the same predicates the
--   app's data API uses): owner, another member, admin, a person the record was
--   shared with, and the person a work order / schedule task is assigned to.
--   Plus a dispatcher, a supervisor and someone from another company.
--   Covered: ownership stamping (a forged created_by is ignored), who can
--   update (plain update AND the app's upsert path), immutability of created_by,
--   sharing (who may share, who may not, non-members refused), legacy rows
--   (no owner) and the admin "set owner" call, delete rules, shares removed
--   when a record is deleted, and child tables (maintenance record, parts,
--   job material lines, nameplate).
--   Supervisors may reassign / reschedule a task they did not create, the
--   creator is notified, and the notification inbox is private.
--   NOT covered (app side by design): apprentices cannot sign off or delete.
-- =====================================================================

begin;

create temp table _ro_results (
  ts timestamptz not null default clock_timestamp(),
  test text not null,
  expected text not null,
  actual text not null,
  pass boolean not null
);

-- ---------------------------------------------------------------------
-- Helpers (temp, vanish with the session)
-- ---------------------------------------------------------------------
-- Run one statement as a signed-in user. Returns the number of rows affected,
-- -1 when the database refused it (permission / row-level security error),
-- -2 for any other error (the message is shown as a NOTICE).
create or replace function pg_temp.run_as(p_user uuid, p_sql text)
returns int
language plpgsql
as $$
declare
  n int := 0;
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_user::text, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  execute 'set local role authenticated';
  begin
    execute p_sql;
    get diagnostics n = row_count;
  exception
    when insufficient_privilege then
      n := -1;
    when others then
      n := -2;
      raise notice 'run_as: % -> %', left(p_sql, 90), sqlerrm;
  end;
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end;
$$;

-- A count(*) query as a signed-in user.
create or replace function pg_temp.count_as(p_user uuid, p_sql text)
returns int
language plpgsql
as $$
declare
  n int := 0;
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_user::text, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  execute 'set local role authenticated';
  execute p_sql into n;
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end;
$$;

create or replace function pg_temp.expect(p_name text, p_expected boolean, p_actual boolean)
returns void
language plpgsql
as $$
begin
  insert into pg_temp._ro_results (test, expected, actual, pass)
  values (p_name, p_expected::text, coalesce(p_actual::text, 'null'),
          p_expected is not distinct from p_actual);
end;
$$;

-- INSERT statement for record type index p_i (1 inspection, 2 maintenance,
-- 3 work order, 4 schedule task). p_owner is what the CLIENT claims as
-- created_by (the database must ignore it for a signed-in user).
create or replace function pg_temp.ins(
  p_i int, p_id uuid, p_tenant uuid, p_claimed_owner uuid, p_assignee uuid)
returns text
language sql
as $$
  select case p_i
    when 1 then format(
      'insert into public.inspections (id, tenant_id, created_by) values (%L, %L, %L)',
      p_id, p_tenant, p_claimed_owner)
    when 2 then format(
      'insert into public.maintenance_jobs (id, tenant_id, created_by) values (%L, %L, %L)',
      p_id, p_tenant, p_claimed_owner)
    when 3 then format(
      'insert into public.work_orders (id, tenant_id, title, created_by, assigned_to_user_id) values (%L, %L, ''RO test'', %L, %L)',
      p_id, p_tenant, p_claimed_owner, p_assignee)
    else format(
      'insert into public.schedule_tasks (id, tenant_id, title, created_by, assigned_to_user_id) values (%L, %L, ''RO test'', %L, %L)',
      p_id, p_tenant::text, p_claimed_owner, p_assignee::text)
  end;
$$;

-- The app's sync path: INSERT .. ON CONFLICT DO UPDATE, naming created_by in the
-- update list on purpose (the trigger must still keep the stored owner).
create or replace function pg_temp.upsert(
  p_i int, p_id uuid, p_tenant uuid, p_value text)
returns text
language sql
as $$
  select case p_i
    when 1 then format(
      'insert into public.inspections (id, tenant_id, notes) values (%L, %L, %L) on conflict (id) do update set notes = excluded.notes, created_by = excluded.created_by',
      p_id, p_tenant, p_value)
    when 2 then format(
      'insert into public.maintenance_jobs (id, tenant_id, general_notes) values (%L, %L, %L) on conflict (id) do update set general_notes = excluded.general_notes, created_by = excluded.created_by',
      p_id, p_tenant, p_value)
    when 3 then format(
      'insert into public.work_orders (id, tenant_id, title, description) values (%L, %L, ''RO test'', %L) on conflict (id) do update set description = excluded.description, created_by = excluded.created_by',
      p_id, p_tenant, p_value)
    else format(
      'insert into public.schedule_tasks (id, tenant_id, title, notes) values (%L, %L, ''RO test'', %L) on conflict (id) do update set notes = excluded.notes, created_by = excluded.created_by',
      p_id, p_tenant::text, p_value)
  end;
$$;

create or replace function pg_temp.mkuser(p_id uuid)
returns void
language plpgsql
as $$
begin
  insert into auth.users (id, aud, role, email)
  values (p_id, 'authenticated', 'authenticated', 'ro_test_' || p_id || '@example.invalid');
end;
$$;

-- ---------------------------------------------------------------------
-- The tests
-- ---------------------------------------------------------------------
do $$
declare
  t1 uuid := gen_random_uuid();   -- throwaway company
  t2 uuid := gen_random_uuid();   -- another company
  u_admin uuid := gen_random_uuid();
  u_owner uuid := gen_random_uuid();
  u_other uuid := gen_random_uuid();
  u_shared uuid := gen_random_uuid();
  u_assignee uuid := gen_random_uuid();
  u_disp uuid := gen_random_uuid();
  u_sup uuid := gen_random_uuid();
  u_out uuid := gen_random_uuid();   -- member of the OTHER company

  tbl text[] := array['inspections', 'maintenance_jobs', 'work_orders', 'schedule_tasks'];
  col text[] := array['notes', 'general_notes', 'description', 'notes'];
  typ text[] := array['inspection', 'maintenance', 'work_order', 'schedule_task'];

  i int;
  rid uuid;      -- the main test record
  lid uuid;      -- legacy record
  lid2 uuid;     -- second legacy record
  did uuid;      -- record for delete tests
  did2 uuid;     -- dispatcher-owned record for delete tests
  r int;
  owner_now uuid;
  val text;
  label text;
  v_pass int;
  v_fail int;
  v_report text;
  v_show_all boolean := false;   -- true: list every check, not only failures
begin
  -- ---- setup (as the SQL editor role) ----
  insert into public.tenants (id, name, slug) values
    (t1, 'RO test company', 'ro-test-' || t1),
    (t2, 'RO test other company', 'ro-test-' || t2);

  perform pg_temp.mkuser(u_admin);
  perform pg_temp.mkuser(u_owner);
  perform pg_temp.mkuser(u_other);
  perform pg_temp.mkuser(u_shared);
  perform pg_temp.mkuser(u_assignee);
  perform pg_temp.mkuser(u_disp);
  perform pg_temp.mkuser(u_sup);
  perform pg_temp.mkuser(u_out);

  insert into public.tenant_members (tenant_id, user_id, role) values
    (t1, u_admin, 'admin'),
    (t1, u_owner, 'technician'),
    (t1, u_other, 'technician'),
    (t1, u_shared, 'technician'),
    (t1, u_assignee, 'technician'),
    (t1, u_disp, 'dispatcher'),
    (t1, u_sup, 'supervisor'),
    (t2, u_out, 'technician');

  for i in 1..4 loop
    label := typ[i] || ': ';
    rid := gen_random_uuid();

    -- ---- ownership stamping ----
    -- The owner creates the record and (wrongly) claims u_other as creator.
    r := pg_temp.run_as(u_owner, pg_temp.ins(i, rid, t1, u_other, u_assignee));
    perform pg_temp.expect(label || 'a member can create a record', true, r = 1);
    execute format('select created_by from public.%I where id = %L', tbl[i], rid) into owner_now;
    perform pg_temp.expect(label || 'creator is stamped as the signed-in user, forged created_by ignored',
      true, owner_now = u_owner);

    -- ---- viewing ----
    perform pg_temp.expect(label || 'another member can VIEW it', true,
      pg_temp.count_as(u_other, format('select count(*) from public.%I where id = %L', tbl[i], rid)) = 1);
    perform pg_temp.expect(label || 'someone from another company cannot see it', true,
      pg_temp.count_as(u_out, format('select count(*) from public.%I where id = %L', tbl[i], rid)) = 0);

    -- ---- who can update (plain UPDATE) ----
    val := 'edit ' || i;
    perform pg_temp.expect(label || 'owner can update', true,
      pg_temp.run_as(u_owner, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], val, rid)) = 1);
    perform pg_temp.expect(label || 'other member cannot update', false,
      pg_temp.run_as(u_other, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'hack', rid)) > 0);
    perform pg_temp.expect(label || 'dispatcher (not owner) cannot update', false,
      pg_temp.run_as(u_disp, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'hack', rid)) > 0);
    -- A supervisor may change a schedule task they did not create (migration
    -- 20261201100000_supervisor_reschedule.sql); every other record type stays
    -- owner-only for them.
    perform pg_temp.expect(label || 'supervisor (not owner) can update only a schedule task', i = 4,
      pg_temp.run_as(u_sup, format('update public.%I set %I = %L where id = %L', tbl[i], col[i],
        case when i = 4 then 'supervisor edit' else 'hack' end, rid)) > 0);
    perform pg_temp.expect(label || 'someone from another company cannot update', false,
      pg_temp.run_as(u_out, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'hack', rid)) > 0);
    perform pg_temp.expect(label || 'admin can update', true,
      pg_temp.run_as(u_admin, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'admin edit', rid)) = 1);
    -- The assignee rule applies to work orders (3) and schedule tasks (4) only.
    perform pg_temp.expect(label || 'assignee can update (work order / schedule task only)', i in (3, 4),
      pg_temp.run_as(u_assignee, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'assignee edit', rid)) > 0);
    execute format('select %I from public.%I where id = %L', col[i], tbl[i], rid) into val;
    perform pg_temp.expect(label || 'nobody who is refused changed the data (value is not "hack")',
      true, val is distinct from 'hack');

    -- ---- created_by cannot be changed ----
    r := pg_temp.run_as(u_owner, format('update public.%I set created_by = %L where id = %L', tbl[i], u_other, rid));
    execute format('select created_by from public.%I where id = %L', tbl[i], rid) into owner_now;
    perform pg_temp.expect(label || 'owner cannot hand the record to someone else (created_by immutable)',
      true, owner_now = u_owner);
    r := pg_temp.run_as(u_admin, format('update public.%I set created_by = %L where id = %L', tbl[i], u_admin, rid));
    execute format('select created_by from public.%I where id = %L', tbl[i], rid) into owner_now;
    perform pg_temp.expect(label || 'admin cannot overwrite an existing owner either (created_by immutable)',
      true, owner_now = u_owner);

    -- ---- the app's upsert path ----
    r := pg_temp.run_as(u_other, pg_temp.upsert(i, rid, t1, 'other upsert'));
    execute format('select %I from public.%I where id = %L', col[i], tbl[i], rid) into val;
    perform pg_temp.expect(label || 'other member upsert (sync path) is refused and changes nothing',
      true, r <= 0 and val is distinct from 'other upsert');
    r := pg_temp.run_as(u_owner, pg_temp.upsert(i, rid, t1, 'owner upsert'));
    execute format('select %I, created_by from public.%I where id = %L', col[i], tbl[i], rid) into val, owner_now;
    perform pg_temp.expect(label || 'owner upsert works and keeps the owner', true,
      r > 0 and val = 'owner upsert' and owner_now = u_owner);
    r := pg_temp.run_as(u_admin, pg_temp.upsert(i, rid, t1, 'admin upsert'));
    execute format('select %I, created_by from public.%I where id = %L', col[i], tbl[i], rid) into val, owner_now;
    perform pg_temp.expect(label || 'admin upsert works but does NOT take over ownership', true,
      r > 0 and val = 'admin upsert' and owner_now = u_owner);

    -- ---- sharing ----
    perform pg_temp.expect(label || 'other member cannot share someone else''s record', false,
      pg_temp.run_as(u_other, format(
        'insert into public.record_shares (tenant_id, record_type, record_id, user_id) values (%L, %L, %L, %L)',
        t1, typ[i], rid, u_other)) > 0);
    perform pg_temp.expect(label || 'owner cannot share with someone outside the company', false,
      pg_temp.run_as(u_owner, format(
        'insert into public.record_shares (tenant_id, record_type, record_id, user_id) values (%L, %L, %L, %L)',
        t1, typ[i], rid, u_out)) > 0);
    perform pg_temp.expect(label || 'shared user cannot edit before sharing', false,
      pg_temp.run_as(u_shared, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'hack', rid)) > 0);
    perform pg_temp.expect(label || 'owner can share it with a member', true,
      pg_temp.run_as(u_owner, format(
        'insert into public.record_shares (tenant_id, record_type, record_id, user_id) values (%L, %L, %L, %L)',
        t1, typ[i], rid, u_shared)) = 1);
    perform pg_temp.expect(label || 'shared user can now edit it', true,
      pg_temp.run_as(u_shared, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'shared edit', rid)) = 1);
    perform pg_temp.expect(label || 'shared user cannot share it onward', false,
      pg_temp.run_as(u_shared, format(
        'insert into public.record_shares (tenant_id, record_type, record_id, user_id) values (%L, %L, %L, %L)',
        t1, typ[i], rid, u_other)) > 0);
    perform pg_temp.expect(label || 'granted_by is the signed-in sharer', true,
      (select s.granted_by = u_owner from public.record_shares s
        where s.record_type = typ[i] and s.record_id = rid and s.user_id = u_shared));
    perform pg_temp.expect(label || 'any member can see who it is shared with', true,
      pg_temp.count_as(u_other, format(
        'select count(*) from public.record_shares where record_id = %L', rid)) = 1);
    perform pg_temp.expect(label || 'other member cannot remove a share', false,
      pg_temp.run_as(u_other, format(
        'delete from public.record_shares where record_id = %L and user_id = %L', rid, u_shared)) > 0);
    perform pg_temp.expect(label || 'admin can add a share', true,
      pg_temp.run_as(u_admin, format(
        'insert into public.record_shares (tenant_id, record_type, record_id, user_id) values (%L, %L, %L, %L)',
        t1, typ[i], rid, u_other)) = 1);
    perform pg_temp.expect(label || 'owner can remove a share', true,
      pg_temp.run_as(u_owner, format(
        'delete from public.record_shares where record_id = %L and user_id = %L', rid, u_other)) = 1);
    perform pg_temp.expect(label || 'owner removes the other share', true,
      pg_temp.run_as(u_owner, format(
        'delete from public.record_shares where record_id = %L and user_id = %L', rid, u_shared)) = 1);
    perform pg_temp.expect(label || 'after un-sharing the person cannot edit again', false,
      pg_temp.run_as(u_shared, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'hack', rid)) > 0);

    -- ---- legacy record: no owner ----
    lid := gen_random_uuid();
    execute pg_temp.ins(i, lid, t1, null, null);            -- as the editor role: no signed-in user
    execute format('select created_by from public.%I where id = %L', tbl[i], lid) into owner_now;
    perform pg_temp.expect(label || 'a row inserted with no signed-in user keeps a NULL owner (legacy)',
      true, owner_now is null);
    perform pg_temp.expect(label || 'legacy: any member can still edit it', true,
      pg_temp.run_as(u_other, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'legacy edit', lid)) = 1);
    execute format('select created_by from public.%I where id = %L', tbl[i], lid) into owner_now;
    perform pg_temp.expect(label || 'legacy: editing does not give the editor ownership',
      true, owner_now is null);
    perform pg_temp.expect(label || 'legacy: another company still cannot edit', false,
      pg_temp.run_as(u_out, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'hack', lid)) > 0);
    perform pg_temp.expect(label || 'legacy: a non-admin cannot share it', false,
      pg_temp.run_as(u_other, format(
        'insert into public.record_shares (tenant_id, record_type, record_id, user_id) values (%L, %L, %L, %L)',
        t1, typ[i], lid, u_other)) > 0);
    perform pg_temp.expect(label || 'a non-admin cannot set an owner', false,
      pg_temp.run_as(u_other, format('select public.set_record_owner(%L, %L, %L)', typ[i], lid, u_other)) > 0);
    perform pg_temp.expect(label || 'admin cannot set an owner outside the company', false,
      pg_temp.run_as(u_admin, format('select public.set_record_owner(%L, %L, %L)', typ[i], lid, u_out)) > 0);
    perform pg_temp.expect(label || 'admin can set the owner of a legacy record', true,
      pg_temp.run_as(u_admin, format('select public.set_record_owner(%L, %L, %L)', typ[i], lid, u_owner)) = 1);
    execute format('select created_by from public.%I where id = %L', tbl[i], lid) into owner_now;
    perform pg_temp.expect(label || 'the owner is now recorded', true, owner_now = u_owner);
    perform pg_temp.expect(label || 'once owned, other members can no longer edit it', false,
      pg_temp.run_as(u_other, format('update public.%I set %I = %L where id = %L', tbl[i], col[i], 'hack', lid)) > 0);
    perform pg_temp.expect(label || 'set owner is refused when the record already has one', false,
      pg_temp.run_as(u_admin, format('select public.set_record_owner(%L, %L, %L)', typ[i], lid, u_other)) > 0);
    lid2 := gen_random_uuid();
    execute pg_temp.ins(i, lid2, t1, null, null);
    perform pg_temp.expect(label || 'admin can share a legacy (no owner) record', true,
      pg_temp.run_as(u_admin, format(
        'insert into public.record_shares (tenant_id, record_type, record_id, user_id) values (%L, %L, %L, %L)',
        t1, typ[i], lid2, u_other)) = 1);

    -- ---- deletes ----
    did := gen_random_uuid();
    did2 := gen_random_uuid();
    perform pg_temp.run_as(u_owner, pg_temp.ins(i, did, t1, null, null));
    perform pg_temp.run_as(u_disp, pg_temp.ins(i, did2, t1, null, null));
    perform pg_temp.run_as(u_owner, format(
      'insert into public.record_shares (tenant_id, record_type, record_id, user_id) values (%L, %L, %L, %L)',
      t1, typ[i], did, u_shared));
    if i <> 3 then  -- work orders have no delete policy
      perform pg_temp.expect(label || 'other member cannot delete it', false,
        pg_temp.run_as(u_other, format('delete from public.%I where id = %L', tbl[i], did)) > 0);
      perform pg_temp.expect(label || 'dispatcher who is not the owner cannot delete it', false,
        pg_temp.run_as(u_disp, format('delete from public.%I where id = %L', tbl[i], did)) > 0);
      perform pg_temp.expect(label || 'dispatcher owner can delete their own', true,
        pg_temp.run_as(u_disp, format('delete from public.%I where id = %L', tbl[i], did2)) = 1);
      perform pg_temp.expect(label || 'admin can delete', true,
        pg_temp.run_as(u_admin, format('delete from public.%I where id = %L', tbl[i], did)) = 1);
      perform pg_temp.expect(label || 'shares are removed with the record', true,
        (select count(*) = 0 from public.record_shares where record_id = did));
    end if;
  end loop;

  -- Role rule check, done properly: a technician who OWNS an inspection or a
  -- maintenance job still cannot delete it (existing rule), a technician owner
  -- of a schedule task can.
  declare
    xi uuid := gen_random_uuid();
    xm uuid := gen_random_uuid();
    xs uuid := gen_random_uuid();
  begin
    perform pg_temp.run_as(u_owner, pg_temp.ins(1, xi, t1, null, null));
    perform pg_temp.run_as(u_owner, pg_temp.ins(2, xm, t1, null, null));
    perform pg_temp.run_as(u_owner, pg_temp.ins(4, xs, t1, null, null));
    perform pg_temp.expect('inspection: technician owner still cannot delete (admin/dispatcher only)', false,
      pg_temp.run_as(u_owner, format('delete from public.inspections where id = %L', xi)) > 0);
    perform pg_temp.expect('maintenance: technician owner still cannot delete (existing role rule)', false,
      pg_temp.run_as(u_owner, format('delete from public.maintenance_jobs where id = %L', xm)) > 0);
    perform pg_temp.expect('schedule task: technician owner can delete', true,
      pg_temp.run_as(u_owner, format('delete from public.schedule_tasks where id = %L', xs)) = 1);
  end;

  -- ---- child tables follow the parent record ----
  declare
    mj uuid := gen_random_uuid();
    ij uuid := gen_random_uuid();
    wj uuid := gen_random_uuid();
    mr uuid := gen_random_uuid();
    mp uuid := gen_random_uuid();
    np uuid := gen_random_uuid();
    ml uuid := gen_random_uuid();
    ml2 uuid := gen_random_uuid();
  begin
    perform pg_temp.run_as(u_owner, pg_temp.ins(2, mj, t1, null, null));
    perform pg_temp.run_as(u_owner, pg_temp.ins(1, ij, t1, null, null));
    perform pg_temp.run_as(u_owner, pg_temp.ins(3, wj, t1, null, null));

    perform pg_temp.expect('maintenance record (detail): other member cannot add it', false,
      pg_temp.run_as(u_other, format(
        'insert into public.maintenance_records (id, tenant_id, job_id) values (%L, %L, %L)', mr, t1, mj)) > 0);
    perform pg_temp.expect('maintenance record (detail): owner can add it', true,
      pg_temp.run_as(u_owner, format(
        'insert into public.maintenance_records (id, tenant_id, job_id) values (%L, %L, %L)', mr, t1, mj)) = 1);
    perform pg_temp.expect('maintenance record (detail): other member can read it', true,
      pg_temp.count_as(u_other, format('select count(*) from public.maintenance_records where job_id = %L', mj)) = 1);
    perform pg_temp.expect('maintenance record (detail): other member cannot change it', false,
      pg_temp.run_as(u_other, format(
        'update public.maintenance_records set data = ''{"x":1}'' where job_id = %L', mj)) > 0);
    perform pg_temp.expect('maintenance record (detail): other member cannot delete it', false,
      pg_temp.run_as(u_other, format('delete from public.maintenance_records where job_id = %L', mj)) > 0);
    perform pg_temp.expect('maintenance record (detail): admin can change it', true,
      pg_temp.run_as(u_admin, format(
        'update public.maintenance_records set data = ''{"x":2}'' where job_id = %L', mj)) = 1);

    perform pg_temp.expect('maintenance parts: other member cannot add', false,
      pg_temp.run_as(u_other, format(
        'insert into public.maintenance_parts_used (id, tenant_id, job_id, category) values (%L, %L, %L, ''x'')',
        mp, t1, mj)) > 0);
    perform pg_temp.expect('maintenance parts: owner can add', true,
      pg_temp.run_as(u_owner, format(
        'insert into public.maintenance_parts_used (id, tenant_id, job_id, category) values (%L, %L, %L, ''x'')',
        mp, t1, mj)) = 1);

    perform pg_temp.expect('nameplate: other member cannot add', false,
      pg_temp.run_as(u_other, format(
        'insert into public.nameplate_data (id, tenant_id, inspection_id) values (%L, %L, %L)', np, t1, ij)) > 0);
    perform pg_temp.expect('nameplate: owner can add', true,
      pg_temp.run_as(u_owner, format(
        'insert into public.nameplate_data (id, tenant_id, inspection_id) values (%L, %L, %L)', np, t1, ij)) = 1);

    perform pg_temp.expect('job material line (maintenance): other member cannot add', false,
      pg_temp.run_as(u_other, format(
        'insert into public.job_material_lines (id, tenant_id, job_type, job_id, slot_type) values (%L, %L, ''maintenance'', %L, ''additional_parts'')',
        ml, t1, mj::text)) > 0);
    perform pg_temp.expect('job material line (maintenance): owner can add', true,
      pg_temp.run_as(u_owner, format(
        'insert into public.job_material_lines (id, tenant_id, job_type, job_id, slot_type) values (%L, %L, ''maintenance'', %L, ''additional_parts'')',
        ml, t1, mj::text)) = 1);
    perform pg_temp.expect('job material line: other member can read it', true,
      pg_temp.count_as(u_other, format('select count(*) from public.job_material_lines where id = %L', ml)) = 1);
    perform pg_temp.expect('job material line: other member cannot change it', false,
      pg_temp.run_as(u_other, format(
        'update public.job_material_lines set notes = ''hack'' where id = %L', ml)) > 0);
    perform pg_temp.expect('job material line (work order): other member cannot add', false,
      pg_temp.run_as(u_other, format(
        'insert into public.job_material_lines (id, tenant_id, job_type, job_id, slot_type) values (%L, %L, ''work_order'', %L, ''additional_parts'')',
        ml2, t1, wj::text)) > 0);
  end;

  -- ---- supervisor reschedule + creator notification ----
  declare
    tk uuid := gen_random_uuid();
    n1 int;
    body_txt text;
    nid uuid;
    title_txt text;
  begin
    perform pg_temp.run_as(u_owner, pg_temp.ins(4, tk, t1, null, null));

    perform pg_temp.expect('task: supervisor can reassign a task they did not create', true,
      pg_temp.run_as(u_sup, format(
        'update public.schedule_tasks set assigned_to_user_id = %L where id = %L', u_other::text, tk)) = 1);
    select count(*), max(body) into n1, body_txt from public.user_notifications
      where user_id = u_owner and record_id = tk::text;
    perform pg_temp.expect('task: the creator is notified of the reassignment', true, n1 = 1);
    perform pg_temp.expect('task: the notification says what was done', true,
      coalesce(body_txt, '') like '%assigned it to%');

    perform pg_temp.expect('task: supervisor can reschedule a task they did not create', true,
      pg_temp.run_as(u_sup, format(
        'update public.schedule_tasks set schedule_at = now() + interval ''3 days'' where id = %L', tk)) = 1);
    select count(*) into n1 from public.user_notifications
      where user_id = u_owner and record_id = tk::text;
    perform pg_temp.expect('task: the creator is notified of the new time too', true, n1 = 2);

    perform pg_temp.expect('task: a notes-only edit by the supervisor sends no notification', true,
      pg_temp.run_as(u_sup, format(
        'update public.schedule_tasks set notes = ''n'' where id = %L', tk)) = 1
      and (select count(*) from public.user_notifications
            where user_id = u_owner and record_id = tk::text) = 2);

    perform pg_temp.run_as(u_owner, format(
      'update public.schedule_tasks set assigned_to_user_id = %L where id = %L', u_assignee::text, tk));
    perform pg_temp.expect('task: the creator changing their own task notifies nobody', true,
      (select count(*) from public.user_notifications
        where user_id = u_owner and record_id = tk::text) = 2);

    perform pg_temp.expect('task: a supervisor cannot delete a task they did not create', false,
      pg_temp.run_as(u_sup, format('delete from public.schedule_tasks where id = %L', tk)) > 0);
    r := pg_temp.run_as(u_sup, format(
      'update public.schedule_tasks set created_by = %L where id = %L', u_sup, tk));
    execute format('select created_by from public.schedule_tasks where id = %L', tk) into owner_now;
    perform pg_temp.expect('task: a supervisor cannot take over ownership', true, owner_now = u_owner);
    perform pg_temp.expect('task: a dispatcher still cannot reassign someone else''s task', false,
      pg_temp.run_as(u_disp, format(
        'update public.schedule_tasks set assigned_to_user_id = %L where id = %L', u_disp::text, tk)) > 0);
    perform pg_temp.expect('task: an ordinary technician still cannot reschedule it', false,
      pg_temp.run_as(u_other, format(
        'update public.schedule_tasks set schedule_at = now() where id = %L', tk)) > 0);

    -- the inbox itself
    select id, title into nid, title_txt from public.user_notifications
      where user_id = u_owner and record_id = tk::text order by created_at limit 1;
    perform pg_temp.expect('inbox: the creator can read their notifications', true,
      pg_temp.count_as(u_owner, format(
        'select count(*) from public.user_notifications where record_id = %L', tk::text)) = 2);
    perform pg_temp.expect('inbox: nobody else can read them (not even the supervisor who caused them)', true,
      pg_temp.count_as(u_sup, format(
        'select count(*) from public.user_notifications where record_id = %L', tk::text)) = 0
      and pg_temp.count_as(u_admin, format(
        'select count(*) from public.user_notifications where record_id = %L', tk::text)) = 0);
    perform pg_temp.expect('inbox: a user cannot write a notification (no insert)', false,
      pg_temp.run_as(u_other, format(
        'insert into public.user_notifications (tenant_id, user_id, kind, title) values (%L, %L, ''x'', ''x'')',
        t1, u_owner)) > 0);
    perform pg_temp.expect('inbox: someone else cannot mark it read', false,
      pg_temp.run_as(u_other, format(
        'update public.user_notifications set read_at = now() where id = %L', nid)) > 0);
    perform pg_temp.expect('inbox: the creator can mark it read', true,
      pg_temp.run_as(u_owner, format(
        'update public.user_notifications set read_at = now() where id = %L', nid)) = 1);
    perform pg_temp.run_as(u_owner, format(
      'update public.user_notifications set title = ''edited'', user_id = %L where id = %L', u_other, nid));
    perform pg_temp.expect('inbox: only read_at can change (title and recipient are locked)', true,
      (select title = title_txt and user_id = u_owner
         from public.user_notifications where id = nid));
  end;

  -- ---- no leftover permissive write policies ----
  -- The live database once carried hand-made FOR ALL policies (*_write,
  -- nameplate_write, intervals_write) on the child tables; the policies
  -- migration drops them. None may remain, or they would bypass the rule.
  perform pg_temp.expect('child tables: no FOR ALL policy left (maintenance_records, maintenance_parts_used, maintenance_attachments, nameplate_data, test_intervals)', true,
    (select count(*) = 0 from pg_policies
      where schemaname = 'public' and cmd = 'ALL'
        and tablename in ('maintenance_records', 'maintenance_parts_used',
          'maintenance_attachments', 'nameplate_data', 'test_intervals')));
  perform pg_temp.expect('inspections: exactly one UPDATE policy', true,
    (select count(*) = 1 from pg_policies
      where schemaname = 'public' and tablename = 'inspections' and cmd in ('UPDATE', 'ALL')));
  perform pg_temp.expect('maintenance_jobs: exactly one UPDATE policy', true,
    (select count(*) = 1 from pg_policies
      where schemaname = 'public' and tablename = 'maintenance_jobs' and cmd in ('UPDATE', 'ALL')));
  perform pg_temp.expect('work_orders: exactly one UPDATE policy', true,
    (select count(*) = 1 from pg_policies
      where schemaname = 'public' and tablename = 'work_orders' and cmd in ('UPDATE', 'ALL')));
  perform pg_temp.expect('schedule_tasks: exactly one UPDATE policy', true,
    (select count(*) = 1 from pg_policies
      where schemaname = 'public' and tablename = 'schedule_tasks' and cmd in ('UPDATE', 'ALL')));

  -- ---- report ----
  select count(*) filter (where pass), count(*) filter (where not pass)
    into v_pass, v_fail
    from pg_temp._ro_results;
  select string_agg(
           (case when pass then 'PASS ' else 'FAIL ' end) || test
           || ' (expected ' || expected || ', got ' || actual || ')',
           E'
' order by pass, ts)
    into v_report
    from pg_temp._ro_results
   where v_show_all or not pass;

  raise exception E'RECORD OWNERSHIP TESTS: % passed, % FAILED
%
(Everything was rolled back; this error is the report.)',
    v_pass, v_fail, coalesce(v_report, 'All checks passed.');
end $$;

-- Second guard (never reached after the report above).
rollback;

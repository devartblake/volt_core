-- Record ownership and per-record sharing (part 1 of 2: structure).
--
-- RUN ORDER: this file first, then 20261116110000_record_ownership_policies.sql.
-- Running only this file changes nothing for users: it adds columns, triggers,
-- a table and functions, but no policy yet decides anything with them. The
-- second file is the one that starts enforcing.
--
-- The rule (decided by the owner of the product):
--   For inspections, maintenance jobs, work orders and schedule tasks, the user
--   who CREATES a record keeps every privilege on it. Everyone else in the
--   company can VIEW it but cannot change it, except
--     * admins (there is no separate superadmin),
--     * people the creator or an admin has SHARED that one record with, and
--     * for work orders and schedule tasks, the person the record is assigned
--       to (they must be able to work what they were given).
--   Records that have no recorded creator (everything that exists today) are
--   "legacy": they stay editable by whoever could edit them before, until an
--   admin gives them an owner.
--
-- What this file does
--   1. created_by uuid on inspections and maintenance_jobs (already there, kept),
--      work_orders and schedule_tasks (added).
--   2. trg_05_record_owner (BEFORE INSERT OR UPDATE) on the four tables:
--        INSERT  a signed-in caller always becomes the owner; a value sent by
--                the client is ignored. No signed-in user (SQL editor, service
--                role) keeps the supplied value.
--        UPDATE  created_by is immutable. It can only change from NULL, and only
--                inside set_record_owner() (admin) or with no signed-in user.
--      The app's sync queue upserts (INSERT .. ON CONFLICT DO UPDATE). On a
--      conflict the BEFORE INSERT trigger has already stamped the caller on the
--      proposed row, but the UPDATE trigger then restores the stored owner, so
--      editing someone else's record (when allowed) never takes it over.
--      Trigger order: Postgres fires same-event triggers alphabetically.
--      trg_00_reject_stale (stale-write guard, not on these tables today) sorts
--      first, then trg_05_record_owner, then the *_updated_at triggers.
--   3. public.record_shares: one row per (record, person). Everyone in the
--      company can read it; only the record's creator or an admin can add or
--      remove rows. Audited. Rows are removed when the record is deleted.
--   4. public.can_edit_record(...): the single yes/no used by every policy.
--      public.can_edit_parent_record(...): the same for child rows (parts,
--      attachments...), judged by their parent record.
--      public.can_manage_record_shares(...): who may share a record.
--      public.set_record_owner(...): admin RPC to give a legacy record an owner.
--   5. Best-effort backfill of created_by where a real creator is on file.
--
-- What changes for users once BOTH files are run: see the header of the second
-- file and docs/record_ownership.md.
--
-- Idempotent: safe to run more than once.
--
-- ROLLBACK (structure): nothing here needs rolling back to restore behaviour
-- (the policies in file 2 are what enforce). To remove it completely, first
-- roll back file 2, then:
--   drop trigger if exists trg_05_record_owner on public.inspections;
--   drop trigger if exists trg_05_record_owner on public.maintenance_jobs;
--   drop trigger if exists trg_05_record_owner on public.work_orders;
--   drop trigger if exists trg_05_record_owner on public.schedule_tasks;
--   drop trigger if exists trg_record_shares_cleanup on public.inspections;
--   drop trigger if exists trg_record_shares_cleanup on public.maintenance_jobs;
--   drop trigger if exists trg_record_shares_cleanup on public.work_orders;
--   drop trigger if exists trg_record_shares_cleanup on public.schedule_tasks;
--   drop table if exists public.record_shares;
--   drop function if exists public.company_member_names();
--   drop function if exists public.set_record_owner(text, uuid, uuid);
--   drop function if exists public.can_manage_record_shares(uuid, text, uuid);
--   drop function if exists public.can_edit_parent_record(uuid, text, text);
--   drop function if exists public.can_edit_record(uuid, text, uuid, uuid);
--   drop function if exists public.record_owner_of(text, uuid);
--   drop function if exists public.guard_record_owner();
--   drop function if exists public.cleanup_record_shares();
--   drop function if exists public.check_record_share();
--   drop function if exists public.audit_record_share_change();
--   alter table public.work_orders drop column if exists created_by;
--   alter table public.schedule_tasks drop column if exists created_by;
-- (inspections.created_by and maintenance_jobs.created_by existed before and
-- stay.)

begin;

-- ---------------------------------------------------------------------------
-- 1. Owner columns
-- ---------------------------------------------------------------------------
alter table public.inspections
  add column if not exists created_by uuid references auth.users(id) on delete set null;
alter table public.maintenance_jobs
  add column if not exists created_by uuid references auth.users(id) on delete set null;
alter table public.work_orders
  add column if not exists created_by uuid references auth.users(id) on delete set null;
alter table public.schedule_tasks
  add column if not exists created_by uuid references auth.users(id) on delete set null;

-- Covering indexes for the foreign keys (advisor: unindexed_foreign_keys).
create index if not exists idx_inspections_created_by
  on public.inspections (created_by) where created_by is not null;
create index if not exists idx_maintenance_jobs_created_by
  on public.maintenance_jobs (created_by) where created_by is not null;
create index if not exists idx_work_orders_created_by
  on public.work_orders (created_by) where created_by is not null;
create index if not exists idx_schedule_tasks_created_by
  on public.schedule_tasks (created_by) where created_by is not null;

-- ---------------------------------------------------------------------------
-- 2. Look-up used by the helpers: tenant and owner of one record
-- ---------------------------------------------------------------------------
-- Internal. Not callable by signed-in users (the other SECURITY DEFINER
-- helpers call it as the function owner).
create or replace function public.record_owner_of(p_type text, p_id uuid)
returns table (tenant_id uuid, created_by uuid)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if p_id is null then
    return;
  end if;
  if p_type = 'inspection' then
    return query select r.tenant_id, r.created_by
      from public.inspections r where r.id = p_id;
  elsif p_type = 'maintenance' then
    return query select r.tenant_id, r.created_by
      from public.maintenance_jobs r where r.id = p_id;
  elsif p_type = 'work_order' then
    return query select r.tenant_id, r.created_by
      from public.work_orders r where r.id = p_id;
  elsif p_type = 'schedule_task' then
    -- schedule_tasks.tenant_id is text; only a canonical uuid can be judged.
    return query select r.tenant_id::uuid, r.created_by
      from public.schedule_tasks r
     where r.id = p_id
       and r.tenant_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  end if;
end;
$$;

revoke all on function public.record_owner_of(text, uuid)
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. The one yes/no: may the caller change this record?
-- ---------------------------------------------------------------------------
-- p_created_by is passed in by the policy (the row's own created_by) so the
-- common case needs no extra read. p_record_id is used for the share and
-- assignee look-ups.
--
-- True when the caller is an ACTIVE member of p_tenant and any of:
--   * admin of the company
--   * created the record (p_created_by = caller)
--   * the record has no owner (p_created_by is null): legacy, unchanged
--   * a record_shares row names the caller for this record
--   * work orders / schedule tasks: the record is assigned to the caller
--     (an assignee is implicitly shared; see docs/record_ownership.md)
-- Role limits that exist elsewhere (apprentices cannot sign off or delete,
-- delete rules per table) are NOT decided here; policies and the app add them.
create or replace function public.can_edit_record(
  p_tenant uuid,
  p_type text,
  p_record_id uuid,
  p_created_by uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := (select auth.uid());
  v_role public.app_role;
begin
  if v_uid is null or p_tenant is null then
    return false;
  end if;

  select tm.role into v_role
    from public.tenant_members tm
   where tm.tenant_id = p_tenant and tm.user_id = v_uid and tm.is_active
   limit 1;
  if not found then
    return false;                       -- not an active member of the company
  end if;

  if v_role = 'admin' then
    return true;
  end if;
  if p_created_by is null or p_created_by = v_uid then
    return true;
  end if;

  if exists (
    select 1 from public.record_shares s
     where s.record_type = p_type
       and s.record_id = p_record_id
       and s.user_id = v_uid
  ) then
    return true;
  end if;

  if p_type = 'work_order' then
    return exists (
      select 1 from public.work_orders w
       where w.id = p_record_id and w.tenant_id = p_tenant
         and w.assigned_to_user_id = v_uid);
  elsif p_type = 'schedule_task' then
    return exists (
      select 1 from public.schedule_tasks t
       where t.id = p_record_id and lower(t.tenant_id) = p_tenant::text
         and t.assigned_to_user_id = v_uid::text);
  end if;

  return false;
end;
$$;

-- Child rows (parts used, attachments, material lines, nameplate, intervals)
-- are judged by their parent. p_parent_id is text because job_material_lines
-- keeps its job id as text; anything that is not a uuid, or a parent that is
-- not on the server yet (offline ordering), falls back to plain membership so
-- a sync is not blocked by arrival order. The parent must exist for a child to
-- be added where a foreign key requires it, so this is not a bypass.
create or replace function public.can_edit_parent_record(
  p_tenant uuid,
  p_type text,
  p_parent_id text
)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_id uuid;
  v_tenant uuid;
  v_owner uuid;
begin
  if p_parent_id is null
     or p_parent_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return public.is_tenant_member(p_tenant);
  end if;
  v_id := p_parent_id::uuid;

  select o.tenant_id, o.created_by into v_tenant, v_owner
    from public.record_owner_of(p_type, v_id) o;
  if not found or v_tenant is distinct from p_tenant then
    return public.is_tenant_member(p_tenant);
  end if;

  return public.can_edit_record(p_tenant, p_type, v_id, v_owner);
end;
$$;

-- Who may add or remove shares: an admin, or the record's creator. A legacy
-- record (no creator) can be shared by an admin only.
create or replace function public.can_manage_record_shares(
  p_tenant uuid,
  p_type text,
  p_record_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := (select auth.uid());
  v_tenant uuid;
  v_owner uuid;
begin
  if v_uid is null or p_tenant is null then
    return false;
  end if;
  if not public.is_tenant_member(p_tenant) then
    return false;
  end if;

  select o.tenant_id, o.created_by into v_tenant, v_owner
    from public.record_owner_of(p_type, p_record_id) o;
  if not found or v_tenant is distinct from p_tenant then
    return false;                       -- record unknown (not synced) or other company
  end if;

  return public.has_tenant_role(p_tenant, array['admin']::public.app_role[])
      or v_owner = v_uid;
end;
$$;

revoke all on function public.can_edit_record(uuid, text, uuid, uuid)
  from public, anon;
revoke all on function public.can_edit_parent_record(uuid, text, text)
  from public, anon;
revoke all on function public.can_manage_record_shares(uuid, text, uuid)
  from public, anon;
grant execute on function public.can_edit_record(uuid, text, uuid, uuid)
  to authenticated, service_role;
grant execute on function public.can_edit_parent_record(uuid, text, text)
  to authenticated, service_role;
grant execute on function public.can_manage_record_shares(uuid, text, uuid)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. record_shares
-- ---------------------------------------------------------------------------
create table if not exists public.record_shares (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  record_type text not null,
  record_id uuid not null,
  user_id uuid not null,
  granted_by uuid,
  created_at timestamptz not null default now(),
  primary key (record_type, record_id, user_id),
  constraint record_shares_type_valid check (
    record_type in ('inspection', 'maintenance', 'work_order', 'schedule_task'))
);

-- The primary key covers look-ups by record. These cover "what is shared with
-- me" and the company filter.
create index if not exists idx_record_shares_user
  on public.record_shares (user_id, record_type);
create index if not exists idx_record_shares_tenant
  on public.record_shares (tenant_id);

alter table public.record_shares enable row level security;
revoke all on public.record_shares from public;
revoke all on public.record_shares from anon;
grant select, insert, delete on public.record_shares to authenticated;

drop policy if exists record_shares_read on public.record_shares;
create policy record_shares_read on public.record_shares
  for select to authenticated
  using ((select public.is_tenant_member(tenant_id)));

drop policy if exists record_shares_insert on public.record_shares;
create policy record_shares_insert on public.record_shares
  for insert to authenticated
  with check (public.can_manage_record_shares(tenant_id, record_type, record_id));

drop policy if exists record_shares_delete on public.record_shares;
create policy record_shares_delete on public.record_shares
  for delete to authenticated
  using (public.can_manage_record_shares(tenant_id, record_type, record_id));

-- The company must be the record's company, the person must be an active
-- member of it, and granted_by is whoever signed in (not client supplied).
create or replace function public.check_record_share()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_tenant uuid;
  v_owner uuid;
begin
  select o.tenant_id, o.created_by into v_tenant, v_owner
    from public.record_owner_of(new.record_type, new.record_id) o;
  if not found then
    raise exception 'That record is not in the cloud yet.'
      using errcode = 'foreign_key_violation';
  end if;
  if v_tenant is distinct from new.tenant_id then
    raise exception 'That record belongs to another company.'
      using errcode = 'foreign_key_violation';
  end if;
  if not exists (
    select 1 from public.tenant_members tm
     where tm.tenant_id = new.tenant_id and tm.user_id = new.user_id
       and tm.is_active
  ) then
    raise exception 'That person is not an active member of this company.'
      using errcode = 'foreign_key_violation';
  end if;
  if auth.uid() is not null then
    new.granted_by := auth.uid();
  end if;
  return new;
end;
$$;

revoke all on function public.check_record_share()
  from public, anon, authenticated;

drop trigger if exists trg_record_shares_check on public.record_shares;
create trigger trg_record_shares_check
  before insert on public.record_shares
  for each row execute function public.check_record_share();

-- Shares go when the record goes (the table is polymorphic, so no foreign key).
create or replace function public.cleanup_record_shares()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_type text := case tg_table_name
    when 'inspections' then 'inspection'
    when 'maintenance_jobs' then 'maintenance'
    when 'work_orders' then 'work_order'
    when 'schedule_tasks' then 'schedule_task'
  end;
begin
  delete from public.record_shares s
   where s.record_type = v_type and s.record_id = old.id;
  return null;
end;
$$;

revoke all on function public.cleanup_record_shares()
  from public, anon, authenticated;

-- Audit (same pattern as member_divisions): who shared what with whom.
create or replace function public.audit_record_share_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_row public.record_shares;
  v_who text;
  v_noun text;
  v_summary text;
begin
  v_row := case when tg_op = 'DELETE' then old else new end;
  v_who := coalesce(
    (select nullif(up.display_name, '')
       from public.user_profiles up where up.user_id = v_row.user_id),
    v_row.user_id::text);
  v_noun := case v_row.record_type
    when 'inspection' then 'an inspection'
    when 'maintenance' then 'a maintenance job'
    when 'work_order' then 'a work order'
    else 'a schedule task'
  end;
  v_summary := case tg_op
    when 'INSERT' then 'Shared ' || v_noun || ' with ' || v_who
    else 'Stopped sharing ' || v_noun || ' with ' || v_who
  end;
  begin
    insert into public.audit_log (
      tenant_id, table_name, record_id, action, actor_user_id,
      old_data, new_data, summary
    ) values (
      v_row.tenant_id, 'record_shares',
      v_row.record_type || ':' || v_row.record_id || ':' || v_row.user_id,
      lower(tg_op), auth.uid(),
      case when tg_op = 'DELETE' then to_jsonb(old) end,
      case when tg_op = 'INSERT' then to_jsonb(new) end,
      left(v_summary, 500)
    );
  exception when others then
    raise warning 'audit_log write failed for record_shares: %', sqlerrm;
  end;
  return null;
end;
$$;

revoke all on function public.audit_record_share_change()
  from public, anon, authenticated;

drop trigger if exists trg_audit_record_shares on public.record_shares;
create trigger trg_audit_record_shares
  after insert or delete on public.record_shares
  for each row execute function public.audit_record_share_change();

-- ---------------------------------------------------------------------------
-- 5. Owner triggers on the four tables
-- ---------------------------------------------------------------------------
-- NOT security definer on purpose: auth.uid() is the caller either way, and the
-- only look-up needed (is the new owner a company member) uses a definer
-- helper that already exists. set_record_owner() raises a transaction-local
-- flag so that only it may fill in a legacy owner.
create or replace function public.guard_record_owner()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_claim boolean := coalesce(current_setting('voltcore.owner_claim', true), '') = 'on';
begin
  if tg_op = 'INSERT' then
    -- A signed-in caller is always the owner; a client cannot name someone else.
    if v_uid is not null then
      new.created_by := v_uid;
    end if;
    return new;
  end if;

  -- UPDATE: immutable, except NULL -> someone through set_record_owner(), or
  -- with no signed-in user (SQL editor / service role).
  if new.created_by is distinct from old.created_by then
    if old.created_by is null and (v_claim or v_uid is null) then
      return new;
    end if;
    new.created_by := old.created_by;
  end if;
  return new;
end;
$$;

revoke all on function public.guard_record_owner()
  from public, anon, authenticated;

do $$
declare
  t text;
begin
  foreach t in array array[
    'inspections', 'maintenance_jobs', 'work_orders', 'schedule_tasks'
  ]
  loop
    execute format('drop trigger if exists trg_05_record_owner on public.%I', t);
    execute format(
      'create trigger trg_05_record_owner before insert or update on public.%I '
      'for each row execute function public.guard_record_owner()', t);

    execute format('drop trigger if exists trg_record_shares_cleanup on public.%I', t);
    execute format(
      'create trigger trg_record_shares_cleanup after delete on public.%I '
      'for each row execute function public.cleanup_record_shares()', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 6. Admin: give a legacy record an owner
-- ---------------------------------------------------------------------------
-- Only an admin of the record's company; only when the record has no owner; the
-- new owner must be an active member. Audited. Returns true when it changed.
create or replace function public.set_record_owner(
  p_type text,
  p_record_id uuid,
  p_user uuid
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := (select auth.uid());
  v_tenant uuid;
  v_owner uuid;
  v_who text;
  v_changed int;
begin
  if v_uid is null then
    raise exception 'Sign in first.' using errcode = 'insufficient_privilege';
  end if;

  select o.tenant_id, o.created_by into v_tenant, v_owner
    from public.record_owner_of(p_type, p_record_id) o;
  if not found then
    raise exception 'That record is not in the cloud.' using errcode = 'no_data_found';
  end if;

  if not public.has_tenant_role(v_tenant, array['admin']::public.app_role[]) then
    raise exception 'Only an admin can set the owner.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_owner is not null then
    raise exception 'That record already has an owner.'
      using errcode = 'check_violation';
  end if;
  if not exists (
    select 1 from public.tenant_members tm
     where tm.tenant_id = v_tenant and tm.user_id = p_user and tm.is_active
  ) then
    raise exception 'That person is not an active member of this company.'
      using errcode = 'foreign_key_violation';
  end if;

  perform set_config('voltcore.owner_claim', 'on', true);
  if p_type = 'inspection' then
    update public.inspections set created_by = p_user where id = p_record_id;
  elsif p_type = 'maintenance' then
    update public.maintenance_jobs set created_by = p_user where id = p_record_id;
  elsif p_type = 'work_order' then
    update public.work_orders set created_by = p_user where id = p_record_id;
  else
    update public.schedule_tasks set created_by = p_user where id = p_record_id;
  end if;
  get diagnostics v_changed = row_count;
  perform set_config('voltcore.owner_claim', 'off', true);

  if v_changed > 0 then
    v_who := coalesce(
      (select nullif(up.display_name, '')
         from public.user_profiles up where up.user_id = p_user),
      p_user::text);
    begin
      insert into public.audit_log (
        tenant_id, table_name, record_id, action, actor_user_id, new_data, summary
      ) values (
        v_tenant, 'record_owner', p_type || ':' || p_record_id, 'update', v_uid,
        jsonb_build_object('created_by', p_user),
        left('Set the owner of ' || p_type || ' ' || p_record_id || ' to ' || v_who, 500)
      );
    exception when others then
      raise warning 'audit_log write failed for record_owner: %', sqlerrm;
    end;
  end if;
  return v_changed > 0;
end;
$$;

revoke all on function public.set_record_owner(text, uuid, uuid) from public, anon;
grant execute on function public.set_record_owner(text, uuid, uuid)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6b. Names of the people in my company (for "Created by ..." and Share access)
-- ---------------------------------------------------------------------------
-- user_profiles is readable only by its owner and by admins, so a technician
-- could not see who created a record or pick a colleague to share it with.
-- This returns ONLY user id and display name (no email, phone or role) of the
-- active members of companies the caller belongs to.
create or replace function public.company_member_names()
returns table (user_id uuid, display_name text)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select tm.user_id, coalesce(nullif(up.display_name, ''), '') as display_name
    from public.tenant_members tm
    left join public.user_profiles up on up.user_id = tm.user_id
   where tm.is_active
     and tm.tenant_id in (
       select m.tenant_id from public.tenant_members m
        where m.user_id = (select auth.uid()) and m.is_active);
$$;

revoke all on function public.company_member_names() from public, anon;
grant execute on function public.company_member_names() to authenticated;

-- ---------------------------------------------------------------------------
-- 7. Backfill: only where a real creator is already on file. Never guessed.
-- ---------------------------------------------------------------------------
-- work_orders: the database logged the signed-in user in work_order_events
-- ('created') when each work order was inserted. That is a stored fact. Used
-- only when that user belongs to the work order's company.
update public.work_orders w
   set created_by = e.actor_user_id
  from public.work_order_events e
 where w.created_by is null
   and e.work_order_id = w.id
   and e.tenant_id = w.tenant_id
   and e.event_type = 'created'
   and e.actor_user_id is not null
   and exists (
     select 1 from public.tenant_members tm
      where tm.tenant_id = w.tenant_id and tm.user_id = e.actor_user_id);

-- inspections / maintenance_jobs: created_by already existed but the app never
-- wrote it, and nothing else on file names a creator (updated_by is the LAST
-- editor, assigned_technician_user_id is an assignment, the payload holds only
-- the technician's typed NAME). Left NULL = legacy, by design.
-- schedule_tasks: no creator is stored anywhere. Left NULL = legacy.

-- Read-only report of the outcome (shows in the SQL editor results).
select 'inspections' as table_name,
       count(*) filter (where created_by is not null) as with_owner,
       count(*) filter (where created_by is null) as legacy_no_owner
  from public.inspections
union all
select 'maintenance_jobs',
       count(*) filter (where created_by is not null),
       count(*) filter (where created_by is null)
  from public.maintenance_jobs
union all
select 'work_orders',
       count(*) filter (where created_by is not null),
       count(*) filter (where created_by is null)
  from public.work_orders
union all
select 'schedule_tasks',
       count(*) filter (where created_by is not null),
       count(*) filter (where created_by is null)
  from public.schedule_tasks;

commit;

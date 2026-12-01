-- =====================================================================
-- Supervisors may reassign or reschedule schedule tasks they did not create,
-- and the creator is told when someone else changes who does a task or when.
--
-- Builds on 20261116100000_record_ownership.sql and
-- 20261116110000_record_ownership_policies.sql (run both first).
--
-- 1. public.can_reschedule_task(): the ownership rule (can_edit_record) OR an
--    active supervisor of the task's company. Used ONLY by the schedule_tasks
--    UPDATE policy. Deleting a task still needs can_edit_record, so a
--    supervisor can move someone else's task but not delete it.
-- 2. public.user_notifications: a small inbox, one row per message per person.
--    People can read and mark their own as read; nobody can insert directly
--    (rows are written by the trigger below, which runs as the table owner).
-- 3. A trigger on schedule_tasks: when the assignee, date or time changes and
--    the person who made the change is not the task's creator, the creator
--    gets a notification.
--
-- ROLLBACK (manual):
--   drop trigger if exists trg_schedule_task_notify on public.schedule_tasks;
--   drop function if exists public.notify_schedule_task_change();
--   drop table if exists public.user_notifications;
--   -- put the previous update policy back:
--   --   re-run the schedule_tasks_member_update block of
--   --   20261116110000_record_ownership_policies.sql
--   drop function if exists public.can_reschedule_task(uuid, uuid, uuid);
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. Who may change a task's assignee / date
-- ---------------------------------------------------------------------
create or replace function public.can_reschedule_task(
  p_tenant uuid,
  p_task_id uuid,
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
begin
  if v_uid is null or p_tenant is null then
    return false;
  end if;
  if public.can_edit_record(p_tenant, 'schedule_task', p_task_id, p_created_by) then
    return true;
  end if;
  return exists (
    select 1 from public.tenant_members tm
     where tm.tenant_id = p_tenant
       and tm.user_id = v_uid
       and tm.is_active
       and tm.role = 'supervisor');
end;
$$;

revoke all on function public.can_reschedule_task(uuid, uuid, uuid) from public, anon;
grant execute on function public.can_reschedule_task(uuid, uuid, uuid)
  to authenticated, service_role;

drop policy if exists schedule_tasks_member_update on public.schedule_tasks;
create policy schedule_tasks_member_update on public.schedule_tasks
  for update to authenticated
  using (
    case
      when tenant_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then public.can_reschedule_task(tenant_id::uuid, id, created_by)
      else false
    end
  )
  with check (
    case
      when tenant_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then public.can_reschedule_task(tenant_id::uuid, id, created_by)
      else false
    end
  );

-- ---------------------------------------------------------------------
-- 2. The inbox
-- ---------------------------------------------------------------------
create table if not exists public.user_notifications (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null,                 -- who the message is for
  kind text not null,                    -- e.g. 'task_rescheduled'
  title text not null,
  body text not null default '',
  record_type text,                      -- e.g. 'schedule_task'
  record_id text,
  actor_user_id uuid,                    -- who did it
  created_at timestamptz not null default now(),
  read_at timestamptz
);

create index if not exists idx_user_notifications_user
  on public.user_notifications (user_id, created_at desc);
create index if not exists idx_user_notifications_tenant
  on public.user_notifications (tenant_id);

alter table public.user_notifications enable row level security;
revoke all on public.user_notifications from public;
revoke all on public.user_notifications from anon;
grant select, update, delete on public.user_notifications to authenticated;

drop policy if exists user_notifications_read on public.user_notifications;
create policy user_notifications_read on public.user_notifications
  for select to authenticated
  using (user_id = (select auth.uid()));

-- Mark read: the owner may update their own rows (the app only sets read_at).
drop policy if exists user_notifications_update on public.user_notifications;
create policy user_notifications_update on public.user_notifications
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

drop policy if exists user_notifications_delete on public.user_notifications;
create policy user_notifications_delete on public.user_notifications
  for delete to authenticated
  using (user_id = (select auth.uid()));

-- Only read_at may change, whatever the client sends.
create or replace function public.user_notifications_lock_fields()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  new.id := old.id;
  new.tenant_id := old.tenant_id;
  new.user_id := old.user_id;
  new.kind := old.kind;
  new.title := old.title;
  new.body := old.body;
  new.record_type := old.record_type;
  new.record_id := old.record_id;
  new.actor_user_id := old.actor_user_id;
  new.created_at := old.created_at;
  return new;
end;
$$;

drop trigger if exists trg_user_notifications_lock on public.user_notifications;
create trigger trg_user_notifications_lock
  before update on public.user_notifications
  for each row execute function public.user_notifications_lock_fields();

-- ---------------------------------------------------------------------
-- 3. Tell the creator
-- ---------------------------------------------------------------------
create or replace function public.notify_schedule_task_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid := (select auth.uid());
  v_tenant uuid;
  v_actor_name text;
  v_assignee_name text;
  v_what text;
  v_title text;
begin
  -- Nobody signed in (service role, SQL editor): nothing to report.
  if v_actor is null or new.created_by is null or new.created_by = v_actor then
    return new;
  end if;

  if new.assigned_to_user_id is not distinct from old.assigned_to_user_id
     and new.scheduled_date is not distinct from old.scheduled_date
     and new.schedule_at is not distinct from old.schedule_at then
    return new;
  end if;

  if new.tenant_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return new;
  end if;
  v_tenant := new.tenant_id::uuid;

  select nullif(up.display_name, '') into v_actor_name
    from public.user_profiles up where up.user_id = v_actor;
  v_actor_name := coalesce(v_actor_name, 'Someone');

  v_what := '';
  if new.assigned_to_user_id is distinct from old.assigned_to_user_id then
    if coalesce(new.assigned_to_user_id, '') = '' then
      v_what := 'unassigned it';
    else
      begin
        select nullif(up.display_name, '') into v_assignee_name
          from public.user_profiles up
         where up.user_id = new.assigned_to_user_id::uuid;
      exception when others then
        v_assignee_name := null;
      end;
      v_what := 'assigned it to ' || coalesce(v_assignee_name, 'another person');
    end if;
  end if;
  if new.scheduled_date is distinct from old.scheduled_date
     or new.schedule_at is distinct from old.schedule_at then
    v_what := case when v_what = '' then '' else v_what || ' and ' end
              || 'moved it to '
              || to_char(coalesce(new.schedule_at, new.scheduled_date)
                         at time zone 'UTC', 'Mon DD, YYYY HH24:MI') || ' UTC';
  end if;

  v_title := case when coalesce(new.title, '') = '' then 'a task' else new.title end;

  insert into public.user_notifications
    (tenant_id, user_id, kind, title, body, record_type, record_id, actor_user_id)
  values
    (v_tenant, new.created_by, 'task_rescheduled',
     'Your task was changed',
     v_actor_name || ' ' || v_what || ': ' || v_title,
     'schedule_task', new.id::text, v_actor);

  return new;
end;
$$;

revoke all on function public.notify_schedule_task_change() from public, anon, authenticated;

drop trigger if exists trg_schedule_task_notify on public.schedule_tasks;
create trigger trg_schedule_task_notify
  after update on public.schedule_tasks
  for each row execute function public.notify_schedule_task_change();

commit;

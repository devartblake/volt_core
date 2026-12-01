-- =====================================================================
-- In-app updates: where the app finds and downloads a newer build.
--
-- 1. public.app_releases: one row per published build (version, build number,
--    SHA-256 of the APK, size, release notes, storage path).
-- 2. A PRIVATE storage bucket `app-releases` holding the APK files.
--    Only signed-in users can read; nobody can write from the app. The release
--    workflow (.github/workflows/release.yml) writes with the service role key.
--
-- The app checks this first and falls back to the GitHub release when Supabase
-- has nothing newer or cannot be reached.
--
-- ROLLBACK (manual):
--   drop policy if exists app_releases_files_read on storage.objects;
--   delete from storage.objects where bucket_id = 'app-releases';
--   delete from storage.buckets where id = 'app-releases';
--   drop table if exists public.app_releases;
-- =====================================================================

begin;

create table if not exists public.app_releases (
  id uuid primary key default gen_random_uuid(),
  version_name text not null,                 -- 0.9.1
  build_number integer not null unique,       -- 101 (what the app compares)
  platform text not null default 'android',
  sha256 text not null,                       -- hex digest of the APK
  size_bytes bigint,
  storage_path text not null,                 -- object path inside app-releases
  notes text not null default '',
  mandatory boolean not null default false,   -- reserved: force the update
  created_at timestamptz not null default now(),
  constraint app_releases_sha_hex check (sha256 ~ '^[0-9a-f]{64}$')
);

create index if not exists idx_app_releases_platform_build
  on public.app_releases (platform, build_number desc);

alter table public.app_releases enable row level security;
revoke all on public.app_releases from public, anon;
grant select on public.app_releases to authenticated;

drop policy if exists app_releases_read on public.app_releases;
create policy app_releases_read on public.app_releases
  for select to authenticated
  using (true);
-- No insert / update / delete policy: only the service role (the release
-- workflow) can publish, because it bypasses row level security.

insert into storage.buckets (id, name, public, file_size_limit)
values ('app-releases', 'app-releases', false, 314572800)   -- 300 MB
on conflict (id) do update set public = false;

drop policy if exists app_releases_files_read on storage.objects;
create policy app_releases_files_read on storage.objects
  for select to authenticated
  using (bucket_id = 'app-releases');

commit;

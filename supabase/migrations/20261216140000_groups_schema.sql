-- App Lab Groups schema, row-level security, and grants.
-- Apply with the other files in this folder, in filename order.
-- Clients cannot write points_ledger. Writes go through the RPCs in the next migration.

create extension if not exists pgcrypto;

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
end
$$;

create schema if not exists private;
revoke all on schema private from public;
revoke all on schema private from anon, authenticated;

alter default privileges in schema private revoke all on functions from public;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Config (one row). Numbers are the economy. Change them here, not in the UI.
-- ---------------------------------------------------------------------------

create table public.economy_config (
  id int primary key check (id = 1),
  signup_points int not null default 150 check (signup_points >= 0),
  list_cost int not null default 150 check (list_cost >= 0),
  finish_app_points int not null default 10 check (finish_app_points >= 0),
  feedback_points int not null default 2 check (feedback_points >= 0),
  tester_start_points int not null default 20 check (tester_start_points >= 0),
  tester_finish_points int not null default 30 check (tester_finish_points >= 0),
  invite_points int not null default 50 check (invite_points >= 0),
  invite_monthly_cap int not null default 2 check (invite_monthly_cap >= 0),
  quick_test_points int not null default 15 check (quick_test_points >= 0),
  quick_test_daily_cap int not null default 1 check (quick_test_daily_cap >= 0),
  quick_test_period_cap int not null default 4 check (quick_test_period_cap >= 0),
  quick_test_period_days int not null default 14 check (quick_test_period_days > 0),
  quick_test_min_seconds int not null default 180 check (quick_test_min_seconds >= 0),
  verified_min_seconds int not null default 30 check (verified_min_seconds >= 0),
  group_min int not null default 13 check (group_min >= 2),
  group_max int not null default 15 check (group_max >= group_min),
  group_days int not null default 14 check (group_days > 0),
  warn_after_missed int not null default 1 check (warn_after_missed >= 1),
  inactive_after_missed int not null default 2 check (inactive_after_missed >= 1),
  remove_after_missed int not null default 3 check (remove_after_missed >= 1),
  kofi_url text not null default 'https://ko-fi.com/PLACEHOLDER',
  constraint economy_group_size check (group_max >= group_min)
);

insert into public.economy_config (id) values (1);

-- ---------------------------------------------------------------------------
-- Profiles and invite codes
-- ---------------------------------------------------------------------------

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  display_name text not null default '',
  play_email text,
  is_admin boolean not null default false,
  age_confirmed_at timestamptz,
  reminders_enabled boolean not null default true,
  play_email_flagged boolean not null default false,
  created_at timestamptz not null default now()
);

create index profiles_play_email_idx on public.profiles (play_email);

create table public.invite_codes (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  code text not null unique check (code ~ '^[a-z0-9]{8,20}$'),
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Apps
-- ---------------------------------------------------------------------------

create table public.apps (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid references public.profiles (id) on delete set null,
  name text not null,
  package_name text not null,
  opt_in_url text not null,
  google_group_url text not null,
  description text not null default '',
  test_notes text not null default '',
  checklist jsonb not null default '{"added_group":false,"countries":false,"rolled_out":false,"sent_for_review":false}'::jsonb,
  status text not null default 'draft' check (status in (
    'draft', 'submitted', 'approved', 'changes_requested', 'rejected', 'paused'
  )),
  reviewed_by uuid references public.profiles (id) on delete set null,
  reviewed_at timestamptz,
  review_note text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index apps_owner_idx on public.apps (owner_id);
create index apps_status_idx on public.apps (status);

-- ---------------------------------------------------------------------------
-- Groups, queue, assignments, check-ins, feedback
-- ---------------------------------------------------------------------------

create table public.groups (
  id uuid primary key default gen_random_uuid(),
  status text not null default 'forming' check (status in ('forming', 'running', 'finished', 'cancelled')),
  start_date date,
  end_date date,
  started_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz not null default now()
);

create table public.group_members (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  app_id uuid references public.apps (id) on delete set null,
  status text not null default 'active' check (status in ('active', 'warned', 'inactive', 'removed', 'left')),
  missed_streak int not null default 0 check (missed_streak >= 0),
  joined_at timestamptz not null default now(),
  left_at timestamptz,
  unique (group_id, user_id)
);

create unique index group_members_one_open on public.group_members (user_id)
  where status in ('active', 'warned', 'inactive');

create unique index group_members_one_live_app on public.group_members (app_id)
  where app_id is not null and status in ('active', 'warned', 'inactive');

create index group_members_group_idx on public.group_members (group_id);

create table public.queue_entries (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  app_id uuid references public.apps (id) on delete set null,
  group_id uuid references public.groups (id) on delete set null,
  status text not null default 'waiting' check (status in ('waiting', 'placed', 'left', 'refunded')),
  created_at timestamptz not null default now()
);

create unique index queue_one_waiting on public.queue_entries (user_id) where status = 'waiting';
create index queue_waiting_idx on public.queue_entries (status, created_at);

create table public.assignments (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups (id) on delete cascade,
  tester_id uuid not null references public.profiles (id) on delete cascade,
  app_id uuid not null references public.apps (id) on delete cascade,
  unique (group_id, tester_id, app_id)
);

create index assignments_tester_idx on public.assignments (tester_id);
create index assignments_app_idx on public.assignments (app_id);
create index assignments_group_idx on public.assignments (group_id);

create table public.checkins (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null references public.assignments (id) on delete cascade,
  day date not null,
  source text not null check (source in ('web', 'android')),
  verified boolean not null default false,
  foreground_seconds int check (foreground_seconds is null or foreground_seconds >= 0),
  installed boolean,
  usage_access_granted boolean,
  created_at timestamptz not null default now(),
  unique (assignment_id, day)
);

create index checkins_day_idx on public.checkins (day);

create table public.feedback (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null references public.assignments (id) on delete cascade,
  kind text not null check (kind in ('bug', 'usability', 'idea', 'broken')),
  body text not null,
  device_model text not null default '',
  android_version text not null default '',
  status text not null default 'new' check (status in ('new', 'approved', 'rejected')),
  points_awarded boolean not null default false,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create index feedback_assignment_idx on public.feedback (assignment_id, created_at desc);

create table public.change_log (
  id uuid primary key default gen_random_uuid(),
  app_id uuid not null references public.apps (id) on delete cascade,
  body text not null,
  created_at timestamptz not null default now()
);

create index change_log_app_idx on public.change_log (app_id, created_at desc);

-- ---------------------------------------------------------------------------
-- Points. Append-only. No client insert, update, or delete grants.
-- ---------------------------------------------------------------------------

create table public.points_ledger (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  delta int not null check (delta <> 0),
  reason text not null check (reason in (
    'signup', 'list_app', 'list_refund', 'finish_app', 'feedback',
    'tester_start', 'tester_finish', 'invite_inviter', 'invite_invitee',
    'quick_test', 'admin_adjustment', 'invite_reversal'
  )),
  ref_table text not null,
  ref_id uuid not null,
  note text not null default '',
  created_at timestamptz not null default now(),
  unique (user_id, reason, ref_table, ref_id)
);

create index points_ledger_user_idx on public.points_ledger (user_id, created_at desc);

create view public.my_balance
with (security_invoker = true) as
select user_id, coalesce(sum(delta), 0)::int as balance
from public.points_ledger
group by user_id;

-- ---------------------------------------------------------------------------
-- Reports, outcomes, invites, quick tests, deletion requests
-- ---------------------------------------------------------------------------

create table public.reports (
  id uuid primary key default gen_random_uuid(),
  app_id uuid not null references public.apps (id) on delete cascade,
  group_id uuid references public.groups (id) on delete set null,
  draft_json jsonb,
  edited_json jsonb,
  generated_at timestamptz,
  updated_at timestamptz not null default now(),
  unique (app_id, group_id)
);

create table public.outcomes (
  app_id uuid primary key references public.apps (id) on delete cascade,
  group_id uuid references public.groups (id) on delete set null,
  result text not null check (result in ('approved', 'more_testing', 'rejected')),
  note text not null default '',
  applied_at timestamptz not null default now()
);

create table public.invites (
  id uuid primary key default gen_random_uuid(),
  inviter_id uuid not null references public.profiles (id) on delete cascade,
  invitee_id uuid unique references public.profiles (id) on delete set null,
  code text not null,
  status text not null default 'pending' check (status in (
    'pending', 'paid', 'invitee_only', 'blocked', 'reversed'
  )),
  inviter_paid boolean not null default false,
  invitee_paid boolean not null default false,
  created_at timestamptz not null default now(),
  paid_at timestamptz
);

create index invites_inviter_idx on public.invites (inviter_id, paid_at);

create table public.quick_tests (
  id uuid primary key default gen_random_uuid(),
  tester_id uuid not null references public.profiles (id) on delete cascade,
  app_id uuid not null references public.apps (id) on delete cascade,
  report text not null,
  device_model text not null default '',
  android_version text not null default '',
  foreground_seconds int check (foreground_seconds is null or foreground_seconds >= 0),
  usage_access_granted boolean not null default false,
  verified boolean not null default false,
  status text not null default 'submitted' check (status in ('submitted', 'approved', 'rejected')),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz
);

create index quick_tests_tester_idx on public.quick_tests (tester_id, submitted_at desc);
create index quick_tests_app_idx on public.quick_tests (app_id, status);

create table public.deletion_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles (id) on delete set null,
  email text not null,
  note text not null default '',
  requested_at timestamptz not null default now(),
  completed_at timestamptz
);

-- ---------------------------------------------------------------------------
-- Helpers used by policies (security definer so the is_admin read does not recurse)
-- ---------------------------------------------------------------------------

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select p.is_admin from public.profiles p where p.id = auth.uid()),
    false
  );
$$;

-- Security definer on purpose: policies must not query each other, or Postgres
-- reports infinite recursion. These helpers bypass RLS and return a boolean only.
create or replace function public.owns_app(p_app uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.apps ap
    where ap.id = p_app and ap.owner_id = auth.uid()
  );
$$;

create or replace function public.in_group(p_group uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.group_members gm
    where gm.group_id = p_group and gm.user_id = auth.uid()
  );
$$;

create or replace function public.tests_app(p_app uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.assignments a
    where a.app_id = p_app and a.tester_id = auth.uid()
  );
$$;

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_code text;
  attempt int := 0;
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(
      nullif(new.raw_user_meta_data->>'full_name', ''),
      nullif(new.raw_user_meta_data->>'name', ''),
      ''
    )
  )
  on conflict (id) do nothing;

  loop
    attempt := attempt + 1;
    new_code := substr(md5(new.id::text || attempt::text), 1, 12);
    begin
      insert into public.invite_codes (user_id, code)
      values (new.id, new_code);
      exit;
    exception
      when unique_violation then
        if attempt >= 5 then
          raise;
        end if;
    end;
  end loop;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.flag_duplicate_play_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.play_email is null or btrim(new.play_email) = '' then
    new.play_email := null;
    new.play_email_flagged := false;
    return new;
  end if;
  new.play_email := lower(btrim(new.play_email));
  if current_setting('applab.flagging', true) = '1' then
    return new;
  end if;
  perform set_config('applab.flagging', '1', true);
  new.play_email_flagged := exists (
    select 1 from public.profiles p
    where p.id <> new.id and p.play_email = new.play_email
  );
  if new.play_email_flagged then
    update public.profiles
    set play_email_flagged = true
    where play_email = new.play_email
      and id <> new.id
      and play_email_flagged = false;
  end if;
  perform set_config('applab.flagging', '0', true);
  return new;
end;
$$;

drop trigger if exists profiles_flag_play_email on public.profiles;
create trigger profiles_flag_play_email
  before insert or update of play_email on public.profiles
  for each row execute function public.flag_duplicate_play_email();

create or replace function public.guard_app_update()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if current_setting('applab.system', true) = '1' or public.is_admin() then
    new.updated_at := pg_catalog.now();
    return new;
  end if;
  if new.owner_id is distinct from old.owner_id
     or new.status is distinct from old.status
     or new.reviewed_by is distinct from old.reviewed_by
     or new.reviewed_at is distinct from old.reviewed_at
     or new.review_note is distinct from old.review_note
  then
    raise exception 'only an admin can change review status';
  end if;
  if old.status not in ('draft', 'changes_requested') then
    raise exception 'this app can no longer be edited';
  end if;
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists apps_guard_update on public.apps;
create trigger apps_guard_update
  before update on public.apps
  for each row execute function public.guard_app_update();

-- ---------------------------------------------------------------------------
-- RLS
-- ---------------------------------------------------------------------------

alter table public.economy_config enable row level security;
alter table public.profiles enable row level security;
alter table public.invite_codes enable row level security;
alter table public.apps enable row level security;
alter table public.groups enable row level security;
alter table public.group_members enable row level security;
alter table public.queue_entries enable row level security;
alter table public.assignments enable row level security;
alter table public.checkins enable row level security;
alter table public.feedback enable row level security;
alter table public.change_log enable row level security;
alter table public.points_ledger enable row level security;
alter table public.reports enable row level security;
alter table public.outcomes enable row level security;
alter table public.invites enable row level security;
alter table public.quick_tests enable row level security;
alter table public.deletion_requests enable row level security;

alter table public.economy_config force row level security;
alter table public.profiles force row level security;
alter table public.invite_codes force row level security;
alter table public.apps force row level security;
alter table public.groups force row level security;
alter table public.group_members force row level security;
alter table public.queue_entries force row level security;
alter table public.assignments force row level security;
alter table public.checkins force row level security;
alter table public.feedback force row level security;
alter table public.change_log force row level security;
alter table public.points_ledger force row level security;
alter table public.reports force row level security;
alter table public.outcomes force row level security;
alter table public.invites force row level security;
alter table public.quick_tests force row level security;
alter table public.deletion_requests force row level security;

create policy economy_read on public.economy_config
  for select to anon, authenticated
  using (true);

create policy profiles_select on public.profiles
  for select to authenticated
  using (
    id = (select auth.uid())
    or public.is_admin()
    or exists (
      select 1
      from public.assignments a
      join public.apps ap on ap.id = a.app_id
      where a.tester_id = profiles.id
        and ap.owner_id = (select auth.uid())
    )
  );

create policy profiles_update on public.profiles
  for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()) and is_admin = (select p.is_admin from public.profiles p where p.id = (select auth.uid())));

create policy invite_codes_select on public.invite_codes
  for select to authenticated
  using (user_id = (select auth.uid()) or public.is_admin());

create policy apps_select on public.apps
  for select to authenticated
  using (
    owner_id = (select auth.uid())
    or public.is_admin()
    or status = 'approved'
    or public.tests_app(id)
  );

create policy apps_insert on public.apps
  for insert to authenticated
  with check (owner_id = (select auth.uid()) and status = 'draft');

create policy apps_update on public.apps
  for update to authenticated
  using (owner_id = (select auth.uid()) or public.is_admin())
  with check (owner_id = (select auth.uid()) or public.is_admin());

create policy apps_delete on public.apps
  for delete to authenticated
  using (owner_id = (select auth.uid()) and status in ('draft', 'rejected'));

create policy groups_select on public.groups
  for select to authenticated
  using (
    public.is_admin()
    or public.in_group(id)
    or exists (
      select 1 from public.group_members m
      where m.group_id = groups.id and public.owns_app(m.app_id)
    )
  );

create policy members_select on public.group_members
  for select to authenticated
  using (
    user_id = (select auth.uid())
    or public.is_admin()
    or public.in_group(group_id)
    or public.owns_app(app_id)
  );

create policy queue_select on public.queue_entries
  for select to authenticated
  using (user_id = (select auth.uid()) or public.is_admin());

create policy assignments_select on public.assignments
  for select to authenticated
  using (
    tester_id = (select auth.uid())
    or public.is_admin()
    or public.owns_app(app_id)
  );

create policy checkins_select on public.checkins
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.assignments a
      where a.id = checkins.assignment_id
        and (
          a.tester_id = (select auth.uid())
          or exists (
            select 1 from public.apps ap
            where ap.id = a.app_id and ap.owner_id = (select auth.uid())
          )
        )
    )
  );

create policy feedback_select on public.feedback
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1
      from public.assignments a
      left join public.apps ap on ap.id = a.app_id
      where a.id = feedback.assignment_id
        and (a.tester_id = (select auth.uid()) or ap.owner_id = (select auth.uid()))
    )
  );

create policy changelog_select on public.change_log
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.apps ap
      where ap.id = change_log.app_id and ap.owner_id = (select auth.uid())
    )
    or exists (
      select 1 from public.assignments a
      where a.app_id = change_log.app_id and a.tester_id = (select auth.uid())
    )
  );

create policy changelog_insert on public.change_log
  for insert to authenticated
  with check (
    exists (
      select 1 from public.apps ap
      where ap.id = change_log.app_id and ap.owner_id = (select auth.uid())
    )
  );

create policy ledger_select on public.points_ledger
  for select to authenticated
  using (user_id = (select auth.uid()) or public.is_admin());

create policy reports_select on public.reports
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.apps ap
      where ap.id = reports.app_id and ap.owner_id = (select auth.uid())
    )
  );

create policy outcomes_select on public.outcomes
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.apps ap
      where ap.id = outcomes.app_id and ap.owner_id = (select auth.uid())
    )
  );

create policy invites_select on public.invites
  for select to authenticated
  using (
    inviter_id = (select auth.uid())
    or invitee_id = (select auth.uid())
    or public.is_admin()
  );

create policy quick_select on public.quick_tests
  for select to authenticated
  using (
    tester_id = (select auth.uid())
    or public.is_admin()
    or exists (
      select 1 from public.apps ap
      where ap.id = quick_tests.app_id and ap.owner_id = (select auth.uid())
    )
  );

create policy deletion_select on public.deletion_requests
  for select to authenticated
  using (public.is_admin() or user_id = (select auth.uid()));

-- ---------------------------------------------------------------------------
-- Grants. Points, check-ins, and status changes have no client write grant.
-- ---------------------------------------------------------------------------

grant usage on schema public to anon, authenticated;

grant select on public.economy_config to anon, authenticated;
grant select on public.my_balance to authenticated;

grant select on public.profiles to authenticated;
grant update (display_name, play_email, reminders_enabled) on public.profiles to authenticated;

grant select on public.invite_codes to authenticated;

grant select, insert, delete on public.apps to authenticated;
grant update (
  name, package_name, opt_in_url, google_group_url, description, test_notes, checklist
) on public.apps to authenticated;
grant select on public.groups to authenticated;
grant select on public.group_members to authenticated;
grant select on public.queue_entries to authenticated;
grant select on public.assignments to authenticated;
grant select on public.checkins to authenticated;
grant select on public.feedback to authenticated;
grant select, insert on public.change_log to authenticated;
grant select on public.points_ledger to authenticated;
grant select on public.reports to authenticated;
grant select on public.outcomes to authenticated;
grant select on public.invites to authenticated;
grant select on public.quick_tests to authenticated;
grant select on public.deletion_requests to authenticated;

revoke all on public.points_ledger from anon, authenticated;
grant select on public.points_ledger to authenticated;

revoke insert, update, delete on public.checkins from anon, authenticated;
revoke insert, update, delete on public.feedback from anon, authenticated;
revoke insert, update, delete on public.groups from anon, authenticated;
revoke insert, update, delete on public.group_members from anon, authenticated;
revoke insert, update, delete on public.assignments from anon, authenticated;
revoke insert, update, delete on public.queue_entries from anon, authenticated;
revoke insert, update, delete on public.points_ledger from anon, authenticated;
revoke insert, update, delete on public.invites from anon, authenticated;
revoke insert, update, delete on public.quick_tests from anon, authenticated;
revoke insert, update, delete on public.reports from anon, authenticated;
revoke insert, update, delete on public.outcomes from anon, authenticated;
revoke insert, update, delete on public.deletion_requests from anon, authenticated;
revoke insert, update, delete on public.economy_config from anon, authenticated;
revoke insert, update, delete on public.invite_codes from anon, authenticated;

revoke all on function public.is_admin() from public, anon;
revoke all on function public.owns_app(uuid) from public, anon;
revoke all on function public.in_group(uuid) from public, anon;
revoke all on function public.tests_app(uuid) from public, anon;
grant execute on function public.is_admin() to authenticated;
grant execute on function public.owns_app(uuid) to authenticated;
grant execute on function public.in_group(uuid) to authenticated;
grant execute on function public.tests_app(uuid) to authenticated;

revoke all on function public.handle_new_user() from public, anon, authenticated;
revoke all on function public.flag_duplicate_play_email() from public, anon, authenticated;
revoke all on function public.guard_app_update() from public, anon, authenticated;

-- App Lab Groups RPCs. Every points change goes through private.add_points.
-- These functions run as the owner and check auth.uid() themselves.

create or replace function private.begin_system()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform set_config('applab.system', '1', true);
end;
$$;

create or replace function private.require_user()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'sign_in_required';
  end if;
  return uid;
end;
$$;

create or replace function private.require_ready()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  row public.profiles%rowtype;
begin
  select * into row from public.profiles where id = uid;
  if row.id is null then
    raise exception 'profile_missing';
  end if;
  if row.age_confirmed_at is null then
    raise exception 'confirm_you_are_18';
  end if;
  if row.play_email is null then
    raise exception 'play_email_required';
  end if;
  return uid;
end;
$$;

create or replace function private.contains_review_ask(p_text text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(p_text, '') ~* '(play store|google play).{0,80}(rating|review)|leave (me |us )?(a |an )?(rating|review)|[0-9][- ]?stars|five stars|rate (this|my) app|in exchange for (a )?(rating|review)';
$$;

create or replace function private.add_points(
  p_user uuid,
  p_delta int,
  p_reason text,
  p_ref_table text,
  p_ref_id uuid,
  p_note text default ''
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  bal int;
  inserted int;
begin
  if p_delta = 0 or p_user is null or p_ref_id is null then
    return false;
  end if;
  perform pg_catalog.pg_advisory_xact_lock(8242, pg_catalog.hashtext(p_user::text));
  if p_delta < 0 then
    select coalesce(sum(delta), 0) into bal
    from public.points_ledger
    where user_id = p_user;
    if bal + p_delta < 0 then
      raise exception 'not_enough_points';
    end if;
  end if;
  insert into public.points_ledger (user_id, delta, reason, ref_table, ref_id, note)
  values (p_user, p_delta, p_reason, p_ref_table, p_ref_id, coalesce(p_note, ''))
  on conflict (user_id, reason, ref_table, ref_id) do nothing;
  get diagnostics inserted = row_count;
  return inserted > 0;
end;
$$;

create or replace function private.utc_today()
returns date
language sql
stable
set search_path = ''
as $$
  select (timezone('utc', pg_catalog.now()))::date;
$$;

create or replace function private.refund_queue(p_queue uuid, p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  paid int;
begin
  select -delta into paid
  from public.points_ledger
  where user_id = p_user
    and reason = 'list_app'
    and ref_table = 'queue_entries'
    and ref_id = p_queue;
  if paid is not null and paid > 0 then
    perform private.add_points(p_user, paid, 'list_refund', 'queue_entries', p_queue, '');
  end if;
end;
$$;

create or replace function private.assignment_complete(p_assignment uuid, p_days int)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.assignments a
    join public.apps ap on ap.id = a.app_id
    where a.id = p_assignment
      and (
        ap.status = 'paused'
        or (select count(*) from public.checkins c where c.assignment_id = a.id) >= p_days
      )
  );
$$;

create or replace function private.member_finished_group(p_user uuid, p_group uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.group_members gm
    join public.groups g on g.id = gm.group_id
    where gm.user_id = p_user
      and gm.group_id = p_group
      and g.status = 'finished'
      and gm.status in ('active', 'warned', 'inactive')
      and not exists (
        select 1
        from public.assignments a
        where a.group_id = gm.group_id
          and a.tester_id = gm.user_id
          and not private.assignment_complete(a.id, (g.end_date - g.start_date + 1))
      )
      and exists (
        select 1 from public.assignments a
        where a.group_id = gm.group_id and a.tester_id = gm.user_id
      )
  );
$$;

create or replace function private.start_group(p_group uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  cfg public.economy_config%rowtype;
  active_count int;
  app_count int;
  today date := private.utc_today();
  member record;
begin
  perform pg_catalog.pg_advisory_xact_lock(8242001);
  select * into cfg from public.economy_config where id = 1;
  if not exists (select 1 from public.groups where id = p_group and status = 'forming') then
    raise exception 'group_not_forming';
  end if;
  select count(*) into active_count
  from public.group_members
  where group_id = p_group and status = 'active';
  select count(*) into app_count
  from public.group_members
  where group_id = p_group and status = 'active' and app_id is not null;
  if active_count < cfg.group_min or active_count > cfg.group_max then
    raise exception 'group_size';
  end if;
  if app_count < 1 then
    raise exception 'group_needs_an_app';
  end if;

  update public.groups
  set status = 'running',
      start_date = today,
      end_date = today + (cfg.group_days - 1),
      started_at = pg_catalog.now()
  where id = p_group;

  insert into public.assignments (group_id, tester_id, app_id)
  select m.group_id, m.user_id, other.app_id
  from public.group_members m
  join public.group_members other
    on other.group_id = m.group_id
   and other.status = 'active'
   and other.app_id is not null
   and other.user_id <> m.user_id
  where m.group_id = p_group
    and m.status = 'active';

  for member in
    select id, user_id
    from public.group_members
    where group_id = p_group and status = 'active' and app_id is null
  loop
    perform private.add_points(
      member.user_id, cfg.tester_start_points, 'tester_start', 'group_members', member.id, ''
    );
  end loop;
end;
$$;

create or replace function private.try_fill_groups()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  cfg public.economy_config%rowtype;
  g_id uuid;
  room int;
  waiting int;
  active_count int;
  entry record;
  guard int := 0;
begin
  perform pg_catalog.pg_advisory_xact_lock(8242001);
  select * into cfg from public.economy_config where id = 1;

  loop
    guard := guard + 1;
    if guard > 10 then
      exit;
    end if;

    select id into g_id
    from public.groups
    where status = 'forming'
    order by created_at
    limit 1;

    if g_id is null then
      select count(*) into waiting from public.queue_entries where status = 'waiting';
      if waiting < cfg.group_min then
        exit;
      end if;
      insert into public.groups (status) values ('forming') returning id into g_id;
      room := cfg.group_max;
    else
      select cfg.group_max - count(*) into room
      from public.group_members
      where group_id = g_id and status = 'active';
      if room <= 0 then
        perform private.start_group(g_id);
        continue;
      end if;
    end if;

    for entry in
      select q.*
      from public.queue_entries q
      left join public.apps a on a.id = q.app_id
      where q.status = 'waiting'
      order by case when q.app_id is null then 1 else 0 end,
               coalesce(a.reviewed_at, q.created_at),
               q.created_at
      limit room
    loop
      insert into public.group_members (group_id, user_id, app_id, status)
      values (g_id, entry.user_id, entry.app_id, 'active');
      update public.queue_entries
      set status = 'placed', group_id = g_id
      where id = entry.id;
    end loop;

    select count(*) into active_count
    from public.group_members
    where group_id = g_id and status = 'active';

    if active_count >= cfg.group_max then
      perform private.start_group(g_id);
    else
      exit;
    end if;
  end loop;
end;
$$;

create or replace function private.close_finished_groups()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  cfg public.economy_config%rowtype;
  g record;
  member record;
  task record;
  days int;
begin
  select * into cfg from public.economy_config where id = 1;
  for g in
    select *
    from public.groups
    where status = 'running'
      and end_date < private.utc_today()
    for update
  loop
    days := g.end_date - g.start_date + 1;
    update public.groups set status = 'finished', closed_at = pg_catalog.now() where id = g.id;

    for task in
      select a.id as assignment_id, a.tester_id, gm.status as member_status
      from public.assignments a
      join public.group_members gm
        on gm.group_id = a.group_id and gm.user_id = a.tester_id
      where a.group_id = g.id
    loop
      if task.member_status in ('removed', 'left') then
        continue;
      end if;
      if private.assignment_complete(task.assignment_id, days) then
        perform private.add_points(
          task.tester_id, cfg.finish_app_points, 'finish_app', 'assignments', task.assignment_id, ''
        );
      end if;
    end loop;

    for member in
      select gm.id, gm.user_id
      from public.group_members gm
      where gm.group_id = g.id
        and gm.app_id is null
        and gm.status in ('active', 'warned', 'inactive')
        and private.member_finished_group(gm.user_id, g.id)
    loop
      perform private.add_points(
        member.user_id, cfg.tester_finish_points, 'tester_finish', 'group_members', member.id, ''
      );
    end loop;
  end loop;
end;
$$;

create or replace function private.mark_missed_days()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  cfg public.economy_config%rowtype;
  member record;
  yesterday date := private.utc_today() - 1;
  cursor_day date;
  streak int;
  missed boolean;
begin
  select * into cfg from public.economy_config where id = 1;
  for member in
    select gm.id, gm.group_id, gm.user_id, gm.status, g.start_date, g.end_date
    from public.group_members gm
    join public.groups g on g.id = gm.group_id
    where g.status = 'running'
      and gm.status in ('active', 'warned', 'inactive')
      and g.start_date is not null
  loop
    streak := 0;
    cursor_day := least(yesterday, member.end_date);
    while cursor_day >= member.start_date loop
      select exists (
        select 1
        from public.assignments a
        join public.apps ap on ap.id = a.app_id
        where a.group_id = member.group_id
          and a.tester_id = member.user_id
          and ap.status <> 'paused'
          and not exists (
            select 1 from public.checkins c
            where c.assignment_id = a.id and c.day = cursor_day
          )
          and not exists (
            select 1 from public.feedback f
            where f.assignment_id = a.id
              and f.kind = 'broken'
              and (f.created_at at time zone 'utc')::date = cursor_day
          )
      ) into missed;
      exit when not missed;
      streak := streak + 1;
      cursor_day := cursor_day - 1;
    end loop;

    if streak >= cfg.remove_after_missed then
      update public.group_members
      set status = 'removed', missed_streak = streak, left_at = coalesce(left_at, pg_catalog.now())
      where id = member.id;
    elsif streak >= cfg.inactive_after_missed then
      update public.group_members
      set status = 'inactive', missed_streak = streak
      where id = member.id;
    elsif streak >= cfg.warn_after_missed then
      update public.group_members
      set status = 'warned', missed_streak = streak
      where id = member.id;
    else
      update public.group_members
      set status = 'active', missed_streak = 0
      where id = member.id;
    end if;
  end loop;
end;
$$;

create or replace function private.pay_invites()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  cfg public.economy_config%rowtype;
  inv record;
  inviter_email text;
  invitee_email text;
  paid_this_month int;
  month_start timestamptz;
begin
  select * into cfg from public.economy_config where id = 1;
  month_start := date_trunc('month', timezone('utc', pg_catalog.now()));
  for inv in
    select *
    from public.invites
    where status = 'pending'
    for update
  loop
    select play_email into inviter_email from public.profiles where id = inv.inviter_id;
    select play_email into invitee_email from public.profiles where id = inv.invitee_id;
    if inv.invitee_id is null
       or inviter_email is null
       or invitee_email is null
       or inviter_email = invitee_email
       or exists (
         select 1 from public.profiles p
         where p.id in (inv.inviter_id, inv.invitee_id) and p.play_email_flagged
       )
    then
      update public.invites set status = 'blocked' where id = inv.id;
      continue;
    end if;

    if not exists (
      select 1
      from public.groups g
      join public.group_members gm on gm.group_id = g.id
      where gm.user_id = inv.invitee_id
        and private.member_finished_group(inv.invitee_id, g.id)
    ) then
      continue;
    end if;

    if not inv.invitee_paid then
      perform private.add_points(
        inv.invitee_id, cfg.invite_points, 'invite_invitee', 'invites', inv.id, ''
      );
    end if;

    select count(*) into paid_this_month
    from public.invites
    where inviter_id = inv.inviter_id
      and inviter_paid
      and paid_at >= month_start
      and paid_at < month_start + interval '1 month';

    if paid_this_month < cfg.invite_monthly_cap then
      perform private.add_points(
        inv.inviter_id, cfg.invite_points, 'invite_inviter', 'invites', inv.id, ''
      );
      update public.invites
      set status = 'paid',
          invitee_paid = true,
          inviter_paid = true,
          paid_at = pg_catalog.now()
      where id = inv.id;
    else
      update public.invites
      set status = 'invitee_only',
          invitee_paid = true,
          inviter_paid = false,
          paid_at = pg_catalog.now()
      where id = inv.id;
    end if;
  end loop;
end;
$$;

create or replace function public.run_daily_maintenance()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.mark_missed_days();
  perform private.close_finished_groups();
  perform private.pay_invites();
  perform private.try_fill_groups();
end;
$$;

-- ---------------------------------------------------------------------------
-- Profile, apps, queue
-- ---------------------------------------------------------------------------

create or replace function public.save_profile(
  p_display_name text,
  p_play_email text,
  p_age_confirmed boolean,
  p_reminders boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  was timestamptz;
  cfg public.economy_config%rowtype;
  code text;
begin
  if p_display_name is null or char_length(btrim(p_display_name)) < 2 or char_length(btrim(p_display_name)) > 40 then
    raise exception 'display_name_length';
  end if;
  if private.contains_review_ask(p_display_name) then
    raise exception 'no_ratings_or_reviews';
  end if;
  if p_play_email is null or p_play_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'play_email_invalid';
  end if;
  select age_confirmed_at into was from public.profiles where id = uid;
  update public.profiles
  set display_name = btrim(p_display_name),
      play_email = lower(btrim(p_play_email)),
      reminders_enabled = coalesce(p_reminders, true)
  where id = uid;
  if coalesce(p_age_confirmed, false) and was is null then
    update public.profiles set age_confirmed_at = pg_catalog.now() where id = uid;
    select * into cfg from public.economy_config where id = 1;
    perform private.add_points(uid, cfg.signup_points, 'signup', 'profiles', uid, '');
  end if;
  select c.code into code from public.invite_codes c where c.user_id = uid;
  return jsonb_build_object(
    'id', uid,
    'display_name', (select display_name from public.profiles where id = uid),
    'play_email', (select play_email from public.profiles where id = uid),
    'age_confirmed', (select age_confirmed_at is not null from public.profiles where id = uid),
    'is_admin', public.is_admin(),
    'invite_code', code,
    'balance', coalesce((select sum(delta) from public.points_ledger where user_id = uid), 0)
  );
end;
$$;

create or replace function private.validate_app(
  p_name text,
  p_package_name text,
  p_opt_in_url text,
  p_google_group_url text,
  p_description text,
  p_test_notes text
)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_name is null or char_length(btrim(p_name)) < 2 or char_length(p_name) > 80 then
    raise exception 'app_name_length';
  end if;
  if p_package_name !~ '^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$' then
    raise exception 'package_name_invalid';
  end if;
  if p_opt_in_url !~ '^https://play\.google\.com/(apps/testing|store/apps/details)' then
    raise exception 'opt_in_url_invalid';
  end if;
  if p_google_group_url !~ '^https://groups\.google\.com/' then
    raise exception 'google_group_url_invalid';
  end if;
  if p_description is null or char_length(btrim(p_description)) < 20 or char_length(p_description) > 2000 then
    raise exception 'description_length';
  end if;
  if p_test_notes is null or char_length(btrim(p_test_notes)) < 10 or char_length(p_test_notes) > 2000 then
    raise exception 'test_notes_length';
  end if;
  if private.contains_review_ask(p_name || ' ' || p_description || ' ' || p_test_notes) then
    raise exception 'no_ratings_or_reviews';
  end if;
end;
$$;

create or replace function public.create_app(
  p_name text,
  p_package_name text,
  p_opt_in_url text,
  p_google_group_url text,
  p_description text,
  p_test_notes text,
  p_checklist jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_ready();
  new_id uuid;
begin
  perform private.validate_app(p_name, p_package_name, p_opt_in_url, p_google_group_url, p_description, p_test_notes);
  insert into public.apps (
    owner_id, name, package_name, opt_in_url, google_group_url, description, test_notes, checklist, status
  ) values (
    uid,
    btrim(p_name),
    btrim(p_package_name),
    btrim(p_opt_in_url),
    btrim(p_google_group_url),
    btrim(p_description),
    btrim(p_test_notes),
    jsonb_build_object(
      'added_group', coalesce((p_checklist->>'added_group')::boolean, false),
      'countries', coalesce((p_checklist->>'countries')::boolean, false),
      'rolled_out', coalesce((p_checklist->>'rolled_out')::boolean, false),
      'sent_for_review', coalesce((p_checklist->>'sent_for_review')::boolean, false)
    ),
    'draft'
  )
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.update_app(
  p_app_id uuid,
  p_name text,
  p_package_name text,
  p_opt_in_url text,
  p_google_group_url text,
  p_description text,
  p_test_notes text,
  p_checklist jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_ready();
begin
  perform private.validate_app(p_name, p_package_name, p_opt_in_url, p_google_group_url, p_description, p_test_notes);
  update public.apps
  set name = btrim(p_name),
      package_name = btrim(p_package_name),
      opt_in_url = btrim(p_opt_in_url),
      google_group_url = btrim(p_google_group_url),
      description = btrim(p_description),
      test_notes = btrim(p_test_notes),
      checklist = jsonb_build_object(
        'added_group', coalesce((p_checklist->>'added_group')::boolean, false),
        'countries', coalesce((p_checklist->>'countries')::boolean, false),
        'rolled_out', coalesce((p_checklist->>'rolled_out')::boolean, false),
        'sent_for_review', coalesce((p_checklist->>'sent_for_review')::boolean, false)
      ),
      updated_at = pg_catalog.now()
  where id = p_app_id
    and owner_id = uid
    and status in ('draft', 'changes_requested');
  if not found then
    raise exception 'app_not_editable';
  end if;
end;
$$;

create or replace function public.submit_app(p_app_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_ready();
  row public.apps%rowtype;
begin
  select * into row from public.apps where id = p_app_id and owner_id = uid;
  if row.id is null or row.status not in ('draft', 'changes_requested') then
    raise exception 'app_not_editable';
  end if;
  perform private.validate_app(row.name, row.package_name, row.opt_in_url, row.google_group_url, row.description, row.test_notes);
  if coalesce((row.checklist->>'added_group')::boolean, false) is not true
     or coalesce((row.checklist->>'countries')::boolean, false) is not true
     or coalesce((row.checklist->>'rolled_out')::boolean, false) is not true
     or coalesce((row.checklist->>'sent_for_review')::boolean, false) is not true
  then
    raise exception 'checklist_incomplete';
  end if;
  perform private.begin_system();
  update public.apps
  set status = 'submitted', updated_at = pg_catalog.now()
  where id = p_app_id;
end;
$$;

create or replace function public.admin_review_app(
  p_app_id uuid,
  p_decision text,
  p_note text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  row public.apps%rowtype;
begin
  if not public.is_admin() then
    raise exception 'admin_only';
  end if;
  if p_decision not in ('approved', 'changes_requested', 'rejected', 'paused') then
    raise exception 'bad_decision';
  end if;
  select * into row from public.apps where id = p_app_id;
  if row.id is null then
    raise exception 'app_not_found';
  end if;
  if p_decision = 'approved' and private.contains_review_ask(row.name || ' ' || row.description || ' ' || row.test_notes) then
    raise exception 'no_ratings_or_reviews';
  end if;
  perform private.begin_system();
  update public.apps
  set status = p_decision,
      reviewed_by = uid,
      reviewed_at = pg_catalog.now(),
      review_note = left(coalesce(p_note, ''), 1000),
      updated_at = pg_catalog.now()
  where id = p_app_id;
end;
$$;

create or replace function public.join_queue(p_app_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_ready();
  cfg public.economy_config%rowtype;
  qid uuid;
  app_owner uuid;
  app_status text;
begin
  perform pg_catalog.pg_advisory_xact_lock(8242001);
  if exists (
    select 1 from public.queue_entries where user_id = uid and status = 'waiting'
  ) or exists (
    select 1
    from public.group_members gm
    join public.groups g on g.id = gm.group_id
    where gm.user_id = uid
      and gm.status in ('active', 'warned', 'inactive')
      and g.status in ('forming', 'running')
  ) then
    raise exception 'already_queued';
  end if;

  if p_app_id is not null then
    select owner_id, status into app_owner, app_status from public.apps where id = p_app_id;
    if app_owner is distinct from uid or app_status is distinct from 'approved' then
      raise exception 'app_not_approved';
    end if;
    if exists (
      select 1
      from public.group_members gm
      join public.groups g on g.id = gm.group_id
      where gm.app_id = p_app_id
        and gm.status in ('active', 'warned', 'inactive')
        and g.status in ('forming', 'running')
    ) then
      raise exception 'app_already_in_group';
    end if;
  end if;

  insert into public.queue_entries (user_id, app_id, status)
  values (uid, p_app_id, 'waiting')
  returning id into qid;

  if p_app_id is not null then
    select * into cfg from public.economy_config where id = 1;
    perform private.add_points(uid, -cfg.list_cost, 'list_app', 'queue_entries', qid, '');
  end if;

  perform private.try_fill_groups();
  return qid;
end;
$$;

create or replace function public.leave_group()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  qid uuid;
  member public.group_members%rowtype;
  gstatus text;
begin
  perform pg_catalog.pg_advisory_xact_lock(8242001);
  select id into qid
  from public.queue_entries
  where user_id = uid and status = 'waiting'
  limit 1;
  if qid is not null then
    perform private.refund_queue(qid, uid);
    update public.queue_entries set status = 'refunded' where id = qid;
    return;
  end if;

  select gm.* into member
  from public.group_members gm
  join public.groups g on g.id = gm.group_id
  where gm.user_id = uid
    and gm.status in ('active', 'warned', 'inactive')
    and g.status in ('forming', 'running')
  limit 1;
  if member.id is null then
    raise exception 'not_in_a_group';
  end if;
  select status into gstatus from public.groups where id = member.group_id;

  update public.group_members
  set status = 'left', left_at = pg_catalog.now()
  where id = member.id;

  if gstatus = 'forming' then
    select id into qid
    from public.queue_entries
    where user_id = uid and group_id = member.group_id and status = 'placed'
    order by created_at desc
    limit 1;
    if qid is not null then
      perform private.refund_queue(qid, uid);
      update public.queue_entries set status = 'refunded' where id = qid;
    end if;
    if not exists (
      select 1 from public.group_members
      where group_id = member.group_id and status = 'active'
    ) then
      update public.groups set status = 'cancelled' where id = member.group_id;
    end if;
    perform private.try_fill_groups();
  end if;
end;
$$;

create or replace function public.admin_start_group(p_group_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'admin_only';
  end if;
  perform private.start_group(p_group_id);
end;
$$;

create or replace function public.admin_cancel_group(p_group_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  member record;
begin
  if not public.is_admin() then
    raise exception 'admin_only';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(8242001);
  if not exists (select 1 from public.groups where id = p_group_id and status = 'forming') then
    raise exception 'group_not_forming';
  end if;
  for member in
    select gm.user_id, q.id as queue_id
    from public.group_members gm
    left join public.queue_entries q
      on q.user_id = gm.user_id and q.group_id = gm.group_id and q.status = 'placed'
    where gm.group_id = p_group_id and gm.status = 'active'
  loop
    if member.queue_id is not null then
      perform private.refund_queue(member.queue_id, member.user_id);
      update public.queue_entries set status = 'refunded' where id = member.queue_id;
    end if;
  end loop;
  update public.group_members
  set status = 'left', left_at = pg_catalog.now()
  where group_id = p_group_id and status = 'active';
  update public.groups set status = 'cancelled' where id = p_group_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Check-ins, feedback, quick tests, invites
-- ---------------------------------------------------------------------------

create or replace function public.record_checkin(
  p_assignment_id uuid,
  p_source text,
  p_foreground_seconds int,
  p_installed boolean,
  p_usage_access_granted boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  uid uuid := private.require_ready();
  cfg public.economy_config%rowtype;
  today date := private.utc_today();
  g public.groups%rowtype;
  member_status text;
  new_id uuid;
  is_verified boolean;
begin
  if p_source not in ('web', 'android') then
    raise exception 'bad_source';
  end if;
  select g.* into g
  from public.assignments a
  join public.groups g on g.id = a.group_id
  join public.group_members gm on gm.group_id = a.group_id and gm.user_id = a.tester_id
  where a.id = p_assignment_id
    and a.tester_id = uid
    and g.status = 'running'
    and gm.status in ('active', 'warned', 'inactive');
  if g.id is null then
    raise exception 'assignment_not_open';
  end if;
  if today < g.start_date or today > g.end_date then
    raise exception 'outside_test_window';
  end if;
  select * into cfg from public.economy_config where id = 1;
  is_verified := p_source = 'android'
    and coalesce(p_usage_access_granted, false)
    and coalesce(p_installed, false)
    and coalesce(p_foreground_seconds, 0) >= cfg.verified_min_seconds;
  insert into public.checkins (
    assignment_id, day, source, verified, foreground_seconds, installed, usage_access_granted
  ) values (
    p_assignment_id,
    today,
    p_source,
    is_verified,
    p_foreground_seconds,
    p_installed,
    coalesce(p_usage_access_granted, false)
  )
  on conflict (assignment_id, day) do nothing
  returning id into new_id;
  if new_id is null then
    raise exception 'already_checked_in';
  end if;
  return jsonb_build_object(
    'id', new_id,
    'day', today,
    'verified', is_verified,
    'source', p_source
  );
end;
$$;

create or replace function public.submit_feedback(
  p_assignment_id uuid,
  p_kind text,
  p_body text,
  p_device_model text,
  p_android_version text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_ready();
  new_id uuid;
begin
  if p_kind not in ('bug', 'usability', 'idea', 'broken') then
    raise exception 'bad_kind';
  end if;
  if p_body is null or char_length(btrim(p_body)) < 8 or char_length(p_body) > 2000 then
    raise exception 'feedback_length';
  end if;
  if private.contains_review_ask(p_body) then
    raise exception 'no_ratings_or_reviews';
  end if;
  if not exists (
    select 1 from public.assignments a
    where a.id = p_assignment_id and a.tester_id = uid
  ) then
    raise exception 'not_your_assignment';
  end if;
  insert into public.feedback (assignment_id, kind, body, device_model, android_version)
  values (
    p_assignment_id,
    p_kind,
    btrim(p_body),
    left(coalesce(p_device_model, ''), 80),
    left(coalesce(p_android_version, ''), 40)
  )
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.approve_feedback(p_feedback_id uuid, p_decision text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  row record;
  cfg public.economy_config%rowtype;
  already boolean;
begin
  if p_decision not in ('approved', 'rejected') then
    raise exception 'bad_decision';
  end if;
  select f.*, a.tester_id, a.app_id, ap.owner_id
  into row
  from public.feedback f
  join public.assignments a on a.id = f.assignment_id
  join public.apps ap on ap.id = a.app_id
  where f.id = p_feedback_id;
  if row.id is null then
    raise exception 'feedback_not_found';
  end if;
  if row.owner_id is distinct from uid and not public.is_admin() then
    raise exception 'not_your_app';
  end if;
  if row.status <> 'new' then
    raise exception 'already_reviewed';
  end if;
  if private.contains_review_ask(row.body) and p_decision = 'approved' then
    raise exception 'no_ratings_or_reviews';
  end if;

  update public.feedback
  set status = p_decision, reviewed_at = pg_catalog.now()
  where id = p_feedback_id;

  if p_decision = 'approved' and row.kind in ('bug', 'usability', 'idea') then
    select * into cfg from public.economy_config where id = 1;
    select exists (
      select 1
      from public.feedback f
      join public.assignments a on a.id = f.assignment_id
      where a.tester_id = row.tester_id
        and a.app_id = row.app_id
        and f.points_awarded
        and (f.reviewed_at at time zone 'utc')::date = private.utc_today()
    ) into already;
    if not already then
      if private.add_points(row.tester_id, cfg.feedback_points, 'feedback', 'feedback', row.id, '') then
        update public.feedback set points_awarded = true where id = p_feedback_id;
      end if;
    end if;
  end if;
end;
$$;

create or replace function public.add_change(p_app_id uuid, p_body text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_ready();
  new_id uuid;
begin
  if p_body is null or char_length(btrim(p_body)) < 4 or char_length(p_body) > 2000 then
    raise exception 'change_length';
  end if;
  if not exists (select 1 from public.apps where id = p_app_id and owner_id = uid) then
    raise exception 'not_your_app';
  end if;
  insert into public.change_log (app_id, body)
  values (p_app_id, btrim(p_body))
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.submit_quick_test(
  p_app_id uuid,
  p_report text,
  p_device_model text,
  p_android_version text,
  p_foreground_seconds int,
  p_usage_access_granted boolean
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_ready();
  cfg public.economy_config%rowtype;
  today_count int;
  period_count int;
  new_id uuid;
  owner uuid;
begin
  select * into cfg from public.economy_config where id = 1;
  select owner_id into owner from public.apps where id = p_app_id and status = 'approved';
  if owner is null then
    raise exception 'app_not_approved';
  end if;
  if owner = uid then
    raise exception 'not_your_own_app';
  end if;
  if p_report is null or char_length(btrim(p_report)) < 40 or char_length(p_report) > 4000 then
    raise exception 'report_length';
  end if;
  if private.contains_review_ask(p_report) then
    raise exception 'no_ratings_or_reviews';
  end if;
  if exists (
    select 1
    from public.assignments a
    join public.groups g on g.id = a.group_id
    where a.tester_id = uid and a.app_id = p_app_id and g.status = 'running'
  ) then
    raise exception 'quick_test_not_for_group_app';
  end if;

  select count(*) into today_count
  from public.quick_tests
  where tester_id = uid
    and status in ('submitted', 'approved')
    and (submitted_at at time zone 'utc')::date = private.utc_today();
  if today_count >= cfg.quick_test_daily_cap then
    raise exception 'quick_test_daily_cap';
  end if;

  select count(*) into period_count
  from public.quick_tests
  where tester_id = uid
    and status in ('submitted', 'approved')
    and submitted_at > pg_catalog.now() - make_interval(days => cfg.quick_test_period_days);
  if period_count >= cfg.quick_test_period_cap then
    raise exception 'quick_test_period_cap';
  end if;

  insert into public.quick_tests (
    tester_id, app_id, report, device_model, android_version,
    foreground_seconds, usage_access_granted, verified
  ) values (
    uid,
    p_app_id,
    btrim(p_report),
    left(coalesce(p_device_model, ''), 80),
    left(coalesce(p_android_version, ''), 40),
    p_foreground_seconds,
    coalesce(p_usage_access_granted, false),
    coalesce(p_usage_access_granted, false)
      and coalesce(p_foreground_seconds, 0) >= cfg.quick_test_min_seconds
  )
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.approve_quick_test(p_id uuid, p_decision text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  row public.quick_tests%rowtype;
  owner uuid;
  cfg public.economy_config%rowtype;
begin
  if p_decision not in ('approved', 'rejected') then
    raise exception 'bad_decision';
  end if;
  select * into row from public.quick_tests where id = p_id;
  if row.id is null or row.status <> 'submitted' then
    raise exception 'quick_test_not_open';
  end if;
  select owner_id into owner from public.apps where id = row.app_id;
  if owner is distinct from uid and not public.is_admin() then
    raise exception 'not_your_app';
  end if;
  if p_decision = 'approved' and private.contains_review_ask(row.report) then
    raise exception 'no_ratings_or_reviews';
  end if;
  if p_decision = 'approved'
     and row.usage_access_granted
     and coalesce(row.foreground_seconds, 0) < (select quick_test_min_seconds from public.economy_config where id = 1)
  then
    raise exception 'quick_test_too_short';
  end if;
  update public.quick_tests
  set status = p_decision, reviewed_at = pg_catalog.now()
  where id = p_id;
  if p_decision = 'approved' then
    select * into cfg from public.economy_config where id = 1;
    perform private.add_points(row.tester_id, cfg.quick_test_points, 'quick_test', 'quick_tests', row.id, '');
  end if;
end;
$$;

create or replace function public.claim_invite(p_code text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_ready();
  inviter uuid;
  my_email text;
  their_email text;
  clean text := lower(btrim(coalesce(p_code, '')));
begin
  if clean !~ '^[a-z0-9]{8,20}$' then
    raise exception 'invite_not_found';
  end if;
  select user_id into inviter from public.invite_codes where code = clean;
  if inviter is null then
    raise exception 'invite_not_found';
  end if;
  if inviter = uid then
    raise exception 'no_self_invite';
  end if;
  if exists (select 1 from public.invites where invitee_id = uid) then
    raise exception 'already_invited';
  end if;
  if exists (
    select 1 from public.queue_entries where user_id = uid and status in ('waiting', 'placed')
  ) or exists (
    select 1 from public.group_members where user_id = uid
  ) then
    raise exception 'invite_before_joining';
  end if;
  select play_email into my_email from public.profiles where id = uid;
  select play_email into their_email from public.profiles where id = inviter;
  if my_email is not null and their_email is not null and my_email = their_email then
    insert into public.invites (inviter_id, invitee_id, code, status)
    values (inviter, uid, clean, 'blocked');
    return;
  end if;
  insert into public.invites (inviter_id, invitee_id, code, status)
  values (inviter, uid, clean, 'pending');
end;
$$;

-- ---------------------------------------------------------------------------
-- Reads for the web pages and the later Android app
-- ---------------------------------------------------------------------------

create or replace function public.my_dashboard()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  profile public.profiles%rowtype;
  code text;
  cfg public.economy_config%rowtype;
begin
  select * into profile from public.profiles where id = uid;
  select c.code into code from public.invite_codes c where c.user_id = uid;
  select * into cfg from public.economy_config where id = 1;
  return jsonb_build_object(
    'profile', jsonb_build_object(
      'id', profile.id,
      'display_name', profile.display_name,
      'play_email', profile.play_email,
      'age_confirmed', profile.age_confirmed_at is not null,
      'reminders_enabled', profile.reminders_enabled,
      'is_admin', profile.is_admin,
      'play_email_flagged', profile.play_email_flagged
    ),
    'balance', coalesce((select sum(delta) from public.points_ledger where user_id = uid), 0),
    'invite_code', code,
    'kofi_url', cfg.kofi_url,
    'config', to_jsonb(cfg) - 'id',
    'queue', (
      select jsonb_build_object(
        'id', q.id,
        'app_id', q.app_id,
        'app_name', a.name,
        'status', q.status,
        'created_at', q.created_at
      )
      from public.queue_entries q
      left join public.apps a on a.id = q.app_id
      where q.user_id = uid and q.status = 'waiting'
      limit 1
    ),
    'membership', (
      select jsonb_build_object(
        'group_id', g.id,
        'group_status', g.status,
        'my_status', gm.status,
        'missed_streak', gm.missed_streak,
        'app_id', gm.app_id,
        'start_date', g.start_date,
        'end_date', g.end_date,
        'day_number', case
          when g.start_date is null then null
          else greatest(1, least(cfg.group_days, private.utc_today() - g.start_date + 1))
        end,
        'member_count', (
          select count(*) from public.group_members m
          where m.group_id = g.id and m.status in ('active', 'warned', 'inactive')
        ),
        'app_count', (
          select count(*) from public.group_members m
          where m.group_id = g.id and m.app_id is not null and m.status in ('active', 'warned', 'inactive')
        )
      )
      from public.group_members gm
      join public.groups g on g.id = gm.group_id
      where gm.user_id = uid
        and gm.status in ('active', 'warned', 'inactive')
        and g.status in ('forming', 'running')
      limit 1
    ),
    'today', coalesce((
      select jsonb_agg(jsonb_build_object(
        'assignment_id', a.id,
        'app_id', ap.id,
        'app_name', ap.name,
        'package_name', ap.package_name,
        'opt_in_url', ap.opt_in_url,
        'google_group_url', ap.google_group_url,
        'app_status', ap.status,
        'test_notes', ap.test_notes,
        'checked_in', exists (
          select 1 from public.checkins c
          where c.assignment_id = a.id and c.day = private.utc_today()
        ),
        'verified', coalesce((
          select c.verified from public.checkins c
          where c.assignment_id = a.id and c.day = private.utc_today()
        ), false),
        'days_done', (select count(*) from public.checkins c where c.assignment_id = a.id)
      ) order by ap.name)
      from public.assignments a
      join public.apps ap on ap.id = a.app_id
      join public.groups g on g.id = a.group_id
      where a.tester_id = uid and g.status = 'running'
    ), '[]'::jsonb),
    'my_apps', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', ap.id,
        'name', ap.name,
        'package_name', ap.package_name,
        'status', ap.status,
        'review_note', ap.review_note,
        'opt_in_url', ap.opt_in_url,
        'google_group_url', ap.google_group_url,
        'description', ap.description,
        'test_notes', ap.test_notes,
        'checklist', ap.checklist
      ) order by ap.created_at desc)
      from public.apps ap
      where ap.owner_id = uid
    ), '[]'::jsonb),
    'inbox', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', f.id,
        'app_name', ap.name,
        'app_id', ap.id,
        'kind', f.kind,
        'body', f.body,
        'status', f.status,
        'device_model', f.device_model,
        'android_version', f.android_version,
        'created_at', f.created_at,
        'tester_name', pr.display_name
      ) order by f.created_at desc)
      from public.feedback f
      join public.assignments a on a.id = f.assignment_id
      join public.apps ap on ap.id = a.app_id
      join public.profiles pr on pr.id = a.tester_id
      where ap.owner_id = uid
    ), '[]'::jsonb),
    'quick_to_review', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', q.id,
        'app_name', ap.name,
        'report', q.report,
        'device_model', q.device_model,
        'android_version', q.android_version,
        'foreground_seconds', q.foreground_seconds,
        'usage_access_granted', q.usage_access_granted,
        'verified', q.verified,
        'submitted_at', q.submitted_at,
        'tester_name', pr.display_name
      ) order by q.submitted_at desc)
      from public.quick_tests q
      join public.apps ap on ap.id = q.app_id
      join public.profiles pr on pr.id = q.tester_id
      where ap.owner_id = uid and q.status = 'submitted'
    ), '[]'::jsonb),
    'my_quick_tests', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', q.id,
        'app_name', ap.name,
        'status', q.status,
        'submitted_at', q.submitted_at
      ) order by q.submitted_at desc)
      from public.quick_tests q
      join public.apps ap on ap.id = q.app_id
      where q.tester_id = uid
    ), '[]'::jsonb),
    'quick_apps', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', ap.id,
        'name', ap.name,
        'package_name', ap.package_name,
        'opt_in_url', ap.opt_in_url,
        'description', ap.description
      ) order by ap.name)
      from public.apps ap
      where ap.status = 'approved'
        and ap.owner_id is distinct from uid
        and not exists (
          select 1
          from public.assignments a
          join public.groups g on g.id = a.group_id
          where a.tester_id = uid and a.app_id = ap.id and g.status = 'running'
        )
    ), '[]'::jsonb),
    'my_testers', coalesce((
      select jsonb_agg(jsonb_build_object(
        'display_name', pr.display_name,
        'play_email', pr.play_email,
        'status', gm.status,
        'missed_streak', gm.missed_streak,
        'app_name', mine.name
      ))
      from public.apps mine
      join public.assignments a on a.app_id = mine.id
      join public.group_members gm on gm.group_id = a.group_id and gm.user_id = a.tester_id
      join public.profiles pr on pr.id = a.tester_id
      join public.groups g on g.id = a.group_id
      where mine.owner_id = uid and g.status in ('forming', 'running', 'finished')
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.my_ledger()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  code text;
begin
  select c.code into code from public.invite_codes c where c.user_id = uid;
  return jsonb_build_object(
    'balance', coalesce((select sum(delta) from public.points_ledger where user_id = uid), 0),
    'invite_code', code,
    'entries', coalesce((
      select jsonb_agg(jsonb_build_object(
        'delta', l.delta,
        'reason', l.reason,
        'note', l.note,
        'created_at', l.created_at
      ) order by l.created_at desc)
      from (
        select * from public.points_ledger
        where user_id = uid
        order by created_at desc
        limit 200
      ) l
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function private.report_payload(p_app_id uuid, p_include_people boolean)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  uid uuid := private.require_user();
  app public.apps%rowtype;
  g public.groups%rowtype;
  days int;
  ready boolean;
begin
  select * into app from public.apps where id = p_app_id;
  if app.id is null then
    raise exception 'app_not_found';
  end if;
  if app.owner_id is distinct from uid and not public.is_admin() then
    raise exception 'not_your_app';
  end if;
  select g.* into g
  from public.groups g
  join public.group_members gm on gm.group_id = g.id
  where gm.app_id = p_app_id
    and g.status in ('running', 'finished')
  order by g.start_date desc nulls last
  limit 1;
  days := case when g.start_date is null then 0 else g.end_date - g.start_date + 1 end;
  ready := g.status = 'finished' or (g.end_date is not null and g.end_date < private.utc_today());
  return jsonb_build_object(
    'ready', coalesce(ready, false),
    'app_id', app.id,
    'app_name', app.name,
    'package_name', app.package_name,
    'group_id', g.id,
    'group_status', g.status,
    'start_date', g.start_date,
    'end_date', g.end_date,
    'days', days,
    'tester_count', (
      select count(*) from public.assignments a where a.app_id = app.id and a.group_id = g.id
    ),
    'testers_with_all_days', (
      select count(*)
      from public.assignments a
      where a.app_id = app.id and a.group_id = g.id
        and (select count(*) from public.checkins c where c.assignment_id = a.id) >= days
        and days > 0
    ),
    'verified_days', (
      select count(*)
      from public.checkins c
      join public.assignments a on a.id = c.assignment_id
      where a.app_id = app.id and a.group_id = g.id and c.verified
    ),
    'self_reported_days', (
      select count(*)
      from public.checkins c
      join public.assignments a on a.id = c.assignment_id
      where a.app_id = app.id and a.group_id = g.id and not c.verified
    ),
    'feedback', coalesce((
      select jsonb_agg(jsonb_build_object(
        'kind', f.kind,
        'body', regexp_replace(f.body, '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '[removed]', 'g'),
        'day', (f.created_at at time zone 'utc')::date,
        'status', f.status
      ) order by f.created_at)
      from public.feedback f
      join public.assignments a on a.id = f.assignment_id
      where a.app_id = app.id and a.group_id = g.id
    ), '[]'::jsonb),
    'changes', coalesce((
      select jsonb_agg(regexp_replace(c.body, '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '[removed]', 'g') order by c.created_at)
      from public.change_log c
      where c.app_id = app.id
    ), '[]'::jsonb),
    'people', case when p_include_people then coalesce((
      select jsonb_agg(jsonb_build_object(
        'display_name', pr.display_name,
        'play_email', pr.play_email,
        'assignment_id', a.id,
        'days', coalesce((
          select jsonb_agg(jsonb_build_object(
            'day', d::date,
            'state', case
              when c.verified then 'verified'
              when c.id is not null then 'self-reported'
              when exists (
                select 1 from public.feedback f
                where f.assignment_id = a.id and f.kind = 'broken'
                  and (f.created_at at time zone 'utc')::date = d::date
              ) then 'broken'
              when d::date > private.utc_today() then 'upcoming'
              when d::date = private.utc_today() then 'open'
              else 'missed'
            end
          ) order by d)
          from generate_series(g.start_date, g.end_date, interval '1 day') d
          left join public.checkins c on c.assignment_id = a.id and c.day = d::date
        ), '[]'::jsonb)
      ) order by pr.display_name)
      from public.assignments a
      join public.profiles pr on pr.id = a.tester_id
      where a.app_id = app.id and a.group_id = g.id
    ), '[]'::jsonb) else '[]'::jsonb end,
    'draft', (
      select r.draft_json from public.reports r
      where r.app_id = app.id and r.group_id = g.id
    ),
    'edited', (
      select r.edited_json from public.reports r
      where r.app_id = app.id and r.group_id = g.id
    ),
    'outcome', (
      select jsonb_build_object('result', o.result, 'note', o.note, 'applied_at', o.applied_at)
      from public.outcomes o where o.app_id = app.id
    ),
    'estimate_note', 'Testers with 14 continuous days is an estimate from check-ins. Confirm opted-in testers in Play Console. Google counts opt-in, not these check-ins.'
  );
end;
$$;

create or replace function public.app_report(p_app_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select private.report_payload(p_app_id, true);
$$;

create or replace function public.report_source(p_app_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  payload jsonb := private.report_payload(p_app_id, false);
begin
  return (payload - 'people' - 'draft' - 'edited' - 'outcome') || jsonb_build_object(
    'missing', jsonb_build_array(
      'target audience',
      'value proposition in your own words',
      'estimated first-year installs',
      'how you decided the app was ready'
    )
  );
end;
$$;

create or replace function public.save_report_draft(p_app_id uuid, p_draft jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  payload jsonb;
  gid uuid;
begin
  payload := private.report_payload(p_app_id, false);
  if coalesce((payload->>'ready')::boolean, false) is not true then
    raise exception 'report_not_ready';
  end if;
  if not public.is_admin() and not exists (
    select 1 from public.apps where id = p_app_id and owner_id = uid
  ) then
    raise exception 'not_your_app';
  end if;
  gid := (payload->>'group_id')::uuid;
  insert into public.reports (app_id, group_id, draft_json, generated_at)
  values (p_app_id, gid, p_draft, pg_catalog.now())
  on conflict (app_id, group_id) do update
  set draft_json = excluded.draft_json,
      generated_at = pg_catalog.now(),
      updated_at = pg_catalog.now();
end;
$$;

create or replace function public.save_report_edits(p_app_id uuid, p_edited jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  payload jsonb;
  gid uuid;
  clean jsonb;
begin
  if not exists (select 1 from public.apps where id = p_app_id and owner_id = uid) and not public.is_admin() then
    raise exception 'not_your_app';
  end if;
  payload := private.report_payload(p_app_id, false);
  gid := nullif(payload->>'group_id', '')::uuid;
  clean := jsonb_build_object(
    'closed_test', left(coalesce(p_edited->>'closed_test', ''), 4000),
    'app', left(coalesce(p_edited->>'app', ''), 4000),
    'readiness', left(coalesce(p_edited->>'readiness', ''), 4000)
  );
  insert into public.reports (app_id, group_id, edited_json)
  values (p_app_id, gid, clean)
  on conflict (app_id, group_id) do update
  set edited_json = excluded.edited_json,
      updated_at = pg_catalog.now();
end;
$$;

create or replace function public.record_outcome(p_app_id uuid, p_result text, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
  payload jsonb;
begin
  if p_result not in ('approved', 'more_testing', 'rejected') then
    raise exception 'bad_result';
  end if;
  if not exists (select 1 from public.apps where id = p_app_id and owner_id = uid) and not public.is_admin() then
    raise exception 'not_your_app';
  end if;
  payload := private.report_payload(p_app_id, false);
  insert into public.outcomes (app_id, group_id, result, note)
  values (p_app_id, nullif(payload->>'group_id', '')::uuid, p_result, left(coalesce(p_note, ''), 1000))
  on conflict (app_id) do update
  set result = excluded.result,
      note = excluded.note,
      group_id = excluded.group_id,
      applied_at = pg_catalog.now();
end;
$$;

create or replace function public.admin_board()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'admin_only';
  end if;
  return jsonb_build_object(
    'submitted', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id,
        'name', a.name,
        'package_name', a.package_name,
        'opt_in_url', a.opt_in_url,
        'google_group_url', a.google_group_url,
        'description', a.description,
        'test_notes', a.test_notes,
        'checklist', a.checklist,
        'status', a.status,
        'owner_name', p.display_name,
        'owner_email', p.play_email
      ) order by a.updated_at)
      from public.apps a
      left join public.profiles p on p.id = a.owner_id
      where a.status = 'submitted'
    ), '[]'::jsonb),
    'flagged_profiles', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id,
        'display_name', p.display_name,
        'play_email', p.play_email
      ))
      from public.profiles p
      where p.play_email_flagged
    ), '[]'::jsonb),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', g.id,
        'status', g.status,
        'start_date', g.start_date,
        'end_date', g.end_date,
        'members', (
          select count(*) from public.group_members m
          where m.group_id = g.id and m.status in ('active', 'warned', 'inactive')
        ),
        'apps', (
          select count(*) from public.group_members m
          where m.group_id = g.id and m.app_id is not null and m.status in ('active', 'warned', 'inactive')
        ),
        'warnings', (
          select count(*) from public.group_members m
          where m.group_id = g.id and m.status in ('warned', 'inactive', 'removed')
        )
      ) order by g.created_at desc)
      from public.groups g
      where g.status in ('forming', 'running')
    ), '[]'::jsonb),
    'waiting', (select count(*) from public.queue_entries where status = 'waiting'),
    'deletion_requests', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', d.id,
        'email', d.email,
        'note', d.note,
        'requested_at', d.requested_at,
        'completed_at', d.completed_at
      ) order by d.requested_at desc)
      from public.deletion_requests d
      where d.completed_at is null
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.admin_adjust_points(p_user_id uuid, p_delta int, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'admin_only';
  end if;
  if p_note is null or char_length(btrim(p_note)) < 4 then
    raise exception 'note_required';
  end if;
  perform private.add_points(
    p_user_id, p_delta, 'admin_adjustment', 'admin_notes', gen_random_uuid(), left(btrim(p_note), 500)
  );
end;
$$;

create or replace function public.admin_reverse_invite(p_invite_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  inv public.invites%rowtype;
  amount int;
begin
  if not public.is_admin() then
    raise exception 'admin_only';
  end if;
  select * into inv from public.invites where id = p_invite_id;
  if inv.id is null or inv.status = 'reversed' then
    raise exception 'invite_not_found';
  end if;
  if inv.inviter_paid then
    select delta into amount
    from public.points_ledger
    where user_id = inv.inviter_id and reason = 'invite_inviter' and ref_table = 'invites' and ref_id = inv.id;
    if amount is not null then
      perform private.add_points(inv.inviter_id, -amount, 'invite_reversal', 'invites', inv.id, 'invite reversed');
    end if;
  end if;
  if inv.invitee_paid and inv.invitee_id is not null then
    select delta into amount
    from public.points_ledger
    where user_id = inv.invitee_id and reason = 'invite_invitee' and ref_table = 'invites' and ref_id = inv.id;
    if amount is not null then
      perform private.add_points(inv.invitee_id, -amount, 'invite_reversal', 'invites', inv.id, 'invite reversed');
    end if;
  end if;
  update public.invites
  set status = 'reversed', inviter_paid = false, invitee_paid = false
  where id = inv.id;
end;
$$;

create or replace function public.admin_complete_deletion(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'admin_only';
  end if;
  update public.deletion_requests
  set completed_at = pg_catalog.now()
  where id = p_id and completed_at is null;
end;
$$;

create or replace function public.delete_my_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := private.require_user();
begin
  perform private.begin_system();
  update public.invites
  set status = 'reversed'
  where status = 'pending' and (inviter_id = uid or invitee_id = uid);
  delete from public.change_log
  where app_id in (select id from public.apps where owner_id = uid);
  delete from public.reports
  where app_id in (select id from public.apps where owner_id = uid);
  delete from public.outcomes
  where app_id in (select id from public.apps where owner_id = uid);
  update public.apps
  set status = 'paused',
      description = '',
      test_notes = '',
      review_note = ''
  where owner_id = uid;
  delete from auth.users where id = uid;
end;
$$;

create or replace function public.request_account_deletion(p_email text, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean text := lower(btrim(coalesce(p_email, '')));
begin
  if clean !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'email_invalid';
  end if;
  if exists (
    select 1 from public.deletion_requests
    where email = clean and requested_at > pg_catalog.now() - interval '1 hour'
  ) then
    return;
  end if;
  insert into public.deletion_requests (user_id, email, note)
  values (auth.uid(), clean, left(coalesce(p_note, ''), 500));
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges. private helpers stay off the API. Cron owns daily maintenance.
-- ---------------------------------------------------------------------------

revoke all on all functions in schema private from public, anon, authenticated;
revoke all on function public.run_daily_maintenance() from public, anon, authenticated;

do $$
declare
  fn text;
begin
  foreach fn in array array[
    'save_profile(text,text,boolean,boolean)',
    'create_app(text,text,text,text,text,text,jsonb)',
    'update_app(uuid,text,text,text,text,text,text,jsonb)',
    'submit_app(uuid)',
    'admin_review_app(uuid,text,text)',
    'join_queue(uuid)',
    'leave_group()',
    'admin_start_group(uuid)',
    'admin_cancel_group(uuid)',
    'record_checkin(uuid,text,integer,boolean,boolean)',
    'submit_feedback(uuid,text,text,text,text)',
    'approve_feedback(uuid,text)',
    'add_change(uuid,text)',
    'submit_quick_test(uuid,text,text,text,integer,boolean)',
    'approve_quick_test(uuid,text)',
    'claim_invite(text)',
    'my_dashboard()',
    'my_ledger()',
    'app_report(uuid)',
    'report_source(uuid)',
    'save_report_draft(uuid,jsonb)',
    'save_report_edits(uuid,jsonb)',
    'record_outcome(uuid,text,text)',
    'admin_board()',
    'admin_adjust_points(uuid,integer,text)',
    'admin_reverse_invite(uuid)',
    'admin_complete_deletion(uuid)',
    'delete_my_account()'
  ]
  loop
    execute format('revoke all on function public.%s from public, anon', fn);
    execute format('grant execute on function public.%s to authenticated', fn);
  end loop;
end
$$;

revoke all on function public.request_account_deletion(text, text) from public;
grant execute on function public.request_account_deletion(text, text) to anon, authenticated;

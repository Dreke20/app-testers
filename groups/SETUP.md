# App Lab Groups setup

The pages are static. They talk to the Supabase project `zqtwbjyzuuipsdomegsh` with the publishable key already in `groups/assets/config.js`. That key is meant to be public. Row-level security and the RPC functions are the lock. Do not put the service role key, the Google client secret, or `GEMINI_API_KEY` in this repo.

Apply the SQL files in `supabase/migrations/` in filename order, after pg_cron is enabled:

1. `20261216140000_groups_schema.sql`
2. `20261216140100_groups_functions.sql`
3. `20261216140200_groups_cron.sql`

The third file schedules `public.run_daily_maintenance()` at 00:15 UTC. It warns after a missed day, marks a tester inactive after two missed days in a row, removes them after three, closes a group the day after day 14, pays finished tests, and pays qualified invites.

## 1. Google sign-in

1. In Google Cloud Console, configure the OAuth consent screen (External is fine). Add the app name Dirty South’s App Lab and the support email.
2. Create an OAuth client ID of type **Web application**.
3. Authorized JavaScript origins:
   - `https://apps.dirtysouthagency.com`
   - `http://localhost:8765` (only if you test on your machine)
4. Authorized redirect URI (this is Supabase’s callback, not the website):
   - `https://zqtwbjyzuuipsdomegsh.supabase.co/auth/v1/callback`
5. In the Supabase dashboard, open **Authentication → Providers → Google**. Turn it on. Paste the client ID and client secret. Do not paste the secret into chat or into git.
6. Open **Authentication → URL configuration**.
   - Site URL: `https://apps.dirtysouthagency.com/groups/`
   - Redirect URLs:
     - `https://apps.dirtysouthagency.com/groups/**`
     - `http://localhost:8765/groups/**`
7. When the Android app exists, add its deep-link redirect to that allow list as well. A placeholder to reserve is `applabgroups://login-callback`. The app is not in this change.

Until those steps are done, the Groups pages still render. The sign-in button shows that Google is not connected.

## 2. Make Dreke an admin

Sign in once on `/groups/` so the profile row exists, then run this in the Supabase SQL editor. Use the Google account email you signed in with.

```sql
update public.profiles
set is_admin = true
where id = (
  select id from auth.users
  where lower(email) = lower('YOUR_GOOGLE_EMAIL')
);
```

Clients cannot set `is_admin`. The column is not granted for update. Approval, group start, and points corrections go through the admin RPCs, which check this flag.

## 3. Gemini draft function

The function is `supabase/functions/draft-report`. It reads `GEMINI_API_KEY` from function secrets. It calls `report_source`, which returns counts, feedback text, and the change log with emails removed. It does not send display names, Play emails, or account ids.

```bash
supabase secrets set GEMINI_API_KEY=your-key --project-ref zqtwbjyzuuipsdomegsh
supabase functions deploy draft-report --project-ref zqtwbjyzuuipsdomegsh
```

If the secret is missing, or Gemini errors, the function saves a template draft with the real counts and `[fill in]` for anything it does not know. The page says “Draft: check every fact before you submit.” Edits are stored separately from the draft.

The free Gemini tier may use submitted content to improve Google’s products. That is why personal data is stripped before the call.

## 4. Ko-fi

Create the Ko-fi account yourself. Replace `https://ko-fi.com/PLACEHOLDER` in the footers and in the config row:

```sql
update public.economy_config
set kofi_url = 'https://ko-fi.com/your-page'
where id = 1;
```

The link is optional support. It does not add points, priority, or testers. The footer says so.

## 5. Points defaults

One row in `public.economy_config` holds the numbers: 150 to start, 150 to list, +10 per finished app, +2 per approved feedback, +20 and +30 for a tester with no app, +50 per invite, +15 per quick test. Caps are 2 paid invites per inviter per month, 1 quick test a day, and 4 quick tests per 14 days. A verified check-in needs 30 foreground seconds. A verified quick test needs 180. Change the row to change the rules. Clients can read it and cannot write it.

## 6. Check the SQL locally

`tests/groups/run.sh` loads the migrations into a throwaway local database and runs `tests/groups/logic.sql`. It does not touch the hosted project. It checks that a client cannot write the ledger, that signup points pay once, that a join cannot drop the balance below zero, that a check-in is once a day and only on your own assignment, that a web check-in is not verified, that feedback and quick tests cannot be paid twice past the cap, and that an invite pays only after a finished group.

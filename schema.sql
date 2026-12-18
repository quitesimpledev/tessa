-- ============================================================
-- Tessa v1 — Supabase schema
-- Paste the whole file into the Supabase SQL editor and run it once, then
-- run seed.sql (kept out of the repo: passphrase, first owner, projects).
-- Safe to re-run; not designed to migrate live data.
--
-- Admins (18 Dec 2026): being on the reviewers list is no longer enough — the
-- row must be linked to a login (reviewers.user_id). New admins get linked by
-- opening an invite link an owner made in the Admins screen. The very first
-- owner is linked by hand; seed.sql shows how. An install from before that date
-- must link its existing admins the same way BEFORE running this file, or they
-- are locked out of admin until it is done:
--   alter table public.reviewers add column if not exists user_id uuid;
--   alter table public.reviewers add column if not exists owner boolean not null default false;
--   update public.reviewers r set user_id = u.id, owner = true
--     from auth.users u where lower(u.email) = r.email and r.email = '<owner address>';
-- Auth settings this design expects (Supabase dashboard → Authentication):
--   Sign In / Providers → Email: "Allow new users to sign up" ON, "Confirm email" OFF
--   Hooks → Before User Created → Postgres function public.hook_before_user_created
-- ============================================================

-- ---------- Tables ----------

create table if not exists public.projects (
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  prefix        text not null unique check (prefix ~ '^[A-Z]{2,4}$'),
  repo          text not null default '',
  content_path  text not null default '',
  agent_notes   text not null default '',
  active        boolean not null default true,
  seq           integer not null default 0,
  -- Set by hand by the reviewer: where the app is in its life, and what's wrong with it now.
  stage         text not null default 'alpha' check (stage in ('alpha','beta','candidate','launched')),
  health        text[] not null default '{}',
  created_at    timestamptz not null default now()
);
-- Existing installs (added 11 Sep 2026):
alter table public.projects add column if not exists stage  text not null default 'alpha';
alter table public.projects add column if not exists health text[] not null default '{}';

create table if not exists public.cards (
  id             uuid primary key default gen_random_uuid(),
  display_id     text not null unique,            -- set by trigger: PREFIX-NNN
  project_id     uuid not null references public.projects(id),
  type           text not null check (type in ('content','bug','feature','other')),
  priority       text not null check (priority in ('p1','p2','p3')),
  status         text not null default 'new'
                 check (status in ('new','needs_info','rejected','in_progress','implemented','verified')),
  title          text not null check (length(title) between 1 and 300),
  "where"        text not null default '',
  description    text not null default '',
  current_text   text not null default '',
  proposed_text  text not null default '',
  steps          text not null default '',
  expected       text not null default '',
  actual         text not null default '',
  filer_name     text not null check (length(filer_name) between 1 and 80),
  filer_reply    text not null default '',
  reviewer_note  text not null default '',
  batch_id       uuid,                              -- fk added after batches exists
  assignee_id    uuid,                              -- the admin handling this card (reviewers.id); fk added after reviewers exists
  agent_report   text not null default '',          -- the agent's report-back line for this card (set when a batch report is applied)
  agent_reported_at timestamptz,
  edited_by      text,
  edited_at      timestamptz,
  original       jsonb,
  moved_from     text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

create table if not exists public.screenshots (
  id            uuid primary key default gen_random_uuid(),
  card_id       uuid not null references public.cards(id) on delete cascade,
  storage_path  text not null,
  sort          integer not null default 0,
  created_at    timestamptz not null default now()
);

create table if not exists public.batches (
  id           uuid primary key default gen_random_uuid(),
  no           integer generated always as identity unique,
  project_id   uuid references public.projects(id),
  card_ids     uuid[] not null default '{}',
  exported_by  text,
  report       text,
  reported_at  timestamptz,
  created_at   timestamptz not null default now(),
  cancelled_at timestamptz                       -- reviewer cancelled it; its cards went back to New
);
-- Existing installs (added 11 Sep 2026):
alter table public.batches add column if not exists cancelled_at timestamptz;
alter table public.cards add column if not exists agent_report text not null default '';
alter table public.cards add column if not exists agent_reported_at timestamptz;
-- Existing installs (added 18 Dec 2026):
alter table public.cards add column if not exists assignee_id uuid;

alter table public.cards
  drop constraint if exists cards_batch_id_fkey,
  add constraint cards_batch_id_fkey foreign key (batch_id) references public.batches(id) on delete set null;

-- Admins ("reviewers" in code). A row alone grants nothing: the row must also be
-- linked (user_id) to the login that claimed it with an invite code. Owners are
-- the admins who may add and remove other admins from the Admins screen.
create table if not exists public.reviewers (
  email           text primary key check (email = lower(email)),
  id              uuid not null default gen_random_uuid(),   -- stable handle for cards.assignee_id; the address never goes on a card
  name            text,                 -- display name the team sees ("Handled by ..."); null = derived from the address
  owner           boolean not null default false,
  user_id         uuid,                 -- the auth user that claimed this row; null = not joined yet
  invite_hash     text,                 -- sha256 of the pending invite code; the code itself is never stored
  invite_expires  timestamptz,
  added_by        text,
  added_at        timestamptz default now()
);
-- Existing installs (added 18 Dec 2026). Rows from before then keep added_at null.
alter table public.reviewers add column if not exists owner          boolean not null default false;
alter table public.reviewers add column if not exists user_id        uuid;
alter table public.reviewers add column if not exists invite_hash    text;
alter table public.reviewers add column if not exists invite_expires timestamptz;
alter table public.reviewers add column if not exists added_by       text;
alter table public.reviewers add column if not exists added_at       timestamptz;
alter table public.reviewers alter column added_at set default now();
create unique index if not exists reviewers_user_idx on public.reviewers(user_id) where user_id is not null;
-- Assignee (added 18 Dec 2026): a card points at an admin by reviewers.id. Removing
-- the admin unassigns their cards; resetting their sign-in keeps them.
alter table public.reviewers add column if not exists id   uuid not null default gen_random_uuid();
alter table public.reviewers add column if not exists name text;
create unique index if not exists reviewers_id_idx on public.reviewers(id);
alter table public.cards
  drop constraint if exists cards_assignee_fkey,
  add constraint cards_assignee_fkey foreign key (assignee_id) references public.reviewers(id) on delete set null;
create index if not exists cards_assignee_idx on public.cards(assignee_id);

-- Team passphrase lives here. No API policies at all: nothing reads it but has_key().
create table if not exists public.settings (
  key    text primary key,
  value  text not null
);

create index if not exists cards_project_idx on public.cards(project_id);
create index if not exists cards_status_idx  on public.cards(status);
create index if not exists screenshots_card_idx on public.screenshots(card_id);

-- ---------- Who is a reviewer ----------

-- Signed in, on the list, AND the login is the one linked to that row. The link
-- is only ever made by admin_claim() with a valid invite code (or by hand in the
-- SQL editor), so creating an account for a listed address is not enough.
create or replace function public.is_reviewer()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.reviewers
                  where email = lower(coalesce(auth.jwt() ->> 'email', ''))
                    and user_id is not null and user_id = auth.uid());
$$;

create or replace function public.is_owner()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.reviewers
                  where owner and email = lower(coalesce(auth.jwt() ->> 'email', ''))
                    and user_id is not null and user_id = auth.uid());
$$;

-- The team passphrase. The page sends it as the x-tessa-key header on every
-- request; PostgREST exposes request headers to SQL. Fails closed: no
-- passphrase row, or no header, means no access.
create or replace function public.has_key()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'x-tessa-key', '') <> ''
     and coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'x-tessa-key', '')
         = (select value from public.settings where key = 'passphrase');
$$;

-- Everyday access: the passphrase, or a signed-in reviewer.
create or replace function public.has_access()
returns boolean language sql stable security definer set search_path = public as $$
  select public.has_key() or public.is_reviewer();
$$;

-- Reviewer, or a trusted server-side role: the SQL editor (postgres) and the
-- service key (service_role, used by the Tessa MCP server). Runs as the caller
-- on purpose so current_user is the real role.
create or replace function public.is_privileged()
returns boolean language sql stable as $$
  select current_user in ('postgres', 'service_role', 'supabase_admin') or public.is_reviewer();
$$;

-- ---------- Triggers ----------

-- Human-readable IDs. Locks the project row so two filers at once can't collide.
create or replace function public.cards_assign_display_id()
returns trigger language plpgsql security definer set search_path = public as $$
declare p record;
begin
  if tg_op = 'UPDATE' and new.project_id = old.project_id then
    new.display_id := old.display_id;                      -- never editable directly
    return new;
  end if;
  select prefix, seq into p from public.projects where id = new.project_id for update;
  if not found then raise exception 'unknown project'; end if;
  update public.projects set seq = p.seq + 1 where id = new.project_id;
  new.display_id := p.prefix || '-' || lpad((p.seq + 1)::text, 3, '0');
  if tg_op = 'UPDATE' then
    new.moved_from := coalesce(old.moved_from, old.display_id);
  end if;
  return new;
end $$;

drop trigger if exists cards_display_id on public.cards;
create trigger cards_display_id
  before insert or update of project_id on public.cards
  for each row execute function public.cards_assign_display_id();

-- What a filer (anyone who isn't a signed-in reviewer) may do to a card:
--   insert: a plain new card, nothing pre-triaged
--   update: only filer_reply and status, and status only
--           implemented -> verified   ("yes, it's fixed")
--           implemented -> new        ("still not right", with a reply)
--           needs_info  -> new        (answered the reviewer's question)
create or replace function public.cards_filer_guard()
returns trigger language plpgsql set search_path = public as $$
begin
  if public.is_privileged() then return new; end if;
  if tg_op = 'INSERT' then
    if new.status <> 'new' or new.batch_id is not null or new.reviewer_note <> ''
       or new.edited_by is not null or new.original is not null or new.moved_from is not null
       or new.filer_reply <> '' or new.agent_report <> '' or new.agent_reported_at is not null
       or new.assignee_id is not null then
      raise exception 'filers can only add new, untriaged cards';
    end if;
    return new;
  end if;
  -- UPDATE
  if new.project_id is distinct from old.project_id or new.type is distinct from old.type
     or new.priority is distinct from old.priority or new.title is distinct from old.title
     or new."where" is distinct from old."where" or new.description is distinct from old.description
     or new.current_text is distinct from old.current_text or new.proposed_text is distinct from old.proposed_text
     or new.steps is distinct from old.steps or new.expected is distinct from old.expected
     or new.actual is distinct from old.actual or new.filer_name is distinct from old.filer_name
     or new.reviewer_note is distinct from old.reviewer_note or new.batch_id is distinct from old.batch_id
     or new.edited_by is distinct from old.edited_by or new.edited_at is distinct from old.edited_at
     or new.original is distinct from old.original or new.moved_from is distinct from old.moved_from
     or new.agent_report is distinct from old.agent_report or new.agent_reported_at is distinct from old.agent_reported_at
     or new.assignee_id is distinct from old.assignee_id
     or new.created_at is distinct from old.created_at then
    raise exception 'only the reviewer can change that';
  end if;
  if new.status is distinct from old.status then
    if not ((old.status = 'implemented' and new.status in ('verified','new'))
         or (old.status = 'needs_info' and new.status = 'new')) then
      raise exception 'that status change is for the reviewer';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists cards_filer_guard on public.cards;
create trigger cards_filer_guard
  before insert or update on public.cards
  for each row execute function public.cards_filer_guard();

create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;

drop trigger if exists cards_touch on public.cards;
create trigger cards_touch before update on public.cards
  for each row execute function public.touch_updated_at();

-- ---------- Row-level security ----------
-- The page uses the public anon key. Everything everyday requires the team
-- passphrase header (has_access()); is_reviewer() unlocks the rest.

alter table public.projects    enable row level security;
alter table public.cards       enable row level security;
alter table public.screenshots enable row level security;
alter table public.batches     enable row level security;
alter table public.reviewers   enable row level security;
alter table public.settings    enable row level security;

-- projects: the team reads, reviewers write
drop policy if exists projects_read   on public.projects;
drop policy if exists projects_insert on public.projects;
drop policy if exists projects_update on public.projects;
drop policy if exists projects_delete on public.projects;
create policy projects_read   on public.projects for select to anon, authenticated using (public.has_access());
create policy projects_insert on public.projects for insert to authenticated with check (public.is_reviewer());
create policy projects_update on public.projects for update to authenticated using (public.is_reviewer()) with check (public.is_reviewer());
create policy projects_delete on public.projects for delete to authenticated using (public.is_reviewer());

-- cards: the team reads, inserts and updates (the filer guard trigger limits
-- what non-reviewers can change); reviewers delete
drop policy if exists cards_read   on public.cards;
drop policy if exists cards_insert on public.cards;
drop policy if exists cards_update on public.cards;
drop policy if exists cards_delete on public.cards;
create policy cards_read   on public.cards for select to anon, authenticated using (public.has_access());
create policy cards_insert on public.cards for insert to anon, authenticated with check (public.has_access());
create policy cards_update on public.cards for update to anon, authenticated using (public.has_access()) with check (public.has_access());
create policy cards_delete on public.cards for delete to authenticated using (public.is_reviewer());

-- screenshots table: the team reads and adds; reviewers delete
drop policy if exists shots_read   on public.screenshots;
drop policy if exists shots_insert on public.screenshots;
drop policy if exists shots_delete on public.screenshots;
create policy shots_read   on public.screenshots for select to anon, authenticated using (public.has_access());
create policy shots_insert on public.screenshots for insert to anon, authenticated with check (public.has_access());
create policy shots_delete on public.screenshots for delete to authenticated using (public.is_reviewer());

-- batches: the team reads (the card detail shows "Batch 3"); reviewers write
drop policy if exists batches_read   on public.batches;
drop policy if exists batches_insert on public.batches;
drop policy if exists batches_update on public.batches;
create policy batches_read   on public.batches for select to anon, authenticated using (public.has_access());
create policy batches_insert on public.batches for insert to authenticated with check (public.is_reviewer());
create policy batches_update on public.batches for update to authenticated using (public.is_reviewer()) with check (public.is_reviewer());

-- reviewers: a signed-in admin can read their own (linked) row, nothing else.
-- There are no write policies: every change goes through the admin_* functions
-- below, which check for an owner themselves.
drop policy if exists reviewers_self on public.reviewers;
create policy reviewers_self on public.reviewers for select to authenticated
  using (email = lower(coalesce(auth.jwt() ->> 'email', '')) and user_id is not null and user_id = auth.uid());

-- ---------- Admins: invite, claim, manage ----------
-- An owner adds an address and gets a one-time invite link to pass on by hand
-- (Tessa sends no email). The new admin opens the link, sets a password, and the
-- page calls admin_claim(), which links their login to the row. Only the hash of
-- the code is stored, so the link can't be read back out of the database.

create or replace function public.admin_code_hash(p_code text)
returns text language sql immutable as $$
  select encode(sha256(convert_to(coalesce(p_code, ''), 'UTF8')), 'hex');
$$;

-- The list for the Admins screen. Owners only.
create or replace function public.admin_list()
returns table (email text, owner boolean, status text, added_by text, added_at timestamptz, invite_expires timestamptz, last_sign_in_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only an owner can see the admin list.'; end if;
  return query
    select r.email, r.owner,
           case when r.user_id is not null then 'joined'
                when r.invite_hash is not null and r.invite_expires > now() then 'invited'
                when r.invite_hash is not null then 'expired'
                else 'unlinked' end,
           r.added_by, r.added_at, r.invite_expires, u.last_sign_in_at
      from public.reviewers r left join auth.users u on u.id = r.user_id
     order by r.owner desc, r.email;
end $$;

-- Add an address, or make a fresh link for one that hasn't joined yet (the old
-- link stops working). Returns the code — the only time it exists in the clear.
create or replace function public.admin_invite(p_email text, p_owner boolean default false)
returns text language plpgsql security definer set search_path = public as $$
declare v_email text := lower(btrim(coalesce(p_email, ''))); v_code text; v_row public.reviewers;
begin
  if not public.is_owner() then raise exception 'Only an owner can add admins.'; end if;
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then raise exception 'That doesn''t look like an email address.'; end if;
  select * into v_row from public.reviewers where email = v_email;
  if found and v_row.user_id is not null then raise exception '% is already an admin.', v_email; end if;
  v_code := replace(gen_random_uuid()::text, '-', '');
  insert into public.reviewers (email, owner, invite_hash, invite_expires, added_by)
  values (v_email, coalesce(p_owner, false), public.admin_code_hash(v_code), now() + interval '7 days', lower(auth.jwt() ->> 'email'))
  on conflict (email) do update
    set invite_hash = excluded.invite_hash, invite_expires = excluded.invite_expires;
  return v_code;
end $$;

-- An admin who can't sign in any more (or an invite that went astray): drop any
-- login that exists for the address and hand back a fresh invite link. Their
-- admin row (and owner flag) stays.
create or replace function public.admin_reset(p_email text)
returns text language plpgsql security definer set search_path = public as $$
declare v_email text := lower(btrim(coalesce(p_email, ''))); v_code text; v_uid uuid;
begin
  if not public.is_owner() then raise exception 'Only an owner can reset an admin.'; end if;
  if v_email = lower(coalesce(auth.jwt() ->> 'email', '')) then raise exception 'You can''t reset your own sign-in here. Use "Forgot password?" instead.'; end if;
  select user_id into v_uid from public.reviewers where email = v_email;
  if not found then raise exception '% is not on the admin list.', v_email; end if;
  v_code := replace(gen_random_uuid()::text, '-', '');
  update public.reviewers set user_id = null, invite_hash = public.admin_code_hash(v_code), invite_expires = now() + interval '7 days' where email = v_email;
  delete from auth.users where id = v_uid or lower(email) = v_email;
  return v_code;
end $$;

-- Take an admin off the list. Their access ends at once; their login is deleted
-- too when the database allows it (returns false if the login had to be left).
create or replace function public.admin_remove(p_email text)
returns boolean language plpgsql security definer set search_path = public as $$
declare v_email text := lower(btrim(coalesce(p_email, ''))); v_uid uuid;
begin
  if not public.is_owner() then raise exception 'Only an owner can remove admins.'; end if;
  if v_email = lower(coalesce(auth.jwt() ->> 'email', '')) then raise exception 'You can''t remove yourself. Ask another owner.'; end if;
  delete from public.reviewers where email = v_email returning user_id into v_uid;
  if not found then raise exception '% is not on the admin list.', v_email; end if;
  begin delete from auth.users where id = v_uid or lower(email) = v_email;
  exception when others then return false; end;
  return true;
end $$;

-- Owner on/off. Not on yourself, so there is always at least one owner left.
create or replace function public.admin_set_owner(p_email text, p_owner boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_email text := lower(btrim(coalesce(p_email, '')));
begin
  if not public.is_owner() then raise exception 'Only an owner can change owners.'; end if;
  if v_email = lower(coalesce(auth.jwt() ->> 'email', '')) then raise exception 'You can''t change your own owner setting. Ask another owner.'; end if;
  update public.reviewers set owner = coalesce(p_owner, false) where email = v_email;
  if not found then raise exception '% is not on the admin list.', v_email; end if;
end $$;

-- Called by the page right after the invited person signs up (or signs in):
-- links their login to their row if the code matches. Wrong or expired → false.
create or replace function public.admin_claim(p_code text)
returns boolean language plpgsql security definer set search_path = public as $$
declare v_email text := lower(coalesce(auth.jwt() ->> 'email', '')); v_uid uuid := auth.uid();
begin
  if v_uid is null or v_email = '' or coalesce(p_code, '') = '' then return false; end if;
  update public.reviewers
     set user_id = v_uid, invite_hash = null, invite_expires = null
   where email = v_email and user_id is null
     and invite_hash = public.admin_code_hash(p_code) and invite_expires > now();
  return found;
end $$;

-- Supabase Auth hook (Authentication → Hooks → Before User Created). Keeps
-- strangers from creating accounts at all now that signups are on: a signup is
-- let through only for a listed address that carries its unexpired invite code.
-- This is tidiness, not the lock — admin_claim() is the lock, and it holds even
-- if this hook is switched off.
create or replace function public.hook_before_user_created(event jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_email text := lower(coalesce(event -> 'user' ->> 'email', ''));
        v_code  text := coalesce(event -> 'user' -> 'user_metadata' ->> 'invite', event -> 'user' -> 'raw_user_meta_data' ->> 'invite', '');
begin
  if v_code <> '' and exists (select 1 from public.reviewers
                               where email = v_email and user_id is null
                                 and invite_hash = public.admin_code_hash(v_code) and invite_expires > now()) then
    return '{}'::jsonb;
  end if;
  return jsonb_build_object('error', jsonb_build_object('http_code', 403,
    'message', 'Tessa accounts are by invite only. Open the invite link you were sent and use the address it was made for.'));
end $$;

-- ---------- Assignee ----------
-- Who a card can be assigned to, and the name to show for them. Readable by the
-- whole team (passphrase or admin) so filers can see "Handled by ...". It gives
-- out a name and an opaque id, never an address.
create or replace function public.assignees()
returns table (id uuid, name text)
language sql stable security definer set search_path = public as $$
  select r.id,
         coalesce(nullif(btrim(r.name), ''), initcap(regexp_replace(split_part(r.email, '@', 1), '[._+-].*$', '')))
    from public.reviewers r
   where r.user_id is not null and public.has_access()
   order by 2;
$$;

-- An admin sets the name the team sees for them. Their own row only.
create or replace function public.admin_set_my_name(p_name text)
returns text language plpgsql security definer set search_path = public as $$
declare v_name text := nullif(left(btrim(regexp_replace(coalesce(p_name, ''), '[[:space:]]+', ' ', 'g')), 40), '');
begin
  if not public.is_reviewer() then raise exception 'Only an admin can set an admin name.'; end if;
  update public.reviewers set name = v_name
   where email = lower(coalesce(auth.jwt() ->> 'email', '')) and user_id = auth.uid();
  return v_name;
end $$;

revoke execute on function public.admin_set_my_name(text)            from public, anon;
grant  execute on function public.admin_set_my_name(text)            to authenticated;
grant  execute on function public.assignees()                        to anon, authenticated;

revoke execute on function public.admin_list()                       from public, anon;
revoke execute on function public.admin_invite(text, boolean)        from public, anon;
revoke execute on function public.admin_reset(text)                  from public, anon;
revoke execute on function public.admin_remove(text)                 from public, anon;
revoke execute on function public.admin_set_owner(text, boolean)     from public, anon;
revoke execute on function public.admin_claim(text)                  from public, anon;
revoke execute on function public.hook_before_user_created(jsonb)    from public, anon, authenticated;
grant  execute on function public.admin_list()                       to authenticated;
grant  execute on function public.admin_invite(text, boolean)        to authenticated;
grant  execute on function public.admin_reset(text)                  to authenticated;
grant  execute on function public.admin_remove(text)                 to authenticated;
grant  execute on function public.admin_set_owner(text, boolean)     to authenticated;
grant  execute on function public.admin_claim(text)                  to authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    grant usage on schema public to supabase_auth_admin;
    grant execute on function public.hook_before_user_created(jsonb) to supabase_auth_admin;
  end if;
end $$;

-- ---------- Storage: the screenshots bucket ----------
-- Public bucket: an object is served by its URL, and the paths are unguessable
-- (card uuid + timestamp). There is deliberately no select policy, so nobody
-- can list the bucket; the only index of paths is the screenshots table, which
-- needs the passphrase. Uploads can't be gated by the passphrase (the storage
-- service doesn't pass headers through), so the bucket caps size and type.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('screenshots', 'screenshots', true, 20971520, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public = true, file_size_limit = 20971520;

drop policy if exists "screenshots public read"   on storage.objects;
drop policy if exists "screenshots anyone uploads" on storage.objects;
drop policy if exists "screenshots reviewer deletes" on storage.objects;
create policy "screenshots anyone uploads"   on storage.objects for insert to anon, authenticated with check (bucket_id = 'screenshots');
create policy "screenshots reviewer deletes" on storage.objects for delete to authenticated using (bucket_id = 'screenshots' and public.is_reviewer());

-- ---------- Attachments: the files bucket ----------
-- Editors attach data files (CSV / XLSX / TXT / MD) that ride along in the export
-- bundle. Same shape as screenshots: public bucket, unguessable paths, no listing,
-- referenced only by the attachments table (which needs the passphrase). Uploads
-- can't be passphrase-gated (storage doesn't pass headers), so the bucket caps
-- size (10 MB) and type.

create table if not exists public.attachments (
  id            uuid primary key default gen_random_uuid(),
  card_id       uuid not null references public.cards(id) on delete cascade,
  storage_path  text not null,
  filename      text not null,
  mime          text not null default '',
  size          integer not null default 0,
  sort          integer not null default 0,
  created_at    timestamptz not null default now()
);
create index if not exists attachments_card_idx on public.attachments(card_id);

alter table public.attachments enable row level security;
drop policy if exists att_read   on public.attachments;
drop policy if exists att_insert on public.attachments;
drop policy if exists att_delete on public.attachments;
create policy att_read   on public.attachments for select to anon, authenticated using (public.has_access());
create policy att_insert on public.attachments for insert to anon, authenticated with check (public.has_access());
create policy att_delete on public.attachments for delete to authenticated using (public.is_reviewer());

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('attachments', 'attachments', true, 10485760, array['text/csv','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet','text/plain','text/markdown'])
on conflict (id) do update set public = true, file_size_limit = 10485760, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "attachments anyone uploads"   on storage.objects;
drop policy if exists "attachments reviewer deletes" on storage.objects;
create policy "attachments anyone uploads"   on storage.objects for insert to anon, authenticated with check (bucket_id = 'attachments');
create policy "attachments reviewer deletes" on storage.objects for delete to authenticated using (bucket_id = 'attachments' and public.is_reviewer());

-- Now run seed.sql.

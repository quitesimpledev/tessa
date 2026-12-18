# Tessa

Issue cards for a small team's apps. Editors file cards against a project, a reviewer triages them, selected cards export as a markdown batch an AI agent can act on, and the agent's report comes back in to close the loop.

What's here:

- `index.html` — the whole app. Vanilla JS, no build step. With `CONFIG` empty it runs on local demo data; with a Supabase URL and anon key it is the real thing.
- `schema.sql` — tables, triggers, row-level security, the screenshots bucket. Paste into the Supabase SQL editor once.
- `vendor/` — supabase-js and JSZip, pinned and served from this repo rather than a CDN, and the three fonts (`vendor/fonts/`, OFL-licensed). The page loads nothing from outside its own origin except the database.
- `.github/workflows/keepalive.yml` — one API call a day so the free-tier database isn't paused for inactivity. Needs no secrets; see the comments in the file.

Not here on purpose: `seed.sql` (the team passphrase, reviewer list and project list) stays outside the repo.

## Setup

### 1. Supabase (10 minutes)

1. Sign up at supabase.com (GitHub login works). New project: name `tessa`, region West EU, any database password (you never type it again).
2. SQL Editor → New query → paste all of `schema.sql` → Run. Then a second query with `seed.sql`, after setting the passphrase, the first owner's email and the project list in it.
3. Authentication → URL Configuration: set **Site URL** to the GitHub Pages URL from step 2 once you have it (`https://<username>.github.io/tessa/`) and add `https://<username>.github.io/tessa/**` under **Redirect URLs**. Supabase treats the Site URL as origin-only, so without the redirect entry the sign-in link lands on the domain root (a 404 on GitHub Pages).
4. Admin sign-in is email + password. Create the **first owner** by hand: Authentication → Users → Add user → *Create new user* (email, password, **Auto Confirm User** on), then run `seed.sql` again — it links that login to the owner's row. Every later admin is added in the app (see *Admins* below), not here.
5. Authentication → Hooks → **Before User Created** → Postgres function `public.hook_before_user_created` → enable. Then Authentication → Sign In / Providers → Email: **Allow new users to sign up** on, **Confirm email** off. In that order, so signups are never open without the hook. The hook lets a signup through only for a listed address that carries its invite code. "Forgot password?" sends one email, and Supabase's built-in mailer only delivers to members of your Supabase organization (2 an hour); everyone else gets a fresh invite link from an owner instead.
6. Project Settings → API: copy **Project URL** and the **anon public** key into `CONFIG` at the top of `index.html`.

Supabase free projects pause after about a week without traffic. The `keepalive` workflow in this repo pings the database once a day from GitHub Actions so that doesn't happen; it starts working as soon as the repo is on GitHub with `CONFIG` filled in. GitHub switches scheduled workflows off after 60 days without a commit (it emails first) — re-enable it from the Actions tab.

### 2. GitHub Pages (5 minutes)

1. Create an empty public repo named `tessa`.
2. Push `index.html`, `schema.sql`, `README.md`, `vendor/` and `.github/`. Never `seed.sql`.
3. Settings → Pages → Source: *Deploy from a branch*, branch `main`, folder `/ (root)`. The page is live at `https://<username>.github.io/tessa/` within a minute or two.

Updating the app afterwards is pushing a new `index.html`.

## How it works

**Filers** open the link, type the team passphrase once per device, pick a project (asked on first visit, remembered after), give their name once, and add cards. No login. Cards waiting on a filer — a reviewer question, or a fix to confirm — are listed at the top of the page whichever project is selected. They can also reply when a card is *Needs info*, and confirm or send back a card that is *Implemented*. Those are the only changes a filer can make; a database trigger enforces it regardless of what the page sends.

**Admins** ("reviewers" in the code and database) sign in with email and password; the session persists on the device. They triage, edit, manage projects, export and paste reports.

**Assignee.** Any admin can assign a card to an admin — from the card's Triage box, or for several cards at once from the selection bar on Review — and filter Review by *Assigned to me*, *Unassigned* or a person. Filers can't assign; on an assigned card they see a read-only *Handled by* line. A card stores an opaque id, and the team is shown a display name (the admin sets it under *Your name*; until then it's derived from their address), so admin addresses never reach filers. Removing an admin unassigns their cards.

**Owners** are admins who can also manage the admin list, in the **Admins** tab. *Add admin* takes an address and shows a one-time invite link (`…/#invite=CODE`) for the owner to send by hand — the app sends no email. The invited person opens it, types that address and chooses a password, and is in. A link works once, for that address only, for seven days; the address isn't in the link and only a hash of the code is stored. From a row's menu an owner can make a new link, reset someone's sign-in, switch the owner role, or remove them. Nobody can act on their own row, so an owner always remains.

**Export** takes *new* cards only. It creates a batch, writes one markdown file per project (routing block from the project record, then the cards), zips it with the screenshots, and sets the cards to *In progress* with the batch id stamped on them.

**Report-back**: the agent ends with one line per card — `PLZ-014 — done — what changed`. The reviewer opens the batch, pastes those lines, previews and applies. The parser is forgiving: bullets, bold, `-`/`:`/`|` separators and table rows all read, a line that doesn't start with a card ID continues the previous card's note, and headings and preamble are ignored. `done` → Implemented, `skipped`/`blocked` → Needs info, `rejected` → Rejected; the text becomes the reviewer note.

Statuses: new → needs info | rejected | in progress → implemented → verified.

## Card IDs

`PREFIX-NNN`, assigned by a database trigger that locks the project row, so two filers at once never collide. Moving a card to another project gives it a new id under that prefix and keeps the old one in `moved_from`. Prefixes are permanent once a project has cards.

## Data model

```
projects    id, name, prefix, repo, content_path, agent_notes, active, seq
cards       id, display_id, project_id, type, priority, status, title, "where",
            description, current_text, proposed_text, steps, expected, actual,
            filer_name, filer_reply, reviewer_note, batch_id, assignee_id (→ reviewers.id),
            edited_by, edited_at, original (jsonb), moved_from, created_at, updated_at
screenshots id, card_id, storage_path, sort         (files live in the public `screenshots` bucket)
batches     id, no, project_id, card_ids[], exported_by, report, reported_at, created_at
reviewers   email, id (what a card's assignee points at), name (shown to the team), owner,
            user_id (the linked login), invite_hash, invite_expires, added_by, added_at
settings    key, value                              (the passphrase; no API access at all)
```

`where` is a reserved word in SQL — quote it in hand-written queries. Through supabase-js it is just a field.

## Security model

The anon key is public; the team passphrase is not. The page sends the passphrase as a request header and every everyday row-level-security policy requires it (`has_key()`), so without it the API returns nothing and accepts nothing. With it, visitors can read projects, cards and batches, insert cards and screenshots, and update cards — but the `cards_filer_guard` trigger limits a non-reviewer update to `filer_reply` and three status transitions (implemented → verified, implemented → new, needs info → new). Admins get everything — and being an admin takes three things at once (`is_reviewer()`): signed in, address in `reviewers`, and that row linked to this very login. The link is made only by `admin_claim()` with a valid invite code, so creating an account for a listed address grants nothing. The list itself has no write policy; changes go through `admin_*` functions that check for an owner. The service key never touches the browser. The page carries `noindex`, and the data is never in this repo.

Screenshots sit in a public bucket under unguessable paths; the bucket can't be listed (no select policy), and the only index of paths is the `screenshots` table, which needs the passphrase. Uploads can't be gated by the passphrase, so the bucket caps file size and type.

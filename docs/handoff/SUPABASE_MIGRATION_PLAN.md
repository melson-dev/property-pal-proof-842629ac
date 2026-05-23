# Own-Supabase Proof Migration Plan

Distilled action steps. See `.lovable/plan.md` for the full reasoning
and trade-off discussion.

## Goal

Move from Lovable Cloud managed Supabase to a Supabase project owned by
the user's account, while keeping Lovable for development, previews,
and code generation. Proof first; production cutover later.

## Sequence

### Step 1 — Handoff pack (current step)

Create `docs/handoff/**`. Commit. No code changes, no SQL, no env
changes.

### Step 2 — GitHub sync

From the current Lovable project:
- Plus (+) → GitHub → Connect project → create new repo
  (suggested name: `crm-proof`).
- Wait for initial sync.
- Verify `docs/handoff/**` lands in the repo.

### Step 3 — Create own Supabase project

In the user's Supabase account:
- Create organization (long-term billing/ownership boundary).
- Create project inside the org:
  - **Region:** `eu-west-1` (Ireland), matches current.
  - **Tier:** Free for proof. Upgrade to Pro only when cutting over.
- Enable extensions: `pgcrypto` (Gate 1 migration installs into
  `extensions` schema); verify `pg_trgm` need by inspecting
  `docs/gate3-migrations/0023_gate3_indexes.sql`.
- Auth settings:
  - Email/password: enabled, confirm email ON, no auto-confirm.
  - Google OAuth: enabled (Google Cloud OAuth client id+secret +
    redirect URL pointing at new Supabase project's auth callback).
  - Anonymous sign-ins: disabled.
  - HIBP leaked-password check: enabled.
  - Site URL: set after new Lovable project's preview URL is known.
- Storage buckets are created by Gate 2 migration `0010` — no manual
  creation needed.
- Collect keys (Project Settings → API & Database):
  - Project URL
  - Publishable (anon) key
  - Service role key (server-only)
  - Project ref
  - DB connection string (session pooler, port 5432, role `postgres`)
    — used locally for `psql -f`, then discarded.

### Step 4 — Create new Lovable proof project

- Workspace: **current workspace** for the proof. A long-term product
  workspace can be created later; project transfer preserves chat and
  history.
- DO NOT click "Enable Lovable Cloud" in the new project. Cloud
  enablement is one-way and would re-bind to a managed Supabase.
- Connect Supabase via **Connectors → Supabase** to the new own
  Supabase project.
- The Supabase integration regenerates
  `src/integrations/supabase/{client.ts,client.server.ts,auth-middleware.ts,auth-attacher.ts,types.ts}`
  and `.env` against the new project.

### Step 5 — Bring the code in

Two options:
- **A (recommended):** create the new Lovable project from the same
  GitHub repo (new-project-from-repo flow).
- **B:** create new Lovable project blank, push the repo contents into
  the new project's repo from a local clone.

Before the new project's first chat turn, locally remove the Cloud-
managed files so the connector regenerates them clean:
- `src/integrations/supabase/client.ts`
- `src/integrations/supabase/client.server.ts`
- `src/integrations/supabase/auth-middleware.ts`
- `src/integrations/supabase/auth-attacher.ts`
- `src/integrations/supabase/types.ts`
- `.env`
- `supabase/config.toml` `project_id` line.

### Step 6 — Replay migrations

Follow `DATABASE_MIGRATION_ORDER.md` exactly. Use `psql -f` against the
new DB URL, file by file, stopping on any error.

Critically: apply `/mnt/documents/gate4a_rpc_consolidated.sql` as ONE
script with its single outer transaction intact. No chunking.

Verify SHA-256: `439cd698ee4479c9a2acf9d19e8c9fc60997c8c4c4a25d52fe354d8483875f81`.
(Re-baselined after provenance review; prior unreproducible handoff SHA
`92b9841015fd940019370b38eb5259fcbfdb278eb472bb1d9dcfeded469185f7` is
superseded. Surface: **13 private mutation cores + 14 public wrappers,
`default_list` is a public read RPC.**)

After the full replay:
- Run `supabase--linter` (or dashboard linter); resolve all ERROR-level
  findings.
- Bootstrap the first platform admin via the seed template (signup +
  email confirm first, then run the filled-in template).

### Step 7 — Run the test plan

Follow `TEST_EXPECTATIONS.md`. "Green" means every row in that doc
passes on the new project on a fresh-signup account.

### Step 8 — Cutover decision

Once green AND after one calm review pass:
- Keep the new proof project as the working surface.
- Keep the old Cloud project as untouched fallback for 30 days.
- After 30 days of stable operation on the new project, archive the
  Cloud project.

If cutover is for the *real* long-term product (not just proof),
recommendation is to create a **second** Supabase project (Pro tier) and
a **second** Lovable project in a dedicated product workspace — see
`.lovable/plan.md` §10 for the throwaway-proof-first rationale.

## Hard constraints throughout

- Current Lovable Cloud project stays intact as fallback.
- No service-role keys in browser code.
- No secrets in this handoff pack or committed files.
- No skipping the Gate 4A RPC single-transaction rule.
- No premature work on Gate 4B / Customer Memory / Activities / UI
  changes before the new project is green.

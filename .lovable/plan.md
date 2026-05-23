# Own-Supabase Proof Migration — Execution Plan

**Scope:** Planning only. No project created, no SQL applied, no env changed, no Gate 4A RPC apply. Current Lovable Cloud project remains intact as fallback throughout.

**Goal shape:** Lovable for dev / preview / code generation + your own Supabase for DB / auth / storage ownership. Proof first, production cutover later.

---

## 1. Lovable history & context preservation

**What does NOT carry across to a new Lovable project:**
- Chat history — scoped to project ID; not transferable, not readable from another project.
- Version history (Lovable's per-project snapshots) — scoped to project ID; not transferable.
- `mem://` project memory — scoped to project ID.
- Lovable Cloud backend (Supabase ref `temnpjwyltxlycmhlwxv`) — bound to this project, cannot be detached.

**What DOES carry across:**
- Source code (via GitHub sync or Download codebase).
- `docs/**` (all gate planning, migrations, tests, RPC artifacts).
- `.lovable/plan.md`.
- `mem://~user` (cross-session user preferences).

**Conclusion:** The new project starts with a blank chat and blank version history. The only reliable handoff is a **handoff pack committed into the repo** before opening the new project, so the new chat can read it as `<codebase-context>` on turn 1.

**Safest handoff method:**
1. Build the handoff pack in the **current** project (so Cloud-managed types/clients are still authoritative for reference).
2. Push to GitHub from the current project.
3. Create the new Lovable project from that GitHub repo (or fresh + paste).
4. First message in the new project: "Read `docs/handoff/LOVABLE_HANDOFF_PROMPT.md` and confirm understanding before any action."

---

## 2. Handoff pack — exact files to create

All under `docs/handoff/` so they survive any code reorg. Created in the current project, committed, then read first in the new project.

| File | Purpose |
|---|---|
| `LOVABLE_HANDOFF_PROMPT.md` | The literal first-message prompt for the new project. Points at every other file in order. States "do not execute, read first." |
| `PROJECT_CONTEXT.md` | Product purpose (real-estate CRM intended as sellable SaaS), target users, language posture (EN code / TR-capable UI), solo-first then multi-tenant. |
| `ARCHITECTURE_OVERVIEW.md` | TanStack Start v1 + Cloudflare Workers runtime, Supabase (DB/auth/storage), `createServerFn` as primary backend surface, no edge functions for app logic, owner-private + workspace model, service-role RPC pattern. |
| `GATE_STATUS.md` | Per-gate status: Gate 1 ✅ applied, Gate 2 ✅ applied, Gate 3 ✅ applied, Gate 4-0 ✅ applied, Gate 4A schema/seed/app_events ✅ applied, **Gate 4A RPC ✅ applied & verified on own-Supabase proof DB**, Gate 4B not started. |
| `DATABASE_MIGRATION_ORDER.md` | Exact replay order with file paths (see §6). |
| `SECURITY_INVARIANTS.md` | RLS-enabled tables, service-role-only RPCs, owner-private rules, append-only `app_events`, immutability triggers, no client DML on `storage_upload_intents` / `rate_limit_counters`, no FK to `auth.users` for audit tables. |
| `CURRENT_STATUS.md` | What's working in the live UI today (contacts, customers, trash/restore), what's wired but unverified, what's blocked (Gate 4A RPC apply path). |
| `SUPABASE_MIGRATION_PLAN.md` | This document, distilled to action steps. |
| `ROADMAP.md` | Gate 4A RPC apply → Gate 4B → Customer Memory → Activities → Properties → billing/plan limits. |
| `KNOWN_BLOCKERS.md` | Cloud apply path mechanics, why migration is being attempted, what is paused, what must not be changed without approval. |
| `TEST_EXPECTATIONS.md` | Vitest suites under `src/lib/tests/**`, what they cover, how to run, what "green" means per gate. |

**Critical rule for the pack:** no secrets, no service-role keys, no connection strings, no real user UUIDs. Only structural/architectural facts.

---

## 3. Own Supabase setup (your account)

**Account & project:**
1. Sign up / log in at supabase.com with the email you want to own this long-term.
2. Create organization first (this is your billing & ownership boundary — name it for the product, not personal).
3. New project inside that org.

**Region:** `eu-west-1` (Ireland) — matches current Lovable Cloud region, keeps latency identical for EU users and avoids any locale/timezone drift in proof testing.

**Tier for proof phase:** **Free.** Reasons:
- Proof migration carries no real customer data.
- Free includes Postgres + auth + storage + 500 MB DB + 1 GB storage + 50k MAU — far above proof needs.
- You can upgrade to Pro in place (no migration) once you cut over for real (Pro adds PITR, 7-day log retention, daily backups, no auto-pause — all production concerns, not proof concerns).

**Extensions to enable (Database → Extensions):**
- `pgcrypto` (in `extensions` schema — Gate 1 migration installs this; just confirm the schema exists / will be created).
- `pg_trgm` if Gate 3 search uses it (check `0023_gate3_indexes.sql`).
- Nothing else unless a migration file requests it.

**Auth settings (Authentication → Providers / Settings):**
- Email/password: **enabled**, confirm email **ON** (do NOT enable auto-confirm — matches current security posture).
- Google OAuth: **enabled** (matches current default). You'll need Google Cloud OAuth client ID + secret; configure redirect to your new project's auth callback URL.
- Anonymous sign-ins: **disabled**.
- Password leaked-password protection (HIBP): **enabled**.
- Site URL: leave blank until new Lovable preview URL is known, then set.

**Storage buckets** (mirror current — Gate 2 migration `0010` creates these, but verify after replay):
- `property-photos` — private, 15 MB, image/jpeg|png|webp|heic|heif.
- `generated-documents` — private, 25 MB, application/pdf.
- `temp-uploads` — private, 25 MB, images + pdf.
- `public-assets` — **public**, 5 MB, images + svg + woff2 + css.

**Secrets/keys you will collect from the new project (Project Settings → API & Database):**
- Project URL → `SUPABASE_URL` + `VITE_SUPABASE_URL`.
- Publishable (anon) key → `SUPABASE_PUBLISHABLE_KEY` + `VITE_SUPABASE_PUBLISHABLE_KEY`.
- Service role key → `SUPABASE_SERVICE_ROLE_KEY` (server-only, never `VITE_`).
- Project ref → `VITE_SUPABASE_PROJECT_ID`.
- DB connection string (session pooler, port 5432, role `postgres`) → for `psql -f` migration apply. **Not** stored in app secrets; used only from your laptop during migration apply, then discarded.

---

## 4. New Lovable project setup

**Workspace choice:** Create the proof project in the **current workspace** for now. Reasoning:
- Transfer-to-workspace is a true move (preserves project ID, chat, version history) and is reversible — you can move the proof project to a long-term workspace later without losing anything.
- Deciding the long-term workspace before the proof works is premature; you may want a dedicated product workspace only once you've validated the architecture survives the move off Cloud.

**Connecting to your own Supabase (NOT Lovable Cloud):**
1. In the new Lovable project, **do not** click "Enable Lovable Cloud" — this is one-way and would re-bind you to a managed Supabase.
2. Instead, open **Connectors** → **Supabase** → connect your Supabase account → select your new project.
3. Lovable will then auto-generate `src/integrations/supabase/client.ts`, `client.server.ts`, `auth-middleware.ts`, `auth-attacher.ts`, `types.ts` against **your** project, and populate `.env` with your URL + anon key. Service-role key goes into runtime secrets via the secrets tool.

**What stays the same vs Lovable Cloud:**
- Lovable chat, code generation, previews, GitHub sync, AI Gateway (`LOVABLE_API_KEY`), version history.
- TanStack Start runtime, `createServerFn`, all app code.

**What changes vs Lovable Cloud:**
- You own the Supabase dashboard, billing, backups, PITR, upgrade timing.
- Migrations can be applied by you via `psql -f` against your DB URL — no agent apply-tool blocker.
- `supabase--migration` agent tool: behavior depends on the connector; expect the safe assumption that you'll apply schema changes yourself via `psql` and the agent only authors SQL files. Confirm on first attempt.
- `supabase--read_query`, `supabase--linter`, `supabase--cloud_status` may or may not be available depending on connector capabilities — fall back to `psql` and dashboard SQL editor.
- No auto-pause / sleep concerns on Free for active projects (auto-pause hits after 1 week inactivity).

---

## 5. GitHub / code migration

**Recommended path:**
1. In current project: Plus (+) → GitHub → Connect project → create new repo (e.g. `crm-proof`).
2. Wait for initial sync.
3. Clone locally, verify `docs/handoff/**` is present.
4. Create new Lovable project → connect it to the **same** GitHub repo (Lovable supports new-project-from-repo via GitHub connect flow) **OR** create new Lovable project blank, push the repo contents into the new project's repo from your laptop.

**Files to preserve verbatim:**
- `docs/**` (all gate planning, migrations, tests, RPC artifacts, handoff pack).
- `src/components/**`, `src/routes/**`, `src/lib/**` except Cloud-managed clients.
- `src/hooks/**`, `src/styles.css`, `tailwind.config.*` if present, `components.json`.
- `package.json`, `bun.lockb`, `tsconfig.json`, `vite.config.ts`, `vitest.config.ts`, `wrangler.jsonc`, `eslint.config.js`, `.prettierrc`, `.prettierignore`, `bunfig.toml`.
- `supabase/seeds/template/**`, `supabase/tests/**`, `supabase/config.toml` (project_id will be regenerated — see below).
- `.lovable/plan.md`, `.lovable/project.json` (project.json will be regenerated by Lovable).

**Files that MUST be regenerated by the new project (do NOT carry over):**
- `src/integrations/supabase/client.ts`
- `src/integrations/supabase/client.server.ts`
- `src/integrations/supabase/auth-middleware.ts`
- `src/integrations/supabase/auth-attacher.ts`
- `src/integrations/supabase/types.ts`
- `.env`
- `supabase/config.toml` `project_id` line.

**How to avoid carrying bad Cloud-managed artifacts:**
- Before first Lovable turn in the new project, locally `git rm` the 5 files above + `.env` + delete the `project_id` line in `supabase/config.toml`, commit, push.
- New Lovable project + Supabase connector will regenerate them against your project on first action.

---

## 6. Database migration — exact replay order

Apply each file as one `psql -f` invocation against your new project's connection string, in this order, stopping on any error:

```
docs/gate1-migrations/0001_extensions_and_schemas.sql
docs/gate1-migrations/0002_enums.sql
docs/gate1-migrations/0003_tables.sql
docs/gate1-migrations/0004_functions_private.sql
docs/gate1-migrations/0005_functions_public.sql
docs/gate1-migrations/0006_triggers.sql
docs/gate1-migrations/0007_rls_policies.sql
docs/gate1-migrations/0008_grants.sql
docs/gate1-migrations/0009_gate1_corrective_spec_alignment.sql
docs/gate2-migrations/0010_gate2_storage_buckets.sql
docs/gate2-migrations/0011_gate2_storage_helpers.sql
docs/gate2-migrations/0012_gate2_storage_policies.sql
docs/gate2-migrations/0013_gate2_app_events.sql
docs/gate2-migrations/0014_gate2_storage_upload_intents.sql
docs/gate2-migrations/0015_gate2_rate_limit.sql
docs/gate2-migrations/0016_gate2_grants.sql
docs/gate3-migrations/0020_gate3_extensions_enums.sql
docs/gate3-migrations/0021_gate3_contacts_table.sql
docs/gate3-migrations/0022_gate3_customers_table.sql
docs/gate3-migrations/0023_gate3_indexes.sql
docs/gate3-migrations/0024_gate3_helpers.sql
docs/gate3-migrations/0025_gate3_triggers.sql
docs/gate3-migrations/0026_gate3_rls.sql
docs/gate3-migrations/0027_gate3_app_events_check.sql
docs/gate3-migrations/0028_gate3_rpcs.sql
docs/gate4-0-migrations/0030_gate4_0_enums.sql
docs/gate4-0-migrations/0031_gate4_0_vocabulary_terms.sql
docs/gate4-0-migrations/0032_gate4_0_areas.sql
docs/gate4-0-migrations/0033_gate4_0_feature_tags.sql
docs/gate4-0-migrations/0035_gate4_0_rls_grants.sql
docs/gate4a-migrations/0040_gate4a_vocab_category_premigration.sql
docs/gate4a-migrations/0041_gate4a_customer_requests.sql
docs/gate4a-migrations/0042_gate4a_customer_request_joins.sql
docs/gate4a-migrations/0043_gate4a_rls_grants.sql
docs/gate4a-seed-migrations/0048_gate4a_customer_request_status_seed.sql
docs/gate4a-app-events-migrations/0050_gate4a_app_events_check.sql
/mnt/documents/gate4a_rpc_consolidated.sql        ← single-shot, single outer transaction (contains 0052–0057 + 0060)
```

> **Canonical replay order lives in `docs/handoff/DATABASE_MIGRATION_ORDER.md`.**
> The list above is a historical snapshot; if it disagrees with the
> handoff doc, the handoff doc wins. In particular: the Gate 3 / 4-0 /
> 4A baseline corrective-grant migrations (`0029`, `0030`, `0037`,
> `0051`) and the fact that `0060_gate4a_area_weight_check.sql` is now
> **embedded inside** the consolidated Gate 4A RPC artifact (not a
> separate post-artifact apply step) are reflected canonically there.

(Seed manifests `0034`, `0044`, `0045`, `0046`, `0047`, `0049`, `0058`, `0059` are markdown specs, not SQL — skip in replay.)

**Gate 4A RPC consolidated artifact:** YES, `psql -f /mnt/documents/gate4a_rpc_consolidated.sql "$YOUR_NEW_DB_URL"` is the intended path. It runs as DB owner / migration role under your control, single outer transaction intact, no chunking. This is exactly what was blocked on Cloud.


**Bootstrap admin:** After all SQL, manually run a filled-in copy of `supabase/seeds/template/0001_bootstrap_platform_admin.sql.template` with the auth user UUID of the first signed-up admin in your new project.

**Verification queries to run after replay:** see `TEST_EXPECTATIONS.md` (object inventory, function inventory, RLS posture, grants posture, trigger inventory, enum values, seed counts). Then run `supabase--linter` (or dashboard linter) and resolve any findings.

---

## 7. Existing data

**Recommendation: treat current data as disposable.** It is dev-only, no real customers, no real properties. Proof migration should start with an empty DB + fresh bootstrap admin + a few hand-created test rows.

**If you ever decide otherwise (NOT recommended for proof):**
- Tables: `pg_dump --data-only --schema=public --no-owner --no-acl` from current Cloud project → load into new project after schema replay.
- `auth.users`: Supabase does not officially support cross-project auth export; users would need to re-sign-up or you'd use Admin API `auth.admin.createUser` per-row with `email_confirm: true`. Painful and lossy (passwords don't migrate cleanly).
- Storage: `supabase storage` CLI or scripted download/upload via service-role keys on both ends.
- `app_events`: copy as data, but the bigserial IDs will start fresh in the new project — safe because append-only.

**For proof: skip all of the above.** Sign up fresh, bootstrap admin, seed 2-3 contacts/customers manually, test.

---

## 8. Test plan ("green" = all of these pass)

| Layer | Check |
|---|---|
| Schema | `\dt public.*`, `\df private.*`, `\df public.*`, enum values, trigger inventory — match current. |
| RLS | Policy inventory per table matches current; denial matrix from `docs/gate3-tests/**` and `docs/gate4a-rpc-migrations/0058_gate4a_rpc_tests.md` passes. |
| Grants | `0057_gate4a_rpc_grants_and_invariants.sql` post-conditions pass. |
| Auth | Email/password signup → email confirm → login. Google OAuth signup → login. `on_auth_user_created` trigger creates profile + personal workspace. |
| Contacts | Create / list / detail / edit / trash / restore from UI; `app_events` row appears per action. |
| Customers | Create-from-contact / list / detail / assign / change-status / trash / restore. |
| Gate 3 RPC | All `public.server_gate3_*` callable as the user; service-role-only invariants hold. |
| Gate 4A schema | `customer_requests` insert/update via direct table denied to authenticated; only via RPC works. |
| Gate 4A seed | `vocabulary_terms` count for `customer_request_status` matches seed manifest. |
| Gate 4A app_events | New event types from `0050` accepted; others rejected. |
| Gate 4A RPC | All 0053-0056 RPCs callable; 0057 invariants script returns clean. |
| Storage | Signed upload init → upload → validate → commit → signed read, all via server functions; direct client DML on `storage.objects` for private buckets denied. |
| Linter | `supabase--linter` (or dashboard) returns zero ERROR-level findings. |
| Vitest | `bunx vitest run` passes all `src/lib/tests/**` and `src/routes/api/public/cron/tests/**`. |
| Preview | New Lovable preview URL loads, login works, contacts/customers screens render real data. |
| Lovable integration | `supabase--read_query` (if available via connector) returns; agent can author further migrations against new DB. |

---

## 9. Cutover decision

**"Green" definition:** every row in §8 passes, on the new project, end-to-end, on a fresh sign-up account.

**When to continue on the new project:** once green AND you've slept on it once (no rush — current Cloud project is still the live fallback).

**What happens to the old Cloud project:**
- Keep it alive and untouched for 30 days as rollback safety net.
- After 30 days of stable operation on the new project, archive it (Lovable: remove project, or transfer to a "archive" workspace).
- Do NOT delete the Cloud Supabase backend during those 30 days — it's your rollback.

**Rollback / fallback plan:**
- During proof: trivial — just keep using the current project. The new project is additive.
- After cutover to new project but before archiving Cloud: switch DNS / preview link back to old project; new project's Supabase data created during the window is lost (acceptable for proof phase, plan around it for production).
- After Cloud archival: rollback is no longer practical — by then the new project has been load-bearing for 30+ days.

---

## 10. Recommendation

**Path: throwaway proof project first.**

Reasoning:
- This is the first time you'll exercise the Lovable-without-Cloud + own-Supabase combo. Unknown unknowns will surface (connector behavior, types regeneration cadence, migration tool availability against external Supabase).
- A throwaway proof project absorbs those unknowns without polluting your long-term product project's chat history / version history with debugging detours.
- Once the proof is green and you understand the workflow, create the **real** long-term project (in a dedicated product workspace) pointed at a **fresh** Supabase project (not the proof one — that one has debug artifacts and possibly a polluted auth.users table).

**Sequence:**
1. Build handoff pack in current project → commit → push to GitHub.
2. Create Supabase Project A (proof, free tier, eu-west-1) in your Supabase account.
3. Create Lovable Project P1 (proof) in current workspace → connect to Supabase Project A via connector → replay all migrations → apply Gate 4A RPC consolidated artifact → run §8 test plan.
4. If green: keep P1 + Project A alive for one week as the reference implementation. Use them to finalize the migration runbook.
5. Create Supabase Project B (production, Pro tier, eu-west-1).
6. Create Lovable Project P2 (long-term product) in a dedicated product workspace → connect to Project B → replay migrations using the runbook from step 4 → green per §8.
7. P2 + B is the new home. Current Cloud project stays as 30-day fallback. P1 + A archived after that.

**Safest path given this is a future sellable SaaS:** the throwaway proof + dedicated long-term project pattern. Two extra hours of setup to eliminate "I debugged my way through migration in the same project I'm going to sell" risk is cheap insurance.

---

## Confirmation

✅ No project created. ✅ No Supabase connected. ✅ No SQL applied. ✅ No env vars changed. ✅ Gate 4A RPC still paused. ✅ No code changes. ✅ Current project intact as fallback.

Awaiting your decision on whether to proceed with step 1 (build handoff pack in current project).

# Test Expectations — what "green" means

## Static tests (Vitest)

Run: `bunx vitest run`

Suites under `src/lib/tests/**` and
`src/routes/api/public/cron/tests/**`. Current suites include:
- `import-boundary.test.ts` — `client.server` must not be reachable
  from client bundles.
- `gate3-static.test.ts`, `gate3-errors.test.ts`,
  `gate3-runtime.test.ts`, `gate3-sanitize.test.ts`,
  `gate3f-ui-static.test.ts`.
- `storage-policies.test.ts`, `storage-server.test.ts`,
  `storage-server-audit-fail.test.ts`.
- `-cleanup-temp-uploads.test.ts` (cron route).

"Green" requires all of these to pass on the new project against the
new Supabase.

## Database / schema checks (post-replay)

Run via `psql` or `supabase--read_query`:

- **Object inventory:** every public/private table, function, trigger,
  enum, and index present in the current project also exists in the new
  project (compare `\dt`, `\df`, `\dT`, `\di`, `pg_trigger`).
- **RLS posture:** every CRM table has `relrowsecurity = true`.
  Policies match in name and quals.
- **Grants posture:** `pg_proc` + `pg_class` ACLs match for
  `authenticated`, `anon`, `service_role`. Specifically:
  - `public.server_gate3_*` and `public.server_gate4a_*` granted to
    `service_role` only.
  - `private.*` not granted to clients.
  - Read grants exist on profiles / workspaces / workspace_members /
    platform_admins / platform_admin_audit / app_events for
    `authenticated`.
- **Enum values:** `workspace_role`, `platform_admin_audit_action`,
  `customer_status`, `trash_reason`, area-level enum, and any Gate 4-0
  enums match.
- **Seed counts:** `vocabulary_terms` for category
  `customer_request_status` matches `0048` seed manifest. `areas` rows
  for the seeded country/province/district set match `0034`.
- **Triggers:** `on_auth_user_created` on `auth.users`,
  `*_set_updated_at`, immutability triggers, append-only triggers on
  `app_events` and `platform_admin_audit`, hierarchy/overlap guards on
  Gate 4-0 and Gate 4A joins.

## Gate-specific verification

### Gate 3 RPCs
- `public.server_gate3_contact_create` / `_update` / `_trash` /
  `_restore` callable from a server function as the authenticated user;
  rows appear; `app_events` entries land.
- `public.server_gate3_customer_create` from a contact; `_update`,
  `_assign`, `_change_status`, `_trash`, `_restore`.
- Direct client `INSERT` on `contacts` / `customers` denied.

### Gate 4A schema + seed + app_events
- `INSERT INTO public.customer_requests ...` as `authenticated` is
  denied by RLS.
- `vocabulary_terms` count for category `customer_request_status`
  matches `0048_gate4a_customer_request_status_seed.sql`.
- `INSERT INTO public.app_events (event_type, ...) VALUES
  ('customer_request.created', ...)` as `service_role` succeeds; an
  unknown `event_type` is rejected by the CHECK from `0050`.

### Gate 4A RPC (after consolidated apply)
- `0057_gate4a_rpc_grants_and_invariants.sql` post-conditions return
  clean.
- `0058_gate4a_rpc_tests.md` test matrix executed manually or via
  scripted equivalents — every row passes.
- `server_gate4a_customer_request_*` callable from a server function
  with explicit `_actor_user_id`; owner-private rules hold.

## RLS denial matrix (representative)

| Actor | Action | Expected |
|---|---|---|
| anon | SELECT contacts | denied |
| authenticated, non-member | SELECT contacts of other workspace | denied |
| authenticated, viewer | INSERT contact | denied (no client DML) |
| authenticated, agent (via RPC) | create own contact | allowed |
| authenticated, agent | UPDATE another agent's owner-private customer_request | denied |
| platform admin | SELECT app_events with workspace_id IS NULL | allowed |
| authenticated, member | SELECT app_events with workspace_id IS NULL | denied |
| anon | INSERT into storage.objects (private bucket) | denied |
| service_role | call server_consume_rate_limit | allowed |
| authenticated | call server_consume_rate_limit | denied |

## Storage tests

- Signed upload init → upload → validate → commit → signed read flow
  works end-to-end for `temp-uploads`.
- Direct client write to `storage.objects` for private buckets denied
  (T70 from Gate 2 tests).
- Path traversal attempts (`workspace/{uuid}/../escape`) rejected by
  `_internal_storage_workspace_id`.

## Auth tests

- Email/password signup → email confirmation → login works.
- Google OAuth signup → login works (via Lovable broker).
- New auth user triggers `on_auth_user_created` which creates one
  `profiles` row and one personal `workspaces` row with the user as
  owner in `workspace_members`.

## Supabase linter

- Run `supabase--linter` (if available via the connector) or dashboard
  linter.
- Zero ERROR-level findings.
- WARN-level findings reviewed and either resolved or documented in
  `KNOWN_BLOCKERS.md`.

## Preview smoke

- New Lovable project preview URL loads.
- Login works against new Supabase.
- `/contacts` lists, creates, edits, trashes, restores.
- `/customers` create-from-contact, assign, status change, trash,
  restore.
- Browser network tab shows no service-role key, no admin URL.

## What "green" means

All of the above pass on the new project, on a fresh-signup account,
with no manual workarounds. Then — and only then — the cutover
decision in `SUPABASE_MIGRATION_PLAN.md` Step 8 is made.

# Security Invariants

These rules are **non-negotiable.** Any change that weakens or removes
one of them requires explicit, plan-first approval.

## RLS

- **RLS is enabled on every user-data table** in `public.*`. Verify with
  `SELECT relname, relrowsecurity FROM pg_class WHERE relnamespace =
  'public'::regnamespace AND relkind = 'r';` — all CRM tables must have
  `relrowsecurity = true`.
- Tables with no client policies and RLS enabled (deny-by-default for
  clients): `storage_upload_intents`, `rate_limit_counters`. Access is
  service-role only.
- `app_events` SELECT policy: workspace members see their workspace
  rows; platform admins see everything including `workspace_id IS NULL`.
  Normal users see ZERO global rows.
- All `private.*` helpers are SECURITY DEFINER, `set search_path = ''`,
  and never grantable to `public` / `anon` / `authenticated`.

## Service-role-only RPCs

- The `public.server_*` RPC surface (Gate 3 today; Gate 4A once applied)
  is granted EXECUTE to `service_role` ONLY. Verify any added RPC
  follows this pattern; never grant to `authenticated`.
- Callers must be a `createServerFn` handler that has gone through
  `requireSupabaseAuth` middleware, so the `_actor_user_id` parameter
  is the validated user, not user-supplied input.

## SECURITY DEFINER rules

- Every SECURITY DEFINER function in `private.*` and `public.server_*`
  MUST declare `SET search_path = ''` and fully qualify every
  `schema.object` reference.
- No SECURITY DEFINER function calls `auth.uid()` from a service-role
  context — `auth.uid()` returns NULL when the call comes in as
  service_role. The actor identity must be passed in as
  `_actor_user_id uuid` and trusted from the server-fn caller.
- Public-schema wrappers exist only to enforce input shape and forward
  to the `private._internal_*` implementation.

## Owner-private direction (Talep / customer_requests)

- `customer_requests` rows are scoped to `workspace_id` AND owner-private
  by default: created_by / assigned_to determine non-admin visibility.
- Workspace admins/owners and platform admins may see all rows in their
  scope; agents/viewers see only their assigned/created rows.
- This is enforced both in RLS policies (defense in depth) and inside
  the `_internal_gate4a_customer_request_*` RPC bodies (primary).

## Workspace tenant boundary

- Every CRM row carries `workspace_id`. Cross-workspace reads/writes are
  forbidden at the RLS layer.
- The helper `public.current_user_is_workspace_member(_ws)` is the
  canonical client-side membership check.
- The helper `public.current_user_has_min_workspace_role(_ws, _min)` is
  the canonical client-side role check.

## Platform admin scope

- `current_user_is_platform_admin()` grants visibility for moderation
  and support purposes, NOT a backdoor to mutate CRM data.
- Platform admin has no escape hatch into the RPC write path — they
  must still be a workspace member with the appropriate role to
  create/update/trash/restore CRM data via the RPCs.
- `platform_admin_audit` is append-only (UPDATE/DELETE triggers throw).
  Grants/revokes are written through it.

## `app_events`

- Append-only (UPDATE/DELETE triggers throw, fires even for
  service-role).
- `event_type` is CHECK-constrained to an allow-list (see Gate 2
  `0013`, Gate 3 `0027`, Gate 4A `0050`).
- `metadata` jsonb MUST NOT contain PII: no raw names, emails, phone
  numbers, full addresses, notes, document contents. See
  `docs/gate4-security/event-metadata-allowlist.md` for the
  per-event-type allowed keys.
- `ip_hash` is a hash, never a raw IP. `user_agent` may be stored
  verbatim.
- No FK to `auth.users` or `workspaces` — audit rows must outlive
  subjects.

## Direct client DML denied

`authenticated` and `anon` roles have NO INSERT / UPDATE / DELETE on:
- `contacts`, `customers`
- `customer_requests` and its join tables
- `customer_request_features_required/excluded`,
  `customer_request_areas_preferred/excluded`
- `app_events`
- `storage_upload_intents`, `rate_limit_counters`
- `storage.objects` (in private buckets — gated by RLS helpers,
  writes only via signed upload URLs from server functions)
- `vocabulary_terms`, `areas`, `feature_tag` (admin-curated)
- `platform_admins` (managed via dedicated RPC, audited)

SELECT grants exist where read-via-RLS is intended.

## Storage

- Three private buckets (`property-photos`, `generated-documents`,
  `temp-uploads`) and one public bucket (`public-assets` —
  marketing/static only, never tenant data).
- Path convention for tenant objects: `workspace/{uuid}/...`. The
  `private._internal_storage_workspace_id(name)` parser enforces this
  shape and rejects path traversal, double-slashes, backslashes,
  non-canonical UUIDs.
- Client writes only go to `temp-uploads` via signed upload URLs issued
  by the `uploadInit` server function, paired with a
  `storage_upload_intents` row.

## Rate limiting

- `public.server_consume_rate_limit(_ws, _key, _limit, _window)` is the
  only callable surface, granted to `service_role` only. Keys are
  CHECK-constrained.

## Secrets

- Never expose `SUPABASE_SERVICE_ROLE_KEY` to client code. Never rename
  it to a `VITE_` variable. Read it only inside `.handler()` bodies of
  server functions via `process.env`.
- Publishable (anon) key in `.env` and code is fine.
- AI provider calls involving private data MUST go through server
  functions, not the browser.

## Frontend-vs-backend trust

- Client-side validation is UX only. Real authorization lives in RLS +
  RPC bodies + server-fn middleware.
- Plan limits, payment status, AI usage tracking — all server-side.

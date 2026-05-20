# Gate 2 — Storage & Security Baseline (Review-Only, v3)

Revised per Codex blockers. Review-only: no migrations, no buckets, no code, no UI, no secrets. After your sign-off this goes back to Codex; only after Codex final approval do we produce `docs/gate2-migrations/`.

**Stack note (confirmed).** Server-mediated flows = TanStack `createServerFn` with `requireSupabaseAuth`. `SUPABASE_SERVICE_ROLE_KEY` stays in `src/lib/*.server.ts` / `*.functions.ts` server paths only; never imported into components, hooks, loaders, or any shared module.

**v3 deltas vs v2** (skim list — full detail inline):
1. Signed upload URL TTL language corrected: provider issues a ~2h bearer; app-level write window is enforced by `storage_upload_intents.app_expires_at` (900s), not by the bearer.
2. New table `storage_upload_intents` (server-owned state; client-write denied).
3. `storage.objects` policy posture changed: tenant buckets get **SELECT-only** for client roles. All writes/deletes go through service-role server fns.
4. Rate-limit RPC accessibility resolved: `private._internal_rate_check` (core) + `public.server_consume_rate_limit` SECURITY DEFINER wrapper, called by server fns with the service-role client.
5. Path parser hardened with explicit deny rules and regex pre-check before UUID cast.
6. `temp-uploads` MIME allow-list replaces "broad" with an explicit closed set.
7. `app_events.event_type` constrained at DB level (CHECK).
8. Test plan expanded with the missing cases Codex called out.

---

## 1. Buckets (reduced scope)

All Gate 2 buckets are **private** (`public = false`) except `public-assets`.

| Bucket | Purpose | Public? | MIME allow-list | Max object size | Lifecycle |
|---|---|---|---|---|---|
| `property-photos` | CRM property images | private | `image/jpeg`, `image/png`, `image/webp`, `image/heic`, `image/heif` | 15 MB | none (app-driven delete) |
| `generated-documents` | server-generated PDFs (future) | private | `application/pdf` | 25 MB | retain |
| `temp-uploads` | staging area before commit | private | `image/jpeg`, `image/png`, `image/webp`, `image/heic`, `image/heif`, `application/pdf` (explicit closed set — no "broad") | 25 MB | TTL 24h via cron |
| `public-assets` | marketing/app static assets only | **public** | `image/jpeg`, `image/png`, `image/webp`, `image/svg+xml`, `font/woff2`, `text/css` | 5 MB | never holds tenant data |

**Deferred (NOT created in Gate 2):**
- `support-attachments` — defer to support gate
- `avatars` — defer until profile UI is built; privacy decision deferred with it

### 1a. `generated-documents` clarification
Gate 2 creates the **private bucket and RLS policy baseline only**. **No** PDF generation pipeline, **no** `documents` metadata table, **no** document UI, **no** version-row table. The bucket exists so the storage substrate (bucket + path + RLS + signed-URL contract) is already validated when the documents gate ships.

---

## 2. Path conventions

Tenant buckets use a workspace-rooted prefix. First segment after the bucket is always `workspace/{workspace_id}/…`.

```
property-photos:       workspace/{workspace_id}/properties/{property_id}/photos/{photo_id}.{ext}
generated-documents:   workspace/{workspace_id}/documents/{document_id}/v{version}.pdf
temp-uploads:          workspace/{workspace_id}/uploads/{uid}/{nanoid}.{ext}
public-assets:         marketing/...   (NO workspace_id; NO tenant data)
```

Rules:
- IDs in paths are lowercase canonical UUIDs (hyphenated) or short opaque ids minted server-side.
- Client never chooses the leaf filename for tenant buckets — server mints it during `uploadInit`.
- The `{workspace_id}` segment must match the workspace the caller proved membership in.
- File extensions whitelisted server-side; MIME re-verified server-side via HEAD after upload (`commitUpload`).

---

## 3. Access model

- All CRM buckets private. No public read on tenant buckets.
- **Read:** only via short-lived signed URL returned by an auth'd server fn.
- **Write/Delete:** **only via server fns using the service-role client**. No client INSERT/UPDATE/DELETE policy on tenant buckets (see §5).
- **Client never calls `supabase.storage.createSignedUrl` / `createSignedUploadUrl` directly.** Service-role key never leaves `*.server.ts` / `*.functions.ts`.
- **Cross-workspace access blocked at multiple layers:** (1) server fn checks `current_user_is_workspace_member`; (2) `storage.objects` SELECT RLS re-checks `workspace_id` derived from `name`; (3) the signed URL itself grants only the exact object key.
- **Platform admin: metadata visibility only.** Platform admin may SELECT `storage.objects` rows for tenant buckets but **cannot obtain signed read URLs** for tenant private files in Gate 2.

### 3a. Signed URL TTLs — corrected language

**Read signed URLs:**
- default TTL: **300 s**
- max TTL: **3600 s** (server fn rejects requests above this)

**Upload signed URLs — important correction:**
- Supabase `createSignedUploadUrl` issues a **bearer credential whose provider-side validity is documented at ~2 hours**. We do **not** control that bearer's expiry below the provider-defined window.
- Our **app-level write window is 900 s**, enforced **independently** of the bearer:
  - `uploadInit` creates a `storage_upload_intents` row with `app_expires_at = now() + interval '900 seconds'`, status `initialized`.
  - `commitUpload` refuses to transition to `committed` if `app_expires_at < now()` OR if no matching `initialized` intent exists.
  - `cleanupTempUploads` removes expired/uncommitted objects and marks intents `expired`.
- **Consequence:** within the provider's ~2h bearer window, a leaked signed upload URL could still PUT bytes into the object key, BUT those bytes cannot be promoted into "committed" app state past `app_expires_at`, and the orphaned object is reaped by cleanup.
- **If a sub-2h upload bearer becomes mandatory in the future**, we MUST replace `createSignedUploadUrl` with **server-proxied uploads** (bytes flow through the server fn; client never touches Storage directly). That migration is explicitly out of scope for Gate 2 but is now the documented escape hatch.

---

## 4. How Supabase Storage signed URLs interact with `storage.objects` RLS and our server authority (for Codex)

### 4a. What a Supabase signed URL actually is
A signed URL is a time-limited HMAC-bearing URL generated by the Storage service. Once issued, the URL grants the holder direct access to the underlying object **without re-checking RLS or the caller's JWT at use time**. Authority is decided at the moment of signing; the URL is a bearer credential thereafter.

**Implications:**
- The decisive authorization gate is **the act of issuing the signed URL**, not RLS at download/upload time.
- The signing call MUST happen on the server, MUST be wrapped in our own membership check, MUST be rate-limited, and MUST log issuance to `app_events` (without the URL itself).
- A leaked URL is usable until expiry. Short read TTLs (300s default) bound the blast radius. Upload bearer is bounded by `storage_upload_intents.app_expires_at` (see §3a).

### 4b. Read path (download)
1. Client calls `storage.signedReadUrl({ bucket, object_key, ttl_seconds? })`.
2. Server fn (`requireSupabaseAuth`):
   - parses `workspace_id` out of `object_key` via `private._internal_storage_workspace_id` (deny if null),
   - calls `current_user_is_workspace_member(workspace_id)` — denies if false,
   - consumes `storage.signed_url.read` rate-limit budget via `public.server_consume_rate_limit` — 429 if over,
   - calls `supabaseAdmin.storage.from(bucket).createSignedUrl(object_key, ttl)`,
   - records `storage.signed_url_issued` in `app_events` (workspace_id, bucket, object_key, ttl — NOT the URL),
   - returns `{ url, expires_at }`.
3. Client `fetch(url)` goes directly to Storage. RLS on `storage.objects` is **not consulted** on download.
4. The `storage.objects` SELECT policy still matters as load-bearing for any user-client `.list(...)` and as defense-in-depth elsewhere.

### 4c. Write path (upload) — v3
1. Client calls `storage.uploadInit({ bucket, workspace_id, target, mime, size_bytes })`.
2. Server fn validates membership (role ≥ agent), validates MIME against bucket allow-list, validates size cap, consumes `storage.upload_init` rate-limit budget, mints deterministic `object_key`.
3. Server fn **inserts** a row into `storage_upload_intents` with status `initialized`, `app_expires_at = now() + 900s`, the expected `mime` and `size_bytes`, and the actor/workspace.
4. Server fn calls `supabaseAdmin.storage.from(bucket).createSignedUploadUrl(object_key)`, records `storage.upload_init` in `app_events`, returns `{ object_key, signed_upload_url, expires_at_app, expires_at_provider, max_bytes }`. The response surfaces BOTH expiries so callers can't confuse them.
5. Client PUTs bytes to `signed_upload_url`. Storage accepts. `storage.objects` INSERT RLS not exercised on this path (signing service).
6. Client calls `storage.commitUpload({ bucket, object_key })`. Server fn:
   - looks up the matching `storage_upload_intents` row by `object_key`,
   - rejects if not found, if status ≠ `initialized`, or if `app_expires_at < now()` (and on expiry transitions row to `expired` + queues object for cleanup),
   - HEADs the object, verifies `content-type` matches `expected_mime`, verifies `content-length` ≤ `expected_size_bytes` (and within bucket cap),
   - on success: updates intent status to `committed`, `committed_at = now()`, records `storage.upload_committed` in `app_events`,
   - on failure: deletes the object via `supabaseAdmin.storage.from(bucket).remove(...)`, updates intent to `failed` with `failure_reason`, returns error.

### 4d. Delete path
1. Client calls `storage.deleteObject({ bucket, object_key })`.
2. Server fn validates `current_user_has_min_workspace_role(ws, 'agent')`, calls `supabaseAdmin.storage.from(bucket).remove([object_key])`, records `storage.delete` in `app_events`.
3. `storage.objects` DELETE RLS is not consulted because admin client bypasses RLS — and there is **no client DELETE policy** to fall back on (see §5). Direct user-client deletes are denied at the RLS layer.

### 4e. Honest posture on `storage.objects` write/delete policies (changed in v3)
v2 proposed full INSERT/UPDATE/DELETE policies as defense-in-depth. **Codex correctly flagged this would create a future bypass** around rate limiting, `app_events` logging, MIME verification, and `storage_upload_intents` validation if any future code path used the user-authenticated client to write directly.

**v3 posture:**
- Tenant buckets: **SELECT-only policy** for `authenticated`. **No** client INSERT, UPDATE, or DELETE policy → RLS denies by default for the user-authenticated client.
- All writes/deletes flow through `supabaseAdmin` inside server fns (`uploadInit` → signed upload, `commitUpload`, `deleteObject`, `cleanupTempUploads`).
- This makes the server fn contract **the only write path**, which means rate limiting, intent validation, and `app_events` logging cannot be bypassed without removing a policy (a reviewable, auditable change).

### 4f. SELECT policy IS load-bearing
SELECT on `storage.objects` IS consulted whenever any user-authenticated client reads the table (e.g. future `.list(...)` calls). The SELECT policy must be correct on day one. See §5.

---

## 5. RLS / storage policy strategy — v3

Three private helpers added (all `SECURITY DEFINER`, `SET search_path = ''`, never granted to client roles):

```
private._internal_storage_workspace_id(name text) returns uuid
private._internal_can_access_workspace_object(name text) returns boolean
  -- false when _internal_storage_workspace_id(name) is null;
  -- else _internal_is_workspace_member(ws, auth.uid()).
```

(`_internal_storage_path_matches_workspace` from v2 is dropped — no client INSERT/UPDATE policies need it.)

Storage policies call `private._internal_*` directly (storage.objects policy expressions run as the table owner — Supabase-recommended pattern).

Per tenant bucket (`property-photos`, `generated-documents`, `temp-uploads`):

| Op | role | predicate |
|---|---|---|
| SELECT | authenticated | `bucket_id = '<bucket>' AND private._internal_can_access_workspace_object(name)` |
| SELECT (platform admin) | authenticated | `bucket_id IN (tenant buckets) AND current_user_is_platform_admin()` — metadata only |
| INSERT | — | **no policy** → denied for all client roles |
| UPDATE | — | **no policy** → denied for all client roles |
| DELETE | — | **no policy** → denied for all client roles |

`public-assets`:
- SELECT: `anon, authenticated` — `bucket_id = 'public-assets'`.
- INSERT / UPDATE / DELETE: **no policy in Gate 2**. Writes are deferred to a future admin/server path. Bucket is effectively read-only via clients until that path ships.

**Convention reaffirmed:** future CRM RLS policies must NOT add `OR current_user_is_platform_admin()` by default. Core memory rule.

---

## 6. `storage_upload_intents` (new in v3)

Server-owned upload state. `app_events` is append-only history; it cannot be queried as state. This table is the state.

```
public.storage_upload_intents (
  id                  uuid primary key default gen_random_uuid(),
  workspace_id        uuid not null,
  bucket_id           text not null,
  object_key          text not null unique,
  actor_user_id       uuid null,                     -- no FK to auth.users (audit-immutability convention)
  expected_mime       text not null,
  expected_size_bytes bigint not null,
  status              text not null
                       check (status in ('initialized','committed','failed','expired')),
  app_expires_at      timestamptz not null,
  created_at          timestamptz not null default now(),
  committed_at        timestamptz null,
  failure_reason      text null
)
```

Indexes: `(workspace_id, status, created_at desc)`, `(status, app_expires_at)` for cleanup scans.

**RLS:** enabled.

**Policies — recommended safest posture:**
- **No client INSERT / UPDATE / DELETE policy** → all writes via service-role server fns.
- **No client SELECT policy in Gate 2.** Recommendation: keep SELECT server-only because there is no Gate 2 UI consumer; this avoids leaking object keys and failed-upload reasons to the client before the property/document UI gate even exists. When that UI lands, add a workspace-member SELECT policy at that point, scoped to whatever the UI actually needs (likely `status, created_at, expected_mime, expected_size_bytes` for the current actor).

**Contract enforcement in `commitUpload`:**
- Must find a matching `initialized` intent by `object_key`.
- Must validate `bucket_id` matches, `actor_user_id` matches caller (or is null and caller is a member), `workspace_id` derives consistently from `object_key`, `expected_mime` and `expected_size_bytes` consistent with the actual object HEAD, and `app_expires_at >= now()`.
- Only then status → `committed`. Mismatches → `failed` + object deletion.

---

## 7. `app_events` (minimal, append-only)

```
public.app_events (
  id            bigserial primary key,
  occurred_at   timestamptz not null default now(),
  workspace_id  uuid null,
  actor_user_id uuid null,
  event_type    text not null
                 check (event_type in (
                   'storage.upload_init',
                   'storage.signed_url_issued',
                   'storage.upload_committed',
                   'storage.delete',
                   'storage.cleanup_temp'
                 )),
  subject_type  text null,
  subject_id    text null,
  ip_hash       text null,
  user_agent    text null,
  metadata      jsonb not null default '{}'::jsonb
)
```

- RLS on. SELECT visible to workspace members (`workspace_id IS NULL OR current_user_is_workspace_member(workspace_id)`) and platform admins.
- Append-only trigger mirrors `platform_admin_audit` (block UPDATE and DELETE; service-role bypasses RLS but the trigger fires for everyone).
- No FK to `auth.users` (audit-immutability convention).
- Indexes: `(workspace_id, occurred_at desc)`, `(event_type, occurred_at desc)`.
- **DB-level event_type allow-list via CHECK** (above). Extending the closed set requires a migration — intentional friction.
- **Code-level metadata allow-list per event_type** lives in `src/lib/events.server.ts` for Gate 2; promoting to a DB-enforced per-type allow-list is a later-gate decision.

**PII-safe logging (enforced by `recordEvent`):**
- Never: raw notes, AI prompts/completions, document contents, file bytes, full addresses, payment data, secrets, raw email body, raw IP, the signed URL itself.
- Always allowed in `metadata`: ids, sizes (bytes), durations (ms), `bucket_id`, `object_key`, `ttl_seconds`, error codes, hashes.

Auth sign-in/sign-out events deferred.

---

## 8. Rate limiting / abuse primitives — accessibility resolved

**Workspace-scoped only.** No per-user limits in Gate 2.

```
public.rate_limit_counters (
  workspace_id uuid not null,
  key          text not null,
  window_start timestamptz not null,
  count        int  not null,
  primary key (workspace_id, key, window_start)
)
```

RLS on; no client policies. Service-role only.

**Function layering (v3 resolution):**
- `private._internal_rate_check(_ws uuid, _key text, _limit int, _window_seconds int) returns boolean`
  - Core logic: single UPSERT … RETURNING to atomically increment and check.
  - Not callable through PostgREST (functions in `private` are not exposed).
- `public.server_consume_rate_limit(_ws uuid, _key text, _limit int, _window_seconds int) returns boolean`
  - `SECURITY DEFINER`, `SET search_path = ''`, owned by the migration role.
  - Body delegates to `private._internal_rate_check`.
  - `REVOKE ALL ON FUNCTION public.server_consume_rate_limit(...) FROM public, anon, authenticated;`
  - `GRANT EXECUTE ON FUNCTION public.server_consume_rate_limit(...) TO service_role;`
- TanStack server fns call `supabaseAdmin.rpc('server_consume_rate_limit', { ... })`. The service-role JWT satisfies the GRANT, and PostgREST exposes the wrapper because it lives in `public`.

**Supabase grant compatibility note:** `GRANT EXECUTE … TO service_role` is the supported pattern; `service_role` is a standard Supabase role and is the JWT role used by `supabaseAdmin`. If Codex spots a Supabase-specific gotcha here (e.g. a newer "anonymous"/`postgres`-only convention), the fallback is to keep the wrapper in `public`, REVOKE from `public, anon, authenticated`, and rely on the service-role JWT bypassing RLS at the PostgREST layer — but the explicit GRANT to `service_role` is the documented safe pattern in current Supabase docs.

Approved Gate 2 limits (per workspace per hour):
- `storage.signed_url.read` → **600**
- `storage.signed_url.write` → **200**
- `storage.upload_init` → **200**

Nightly cron purges `rate_limit_counters` rows older than 7 days. Strictly abuse protection; plan limits are a separate concern for the billing gate.

---

## 9. Path parser hardening (v3)

`private._internal_storage_workspace_id(name text) returns uuid` — explicit deny rules:

Returns `null` (= deny) unless ALL of the following hold:
1. `name IS NOT NULL`
2. `char_length(name) <= 1024`
3. `name` starts exactly with `workspace/` (case-sensitive)
4. No double-slash `//` anywhere
5. No backslash `\` anywhere
6. No `..` segment
7. No empty segments (e.g. `workspace//abc` or trailing `/`)
8. Regex pre-check on the second segment: `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$` (lowercase canonical UUID only — uppercase denied)
9. At least one additional non-empty segment exists after `workspace/{uuid}/`

Only then perform the `::uuid` cast inside a PL/pgSQL block with `EXCEPTION WHEN invalid_text_representation THEN return null`. Malformed paths **return null**, never raise — policies treat null as deny.

---

## 10. Server-function contracts

All under `src/lib/storage.functions.ts`, `requireSupabaseAuth`, zod-validated, `recordEvent` instrumented. Helpers in `src/lib/storage.server.ts`. Service-role-using files are `*.server.ts` / `*.functions.ts` only.

```
storage.uploadInit({ bucket, workspace_id, target, mime, size_bytes })
  -> { object_key, signed_upload_url, expires_at_app, expires_at_provider, max_bytes }

storage.signedReadUrl({ bucket, object_key, ttl_seconds? })
  -> { url, expires_at }

storage.commitUpload({ bucket, object_key })
  -> { ok, size, mime, sha256 }

storage.deleteObject({ bucket, object_key })
  -> { ok }

(cron-only) cleanupTempUploads()
  -> { deleted_objects, expired_intents }
```

`cleanupTempUploads` is a TanStack server route at `src/routes/api/public/cron/cleanup-temp-uploads.ts`, HMAC-verified via `CRON_HMAC_SECRET`. Not user-callable.

Secret added only at apply time: `CRON_HMAC_SECRET`. No new third-party deps. No client code changes in Gate 2.

---

## 11. Tests (all must pass before Gate 2 closes)

Run via a single `bun` script using real authenticated sessions. Personas: workspace-A agent, workspace-B viewer, platform admin (non-member).

| # | Test | Expected |
|---|---|---|
| T1 | anon SELECT on `storage.objects` for any tenant bucket | denied |
| T2 | authenticated non-member SELECT on `workspace/{other_ws}/...` row | denied (RLS) |
| T3 | member SELECT on own-workspace object row | allowed |
| T4 | `signedReadUrl` for object in non-member workspace | 403; no URL; no `signed_url_issued` event |
| T5 | `signedReadUrl` for own-workspace object | 200; event recorded; URL not in metadata |
| T6 | `uploadInit` with forged `workspace_id` | 403 |
| T7 | After legit upload to A, B-member calls `signedReadUrl` for that key | 403 |
| T8 | Platform admin calls `signedReadUrl` for tenant file | 403 |
| T9 | Platform admin SELECT `storage.objects` metadata for tenant bucket | rows visible |
| T10 | `temp-uploads` cleanup removes objects older than 24h; intents marked `expired` | older gone, newer remain |
| T11 | 201st `uploadInit` in window for workspace | 429; no signed URL; counter incremented |
| T12 | UPDATE/DELETE on `app_events` from any role (incl. service-role through trigger) | denied |
| T13 | `recordEvent` with metadata key outside event_type allow-list | rejected server-side; no row |
| T14 | anon SELECT on `public-assets` object | allowed |
| T15 | Attempt to write tenant-shaped path into `public-assets` via server fn | rejected by server-side convention check |
| T16 | `commitUpload` after HEAD MIME mismatch | object deleted; intent → `failed`; no `upload_committed` event |
| **T17** | Direct user-client upload (`supabase.storage.from(tenant).upload(...)`) | denied (no INSERT policy) |
| **T18** | Direct user-client `.update()` / `.remove()` against tenant bucket | denied (no UPDATE/DELETE policy) |
| **T19** | `uploadInit` → server-issued signed upload PUT still succeeds | 200 (admin path unaffected by absence of client INSERT policy) |
| **T20** | `commitUpload` with no matching `storage_upload_intents` row | denied; object deleted |
| **T21** | `commitUpload` after `app_expires_at` elapsed | denied; intent → `expired`; object queued for cleanup |
| **T22** | Reuse a signed upload URL to PUT a second object at a different key | second `commitUpload` denied (no intent for that key); orphan reaped |
| **T23** | Direct user-client `.remove(...)` against tenant bucket | denied; only `storage.deleteObject` server fn can delete |
| **T24** | Path parser fuzz: uppercase UUID, non-UUID, missing segment, extra slash, double slash, backslash, `..`, path > 1024 chars | each returns null → policy denies |
| **T25** | Platform admin can `list` metadata but `signedReadUrl` denied | both behaviors confirmed in one test |
| **T26** | `app_events` client INSERT / UPDATE / DELETE | denied |
| **T27** | `storage_upload_intents` client INSERT / UPDATE / DELETE | denied |
| **T28** | Concurrent `server_consume_rate_limit` callers (N parallel) | total committed count equals N; no lost updates (UPSERT … RETURNING) |
| **T29** | Cron endpoint with invalid HMAC | 401; no cleanup performed |
| **T30** | Import-graph: scan repo for any non-`*.server.ts`/`*.functions.ts` file importing `@/integrations/supabase/client.server` | zero matches |

---

## 12. Migration / file plan (only produced after your sign-off + Codex sign-off)

```
0010_gate2_storage_buckets.sql           buckets + bucket config rows
0011_gate2_storage_helpers.sql           private._internal_storage_* helpers (incl. hardened parser)
0012_gate2_storage_policies.sql          per-bucket RLS: SELECT-only for tenant buckets + admin metadata SELECT
0013_gate2_app_events.sql                app_events + event_type CHECK + RLS + append-only trigger
0014_gate2_storage_upload_intents.sql    storage_upload_intents + RLS (no client write; SELECT server-only)
0015_gate2_rate_limit.sql                rate_limit_counters + private._internal_rate_check + public.server_consume_rate_limit + GRANT to service_role
0016_gate2_grants.sql                    grants/revokes consolidation
```

Code (server only):
```
src/lib/storage.functions.ts     uploadInit, signedReadUrl, commitUpload, deleteObject
src/lib/storage.server.ts        path parsing, MIME check, HEAD verify, allow-lists, intent helpers
src/lib/events.functions.ts      recordEvent (server-only)
src/lib/events.server.ts         per-event metadata allow-lists
src/lib/rate-limit.server.ts     wrapper around server_consume_rate_limit RPC
src/routes/api/public/cron/cleanup-temp-uploads.ts   HMAC-verified cron endpoint
```

---

## 13. RLS / storage policy test plan (process)

- Real authenticated sessions via JS client; no shortcuts through the privileged migration role.
- Supabase linter run after each migration; any new warning must be fixed or explicitly accepted with reason in the Gate 2 security note.
- A failing test blocks Gate 2 close. No partial close.

---

## 14. Risks

1. **Provider upload bearer window (~2h) > app write window (900s).** Bounded by `storage_upload_intents.app_expires_at` and `cleanupTempUploads`. Future escape hatch: server-proxied uploads (§3a).
2. **No client write policy means every new upload feature MUST go through the server fn.** This is intended. A developer trying to "just call `.upload(...)` from the client" will hit RLS denial — the failure mode is loud, not silent.
3. **`temp-uploads` cleanup depends on an external cron.** Until configured, orphaned temp objects accumulate. Mitigation: HMAC'd route + documented external cron config.
4. **Platform-admin metadata visibility can still leak via filenames.** Mitigated: server mints opaque object keys.
5. **`rate_limit_counters` growth.** Nightly purge (`window_start < now() - 7d`) on the same HMAC'd cron route.
6. **No AV scan.** Accepted risk; documented.
7. **Signed URL leakage.** Mitigated by short read TTLs and never logging the URL in `app_events`. Upload bearer mitigated by intent expiry.
8. **HEIC/HEIF inline rendering.** Browser support uneven; future transcode is a separate gate.
9. **`server_consume_rate_limit` GRANT pattern.** If Supabase changes how `service_role` is treated, the wrapper still works via service-role RLS bypass at the PostgREST layer; we will validate at apply time.

---

## 15. Explicitly out of scope for Gate 2

- contacts / customers / properties / deals / tickets business tables
- photo upload UI, property gallery, document viewer
- PDF generation, documents metadata table, documents UI
- AI features, AI gateway wiring
- billing / iyzico / plan-limit enforcement (rate limit ≠ plan limit)
- admin panel UI
- support ticket UI, `support-attachments` bucket
- avatars bucket and avatar UI
- per-user rate limits (workspace-only in Gate 2)
- AV scanning
- image transcode / thumbnails / EXIF stripping
- auth sign-in/sign-out events in `app_events`
- server-proxied uploads (only if a future <2h upload bearer requirement forces it)
- client INSERT/UPDATE/DELETE policies on tenant buckets (intentionally omitted; see §5)

---

## 16. What Codex should re-review before SQL is applied

1. Path-derivation helper correctness across the fuzz set in T24 (§9 rules).
2. Tenant-bucket SELECT-only policy posture + absence of client write policies (§5, §4e) — confirm this is the agreed end state.
3. `storage_upload_intents` schema, status state machine, and "SELECT server-only in Gate 2" posture (§6).
4. Signed-URL authority model (§4); confirm signing never bypasses workspace membership, even for platform admin; URL never appears in `app_events`.
5. Upload TTL language (§3a): provider bearer ≈ 2h, app window = 900s via intent.
6. `commitUpload` validation rules (§4c / §6) — intent match, bucket match, mime/size match, expiry check, actor/workspace check, HEAD verification.
7. `app_events` append-only trigger + DB-level `event_type` CHECK (§7).
8. `rate_limit_counters` UPSERT atomicity in `_internal_rate_check`; wrapper visibility model (§8); GRANT pattern.
9. Bucket public/private posture (`public-assets` is the only `public=true`).
10. No FK from `app_events` or `storage_upload_intents` to `auth.users` (audit/immutability convention).
11. Supabase linter delta: every new `SECURITY DEFINER` symbol has `SET search_path = ''`; accepted-warnings list updated.
12. Service-role import-graph hygiene (T30): nothing reachable from a component/hook/loader/shared module imports `client.server`.

---

**Status:** review-only, v3. Stopping here. No buckets, no migrations, no code files, no secrets requested, no UI. Awaiting your OK to forward to Codex; only after Codex final sign-off do we produce `docs/gate2-migrations/` for another review round before any apply.

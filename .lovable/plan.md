# Gate 2 — Storage & Security Baseline (Review-Only, v4)

Revised per second Codex review. Review-only: no migrations, no buckets, no code, no UI, no secrets. After your sign-off this goes back to Codex; only after Codex final approval do we produce `docs/gate2-migrations/`.

**Stack note (confirmed).** Server-mediated flows = TanStack `createServerFn` with `requireSupabaseAuth`. `SUPABASE_SERVICE_ROLE_KEY` stays in `src/lib/*.server.ts` / `*.functions.ts` server paths only; never imported into components, hooks, loaders, or any shared module.

**v4 deltas vs v3** (skim list — full detail inline):
1. **Signed upload URLs are restricted to `temp-uploads` only.** `uploadInit` hard-rejects `property-photos` and `generated-documents` in Gate 2. Final buckets are never directly writable via signed upload URLs.
2. **`generated-documents` has no browser upload path, ever.** Future writes only via the future server-side PDF flow.
3. **`storage_upload_intents` reshaped** for temp-first model: `temp_bucket_id`, `temp_object_key`, `target_kind`, `target_payload`. Promotion to final buckets is **deferred** to later gates (Gate 2 only validates the temp commit).
4. **`commitUpload` response drops `sha256`** (HEAD cannot produce a hash; computing it requires download/stream, out of scope).
5. **`app_events` SELECT policy tightened**: workspace members can only see rows where `workspace_id IS NOT NULL` AND they are members. `workspace_id IS NULL` rows are platform-admin-only.
6. **`event_type` remains a DB-level CHECK** (could be promoted to enum; see §7).
7. **Rate-limit wrapper validates inputs**: unknown keys, non-positive limits, unreasonable windows are rejected.
8. **Object keys must never embed PII** (filenames, addresses, names, phones, emails, notes). Server mints opaque keys.
9. **New tests** for all of the above; pre-existing tests retained.

---

## 1. Buckets (unchanged scope)

All Gate 2 buckets are **private** (`public = false`) except `public-assets`.

| Bucket | Purpose | Public? | MIME allow-list | Max object size | Lifecycle | Gate 2 client write path? |
|---|---|---|---|---|---|---|
| `property-photos` | CRM property images | private | `image/jpeg`, `image/png`, `image/webp`, `image/heic`, `image/heif` | 15 MB | none | **NONE** (no signed upload URL issued in Gate 2) |
| `generated-documents` | server-generated PDFs (future) | private | `application/pdf` | 25 MB | retain | **NONE, ever** — future writes only via server-side PDF flow |
| `temp-uploads` | staging area; **only** bucket clients can upload to | private | `image/jpeg`, `image/png`, `image/webp`, `image/heic`, `image/heif`, `application/pdf` (closed set) | 25 MB | TTL 24h via cron | yes — signed upload URL issued here only |
| `public-assets` | marketing/app static assets only | **public** | `image/jpeg`, `image/png`, `image/webp`, `image/svg+xml`, `font/woff2`, `text/css` | 5 MB | never holds tenant data | no client write in Gate 2 |

**Deferred (NOT created in Gate 2):** `support-attachments`, `avatars`.

### 1a. `generated-documents` clarification
Gate 2 creates **bucket + SELECT RLS policy baseline only**. No PDF pipeline, no `documents` metadata table, no UI, no client upload path, no signed upload URL. The bucket exists so substrate is validated when the documents gate ships. Future server-side PDF generation will write via `supabaseAdmin` only.

### 1b. `property-photos` Gate 2 posture
Bucket and SELECT RLS policy baseline only. **`uploadInit` rejects `bucket = 'property-photos'` in Gate 2.** Photo upload UI is a later gate; that gate will decide whether to enable direct signed uploads to `property-photos` (subject to a sub-2h bearer mitigation) or instead use the temp→final server-side promotion model.

---

## 2. Path conventions

```
property-photos:       workspace/{workspace_id}/properties/{property_id}/photos/{photo_id}.{ext}   (no client write in Gate 2)
generated-documents:   workspace/{workspace_id}/documents/{document_id}/v{version}.pdf              (no client write, ever)
temp-uploads:          workspace/{workspace_id}/uploads/{actor_user_id}/{nanoid}.{ext}              (only writable bucket in Gate 2)
public-assets:         marketing/...                                                                 (no tenant data)
```

Rules:
- IDs in paths are lowercase canonical UUIDs or short opaque server-minted ids.
- **Object keys MUST NOT embed PII**: no original filenames, no addresses, no customer/contact names, no phone numbers, no emails, no note text, no document titles. Server mints opaque keys via `nanoid` (or equivalent) plus structural ids only.
- `{workspace_id}` segment must match the workspace the caller proved membership in.
- File extensions whitelisted server-side; MIME re-verified server-side via HEAD after upload (`commitUpload`).

---

## 3. Access model

- All CRM buckets private. No public read on tenant buckets.
- **Read:** only via short-lived signed URL returned by an auth'd server fn.
- **Write:** in Gate 2, **only `temp-uploads`** accepts signed-upload writes from clients. All other tenant-bucket writes are service-role-only. No client INSERT/UPDATE/DELETE policy on any tenant bucket.
- **Client never calls `supabase.storage.createSignedUrl` / `createSignedUploadUrl` directly.** Service-role key stays in `*.server.ts` / `*.functions.ts`.
- **Cross-workspace blocked at multiple layers:** server fn membership check + `storage.objects` SELECT RLS + signed URL grants only the exact object key.
- **Platform admin: metadata visibility only.** Platform admin may SELECT `storage.objects` rows for tenant buckets but **cannot obtain signed read URLs** for tenant private files in Gate 2.

### 3a. Signed URL TTLs

**Read signed URLs:** default 300 s, max 3600 s (server-enforced).

**Upload signed URLs (temp-uploads only):**
- Supabase `createSignedUploadUrl` issues a bearer credential with provider-side validity ~2 hours; we don't control that below the provider window.
- App-level write window is 900 s, enforced independently via `storage_upload_intents.app_expires_at`:
  - `uploadInit` creates an `initialized` intent with `app_expires_at = now() + 900s`.
  - `commitUpload` refuses to transition to `committed` if expired or unmatched.
  - `cleanupTemp` removes expired/uncommitted objects and marks intents `expired`.
- **Consequence:** within the provider's ~2h bearer window, a leaked signed upload URL can re-PUT bytes at the same `temp-uploads` key, but those bytes cannot be promoted to committed app state past `app_expires_at`. Because uploads land in `temp-uploads` only, any re-PUT only affects throwaway temp storage; final buckets are never directly reachable via signed upload URLs in Gate 2.
- **Future final-bucket writes** will either (a) wait for a sub-2h upload bearer mitigation or (b) use **server-proxied uploads** (bytes flow through the server fn). Direct signed-URL writes to `property-photos` / `generated-documents` remain banned until that decision lands.

---

## 4. How Supabase Storage signed URLs interact with `storage.objects` RLS and our server authority (for Codex)

### 4a. What a Supabase signed URL actually is
A signed URL is a time-limited HMAC-bearing URL generated by the Storage service. Once issued, the URL grants direct object access **without re-checking RLS or caller JWT at use time**. Authority is decided at signing; the URL is a bearer credential thereafter.

**Implications:** the decisive gate is **issuance**, not RLS at download/upload time. Signing happens server-side, behind a membership check, behind rate-limiting, with issuance logged to `app_events` (URL never logged). Leaked URLs are usable until expiry — read TTLs cap blast radius; upload bearer is bounded by intent `app_expires_at` AND is limited to the throwaway `temp-uploads` bucket.

### 4b. Read path (download)
Identical to v3. Server fn parses `workspace_id` from `object_key`, checks membership, consumes rate budget, calls `createSignedUrl`, records `storage.signed_url_issued` (URL excluded), returns `{ url, expires_at }`. `storage.objects` RLS not consulted on actual download; SELECT policy still load-bearing for `.list(...)` calls.

### 4c. Write path (upload) — v4 (temp-only)
1. Client calls `storage.uploadInit({ target_kind, target_payload, mime, size_bytes })`. **There is no `bucket` parameter** — bucket is always `temp-uploads` and is set server-side. `target_kind` describes what the bytes will eventually become (e.g. `'property_photo'`, `'document_pdf'`); `target_payload` carries structural ids (e.g. `{ property_id }`) but **never PII**.
2. Server fn (`requireSupabaseAuth`):
   - Resolves `workspace_id` from `target_payload` (looks up `property_id` etc. via membership-scoped queries; rejects on cross-workspace).
   - **Hard-rejects** if `target_kind` resolves to `generated-documents` as a final bucket in Gate 2.
   - Validates membership (role ≥ agent), MIME against `temp-uploads` allow-list, size cap.
   - Consumes `storage.upload_init` rate budget.
   - Mints opaque `temp_object_key = workspace/{ws}/uploads/{actor}/{nanoid}.{ext}` — **no PII**.
   - Inserts `storage_upload_intents` row (`initialized`, `app_expires_at = now() + 900s`).
   - Calls `supabaseAdmin.storage.from('temp-uploads').createSignedUploadUrl(temp_object_key)`.
   - Records `storage.upload_init` in `app_events` (no URL).
   - Returns `{ temp_bucket_id: 'temp-uploads', temp_object_key, signed_upload_url, expires_at_app, expires_at_provider, max_bytes }`.
3. Client PUTs bytes to `signed_upload_url`. Storage accepts (no RLS exercised — signing service authority).
4. Client calls `storage.commitUpload({ temp_object_key })`.
5. Server fn:
   - Looks up matching intent by `temp_object_key`.
   - Rejects if not found, status ≠ `initialized`, or `app_expires_at < now()` (transitions to `expired` and queues object for deletion).
   - HEADs the object in `temp-uploads`; verifies `content-type == expected_mime` and `content-length ≤ expected_size_bytes`.
   - On success: status → `committed`, `committed_at = now()`, records `storage.upload_committed`. **Does not promote to final bucket in Gate 2.** Promotion (copy/move to `property-photos`, etc.) is deferred to the gate that owns each `target_kind`.
   - On failure: deletes the temp object, status → `failed` with `failure_reason`.
   - Returns `{ ok, size, mime }` — **no `sha256`** (HEAD cannot produce it; download/stream is out of scope).

### 4d. Delete path
Unchanged from v3. `storage.deleteObject({ bucket, object_key })` via service-role; client DELETE is denied at RLS layer for every tenant bucket.

### 4e. `storage.objects` write/delete policy posture (unchanged from v3)
Tenant buckets: **SELECT-only** for `authenticated`. No client INSERT/UPDATE/DELETE policy. All writes via `supabaseAdmin` server fns. This is the only write path; rate limiting, intent validation, and `app_events` logging cannot be bypassed without an auditable policy change.

### 4f. SELECT policy IS load-bearing
SELECT on `storage.objects` IS consulted whenever any user-authenticated client reads the table. Must be correct on day one. See §5.

---

## 5. RLS / storage policy strategy (unchanged from v3)

Private helpers (`SECURITY DEFINER`, `SET search_path = ''`, **no client EXECUTE grant** — explicitly tested in T31):

```
private._internal_storage_workspace_id(name text) returns uuid
private._internal_can_access_workspace_object(name text) returns boolean
```

Storage policies call `private._internal_*` directly (storage.objects policy expressions run as table owner — Supabase-recommended pattern). Lack of client EXECUTE on these helpers must not break the policy evaluation; test T31 confirms.

Per tenant bucket (`property-photos`, `generated-documents`, `temp-uploads`):

| Op | role | predicate |
|---|---|---|
| SELECT | authenticated | `bucket_id = '<bucket>' AND private._internal_can_access_workspace_object(name)` |
| SELECT (platform admin) | authenticated | `bucket_id IN (tenant buckets) AND current_user_is_platform_admin()` — metadata only |
| INSERT / UPDATE / DELETE | — | **no policy** → denied for all client roles |

`public-assets`:
- SELECT: `anon, authenticated` — `bucket_id = 'public-assets'`.
- INSERT / UPDATE / DELETE: no policy in Gate 2.

**Convention reaffirmed:** future CRM RLS policies must NOT add `OR current_user_is_platform_admin()` by default.

---

## 6. `storage_upload_intents` — v4 schema (temp-first)

```
public.storage_upload_intents (
  id                  uuid primary key default gen_random_uuid(),
  workspace_id        uuid not null,
  temp_bucket_id      text not null,                  -- 'temp-uploads' in Gate 2
  temp_object_key     text not null unique,
  target_kind         text not null,                  -- e.g. 'property_photo', 'document_pdf'
  target_payload      jsonb not null default '{}'::jsonb,   -- structural ids only; NO PII
  actor_user_id       uuid null,                      -- no FK to auth.users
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

Indexes: `(workspace_id, status, created_at desc)`, `(status, app_expires_at)`.

**RLS:** enabled. **No client INSERT/UPDATE/DELETE policy.** **No client SELECT policy in Gate 2** (no Gate 2 UI consumer; avoids leaking keys/reasons before consumers exist). UI gates that need read access will add a scoped SELECT policy then.

**Gate 2 contract:**
- `temp_bucket_id` is always `temp-uploads`.
- `commitUpload` requires a matching `initialized` intent; refuses expired; verifies MIME/size against intent.
- `commitUpload` does **not** promote to `property-photos` / `generated-documents` — promotion is deferred to the owning gate.
- `cleanupTemp` deletes expired/uncommitted temp objects and marks intents `expired`.

---

## 7. `app_events` — v4 (tightened SELECT policy)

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

**RLS on. SELECT policy (v4):**
```
( workspace_id IS NOT NULL
  AND public.current_user_is_workspace_member(workspace_id) )
OR public.current_user_is_platform_admin()
```

Meaning:
- Workspace members see workspace-scoped events for their own workspaces.
- Platform admins see global (`workspace_id IS NULL`) events and all workspace events.
- Normal authenticated users **cannot** see `workspace_id IS NULL` rows.

Other rules:
- Append-only trigger blocks UPDATE and DELETE for everyone (service-role bypasses RLS but trigger still fires).
- No FK to `auth.users` (audit-immutability convention).
- Indexes: `(workspace_id, occurred_at desc)`, `(event_type, occurred_at desc)`.
- DB-level event_type allow-list via CHECK; extension requires migration. (Could be promoted to a Postgres enum; deferred — CHECK is simpler to extend in this gate.)
- Code-level metadata allow-list per event_type lives in `src/lib/events.server.ts`.

**PII-safe logging (enforced by `recordEvent`):** never raw notes/AI/document contents/file bytes/full addresses/payment data/secrets/raw email body/raw IP/signed URL itself. Allowed: ids, sizes, durations, `bucket_id`, `object_key`, `ttl_seconds`, error codes, hashes.

Auth sign-in/sign-out events deferred.

---

## 8. Rate limiting — v4 (input validation tightened)

**Workspace-scoped only.**

```
public.rate_limit_counters (
  workspace_id uuid not null,
  key          text not null,
  window_start timestamptz not null,
  count        int  not null,
  primary key (workspace_id, key, window_start)
)
```

RLS on; no client policies.

**Function layering:**
- `private._internal_rate_check(_ws uuid, _key text, _limit int, _window_seconds int) returns boolean` — UPSERT … RETURNING; not exposed via PostgREST.
- `public.server_consume_rate_limit(_ws uuid, _key text, _limit int, _window_seconds int) returns boolean` — `SECURITY DEFINER`, `SET search_path = ''`, REVOKE from public/anon/authenticated, GRANT EXECUTE to `service_role`.

**Wrapper validation (v4 addition):**
- Rejects `_key` not in a fixed allow-list (`storage.signed_url.read`, `storage.signed_url.write`, `storage.upload_init`). Raises an exception on unknown keys — no silent pass-through.
- Rejects `_limit <= 0`.
- Rejects `_window_seconds <= 0` or `_window_seconds > 86400` (1 day cap — anything longer indicates a coding bug, not a rate-limit policy).
- Rejects `_ws IS NULL`.

Approved Gate 2 limits (per workspace per hour): `storage.signed_url.read` 600, `storage.signed_url.write` 200, `storage.upload_init` 200.

Nightly cron purges counter rows older than 7 days. Abuse protection only; plan limits are billing-gate concern.

---

## 9. Path parser hardening (unchanged from v3)

`private._internal_storage_workspace_id(name text) returns uuid` returns null unless: not null, length ≤ 1024, starts with `workspace/`, no `//`, no `\`, no `..`, no empty segments, second segment matches lowercase canonical UUID regex, at least one segment after `workspace/{uuid}/`. UUID cast inside PL/pgSQL with `EXCEPTION WHEN invalid_text_representation THEN return null`.

---

## 10. Server-function contracts — v4

All under `src/lib/storage.functions.ts`, `requireSupabaseAuth`, zod-validated, `recordEvent` instrumented. Service-role-using files are `*.server.ts` / `*.functions.ts` only.

```
storage.uploadInit({ target_kind, target_payload, mime, size_bytes })
  -> { temp_bucket_id: 'temp-uploads', temp_object_key,
       signed_upload_url, expires_at_app, expires_at_provider, max_bytes }
  // Rejects if target_kind resolves to 'property-photos' or 'generated-documents'
  // as a direct write target in Gate 2.

storage.signedReadUrl({ bucket, object_key, ttl_seconds? })
  -> { url, expires_at }

storage.commitUpload({ temp_object_key })
  -> { ok, size, mime }
  // No sha256. No promotion to final bucket in Gate 2.

storage.deleteObject({ bucket, object_key })
  -> { ok }

(cron-only) cleanupTemp()
  -> { deleted_objects, expired_intents }
```

`cleanupTemp` at `src/routes/api/public/cron/cleanup-temp-uploads.ts`, HMAC-verified via `CRON_HMAC_SECRET`. Not user-callable.

Secret added only at apply time: `CRON_HMAC_SECRET`.

---

## 11. Tests (all must pass before Gate 2 closes)

Real authenticated sessions. Personas: workspace-A agent, workspace-B viewer, platform admin (non-member).

| # | Test | Expected |
|---|---|---|
| T1 | anon SELECT on `storage.objects` for any tenant bucket | denied |
| T2 | non-member SELECT on other-workspace object row | denied (RLS) |
| T3 | member SELECT on own-workspace object row | allowed |
| T4 | `signedReadUrl` for object in non-member workspace | 403; no URL; no event |
| T5 | `signedReadUrl` for own-workspace object | 200; event recorded; URL absent from metadata |
| T6 | `uploadInit` with forged `workspace_id` (via cross-workspace `target_payload`) | 403 |
| T7 | After upload to A, B-member calls `signedReadUrl` for that key | 403 |
| T8 | Platform admin calls `signedReadUrl` for tenant file | 403 |
| T9 | Platform admin SELECT `storage.objects` metadata for tenant bucket | rows visible |
| T10 | `cleanupTemp` removes objects older than 24h; intents → `expired` | older gone, newer remain |
| T11 | 201st `uploadInit` in window | 429; no signed URL; counter incremented |
| T12 | UPDATE/DELETE on `app_events` from any role | denied (trigger) |
| T13 | `recordEvent` with metadata key outside per-event allow-list | rejected server-side |
| T14 | anon SELECT on `public-assets` object | allowed |
| T15 | `public-assets` write attempt from anon | denied |
| T16 | `public-assets` write attempt from authenticated user-client | denied |
| T17 | Direct user-client upload to any tenant bucket | denied (no INSERT policy) |
| T18 | Direct user-client `.update()` / `.remove()` against tenant bucket | denied |
| T19 | `uploadInit` → signed upload PUT to `temp-uploads` | 200 |
| T20 | `commitUpload` with no matching intent | denied; object deleted |
| T21 | `commitUpload` after `app_expires_at` elapsed | denied; intent → `expired`; object queued for cleanup |
| T22 | Reuse signed upload URL to PUT a *different* temp key | second `commitUpload` denied (no intent for that key); orphan reaped |
| T23 | Reuse signed upload URL to *overwrite* the same key after commit | either provider denies, or commit cannot re-fire (intent ≠ initialized); object state at most reflects last PUT but no second commit; **if overwrite is observed, final-bucket signed uploads remain banned (already the Gate 2 posture)** |
| T24 | `uploadInit` with `target_kind` mapping to `property-photos` | rejected in Gate 2 |
| T25 | `uploadInit` with `target_kind` mapping to `generated-documents` | rejected in Gate 2 |
| T26 | `uploadInit` only ever calls `createSignedUploadUrl` on `temp-uploads` | enforced server-side; integration test asserts bucket parameter |
| T27 | `commitUpload` response shape | contains `{ ok, size, mime }`; does **not** contain `sha256` |
| T28 | `commitUpload` MIME mismatch | object deleted; intent → `failed`; no `upload_committed` event |
| T29 | `commitUpload` size > `expected_size_bytes` | object deleted; intent → `failed` |
| T30 | Path parser fuzz: uppercase UUID, non-UUID, missing segment, extra slash, double slash, backslash, `..`, length > 1024 | each returns null → policy denies |
| T31 | `private._internal_*` helpers called inside `storage.objects` policy with no client EXECUTE grant | policy evaluation still succeeds (runs as table owner) |
| T32 | Platform admin can `list` tenant metadata but `signedReadUrl` denied | both confirmed |
| T33 | `app_events` client INSERT / UPDATE / DELETE | denied |
| T34 | `storage_upload_intents` client INSERT / UPDATE / DELETE / SELECT | denied (no policies in Gate 2) |
| T35 | Normal authenticated user SELECTs `app_events` where `workspace_id IS NULL` | denied (zero rows) |
| T36 | Workspace member SELECTs `app_events` where `workspace_id` = own ws | allowed |
| T37 | Workspace member SELECTs `app_events` where `workspace_id` = other ws | denied |
| T38 | Platform admin SELECTs `app_events` where `workspace_id IS NULL` | allowed |
| T39 | Platform admin SELECTs `app_events` across all workspaces | allowed |
| T40 | Concurrent `server_consume_rate_limit` (N parallel) | total count = N; no lost updates |
| T41 | `server_consume_rate_limit` with unknown key | raises; no row written |
| T42 | `server_consume_rate_limit` with `_limit <= 0` | raises |
| T43 | `server_consume_rate_limit` with `_window_seconds <= 0` or `> 86400` | raises |
| T44 | `server_consume_rate_limit` callable by `service_role`, NOT callable by `anon` / `authenticated` | confirmed via direct PostgREST RPC tests |
| T45 | Cron endpoint with invalid HMAC | 401; no cleanup |
| T46 | Object keys minted by `uploadInit` never contain original filename, address, name, phone, email, or arbitrary user text | verified by fuzzing `target_payload` with PII-shaped strings; resulting `temp_object_key` matches `workspace/{uuid}/uploads/{uuid}/{nanoid}.{ext}` regex only |
| T47 | Import-graph: no non-`*.server.ts`/`*.functions.ts` file imports `@/integrations/supabase/client.server` | zero matches |

---

## 12. Migration / file plan (only produced after sign-off)

```
0010_gate2_storage_buckets.sql           buckets + bucket config
0011_gate2_storage_helpers.sql           private._internal_storage_* (hardened parser)
0012_gate2_storage_policies.sql          per-bucket RLS: SELECT-only tenant + admin metadata SELECT
0013_gate2_app_events.sql                app_events + event_type CHECK + tightened SELECT RLS + append-only trigger
0014_gate2_storage_upload_intents.sql    storage_upload_intents (temp-first schema) + RLS
0015_gate2_rate_limit.sql                rate_limit_counters + _internal_rate_check + server_consume_rate_limit (input-validated) + GRANT
0016_gate2_grants.sql                    grants/revokes consolidation
```

Code (server only):
```
src/lib/storage.functions.ts     uploadInit (temp-only), signedReadUrl, commitUpload (no sha256), deleteObject
src/lib/storage.server.ts        path mint, MIME check, HEAD verify, allow-lists, intent helpers, target_kind→bucket map
src/lib/events.functions.ts      recordEvent (server-only)
src/lib/events.server.ts         per-event metadata allow-lists
src/lib/rate-limit.server.ts     wrapper around server_consume_rate_limit RPC
src/routes/api/public/cron/cleanup-temp-uploads.ts   HMAC-verified
```

---

## 13. RLS / storage policy test plan (process)

- Real authenticated sessions via JS client; no shortcuts through the migration role.
- Supabase linter run after each migration; new warnings fixed or explicitly accepted with reason.
- Failing test blocks Gate 2 close. No partial close.

---

## 14. Risks

1. **Provider upload bearer (~2h) > app write window (900s).** Mitigated: writes only land in `temp-uploads`, intent expiry blocks commit, cleanup reaps orphans. Final buckets unreachable by signed upload URL in Gate 2.
2. **No client write policy on tenant buckets.** Intended; failure mode is loud.
3. **`temp-uploads` cleanup depends on external cron.** Until configured, orphan temp objects accumulate. Mitigation: HMAC'd route + documented cron config.
4. **Platform-admin metadata visibility could leak via filenames.** Mitigated: opaque server-minted keys; no PII in `target_payload` enforced by allow-list per `target_kind`.
5. **`rate_limit_counters` growth.** Nightly purge.
6. **No AV scan.** Accepted; documented.
7. **Signed URL leakage.** Read TTL short; URL never logged; upload bearer scoped to `temp-uploads`.
8. **HEIC/HEIF inline rendering.** Browser-dependent; transcode is a later gate.
9. **`server_consume_rate_limit` GRANT pattern.** Validated at apply time; service-role RLS bypass is fallback.
10. **No SHA-256 verification at commit time.** Accepted: HEAD-only verification (MIME + size). Future content-hash verification will require download/stream in a later gate.

---

## 15. Explicitly out of scope for Gate 2

- contacts / customers / properties / deals / tickets business tables
- photo upload UI, property gallery, document viewer
- PDF generation, documents metadata table, documents UI
- AI features, AI gateway wiring
- billing / iyzico / plan limits (rate limit ≠ plan limit)
- admin panel UI
- support ticket UI, `support-attachments` bucket
- avatars bucket and avatar UI
- per-user rate limits
- AV scanning
- image transcode / thumbnails / EXIF stripping
- auth sign-in/sign-out events
- server-proxied uploads (only if a future <2h bearer requirement forces it)
- client INSERT/UPDATE/DELETE policies on tenant buckets
- direct signed-upload URLs to `property-photos` or `generated-documents`
- temp→final bucket promotion (deferred to each `target_kind`'s owning gate)
- SHA-256 content hash verification at commit
- `storage_upload_intents` client SELECT policy

---

## 16. What Codex should re-review before SQL is applied

1. Path-derivation helper across T30 fuzz set.
2. Tenant-bucket SELECT-only policy posture + absence of client write policies (§5, §4e).
3. `storage_upload_intents` v4 schema, status machine, SELECT-server-only posture (§6).
4. Signed-URL authority model (§4); confirm `uploadInit` cannot be coaxed into signing anything other than `temp-uploads`.
5. Upload TTL language (§3a): provider ~2h, app 900s via intent, temp-bucket-only.
6. `commitUpload` validation (§4c / §6): intent match, MIME, size, expiry, actor/workspace, response shape excludes `sha256`.
7. `app_events` append-only trigger + tightened SELECT policy excluding `workspace_id IS NULL` from non-admins (§7).
8. `rate_limit_counters` UPSERT atomicity; wrapper input validation (unknown keys, non-positive limits, window cap); GRANT to `service_role` only (§8).
9. Object-key PII allow-list per `target_kind` (§2, T46).
10. No FK from `app_events` / `storage_upload_intents` to `auth.users`.
11. Linter delta: every new `SECURITY DEFINER` has `SET search_path = ''`.
12. Service-role import-graph hygiene (T47).
13. Confirm `event_type` CHECK vs enum decision (CHECK chosen for ease of extension; enum acceptable if Codex prefers).
14. Confirm helper `private._internal_*` policy evaluation works with no client EXECUTE (T31).

---

**Status:** review-only, v4. Stopping here. No buckets, no migrations, no code files, no secrets requested, no UI. Awaiting your OK to forward to Codex.

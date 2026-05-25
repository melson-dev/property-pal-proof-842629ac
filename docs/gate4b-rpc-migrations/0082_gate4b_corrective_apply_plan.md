# Gate 4B corrective patches — apply/check order (REVIEW-ONLY)

Status: **prepared only, nothing applied**.

## Root causes confirmed by smoke

### Finding A — `text[]` malformed array literal in update RPC

`private._internal_gate4b_property_update` declared
`_changed text[] := '{}'` and appended scalar field names with

```sql
_changed := _changed || 'title';
```

In plpgsql, `text[] || <unknown literal>` is ambiguous and PG attempts to
coerce the right-hand side into a `text[]` literal via the array input
function, raising:

```
ERROR  22P02  malformed array literal: "title"
```

Every `handleUpdateProperty` call in the smoke failed for this reason.

Fixed by replacing every `_changed := _changed || '<name>'` with
`_changed := array_append(_changed, '<name>')` (scalar `text` overload,
unambiguous).

Affected append sites: 27 total: 12 clear-path appends plus 15 set/update-path appends.

### Finding B — `service_role` missing INSERT/USAGE on `app_events`

`information_schema.role_table_grants` for `public.app_events` returned
zero rows (only the 0016 baseline `GRANT SELECT ... TO authenticated`
applied). `recordEventBestEffort` / `recordEventStrict` in
`src/lib/app-events.server.ts` call `supabaseAdmin.from('app_events').insert(...)`
without `.select()`, which therefore permission-denies for every event.

Minimal grant posture confirmed:

```sql
GRANT INSERT ON TABLE   public.app_events         TO service_role;
GRANT USAGE  ON SEQUENCE public.app_events_id_seq TO service_role;
```

Sequence name verified at runtime via
`SELECT pg_get_serial_sequence('public.app_events','id');`
→ `public.app_events_id_seq`. No `SELECT`/`UPDATE`/`DELETE` is needed:
no `.select()` chain exists, and the append-only trigger blocks
`UPDATE`/`DELETE` even for service_role.

## Files changed (no execution)

Patched in-place (fresh-replay path — future rebuilds get the fix automatically):

1. `docs/gate4b-rpc-migrations/0077_gate4b_rpc_pack.sql`
   — every `_changed := _changed || '<lit>'` (lines ~448–459 and ~475–489)
   replaced with `_changed := array_append(_changed, '<lit>')`. Added
   inline note explaining why.
2. `docs/gate2-migrations/0016_gate2_grants.sql`
   — added `GRANT INSERT ON TABLE public.app_events TO service_role` and
   `GRANT USAGE ON SEQUENCE public.app_events_id_seq TO service_role`
   directly after the existing `revoke all ... ; grant select to authenticated;`
   block. No change to anon/authenticated privileges.
3. `scripts/check-gate4b-rpc-artifact.ps1`
   — new static check inside the Gate 4B slice loop: fails (exit 5) if any
   slice contains `_changed := _changed || '`. The other forbidden-token
   checks (`auth.uid()`, `insert into public.app_events`,
   `public.current_user_*`, `current_user_is_workspace_member`) are
   unchanged.

Created (forward-only correctives for the already-applied proof DB):

4. `docs/gate4b-rpc-migrations/0080_gate4b_corrective_update_array_append.sql`
   — single `BEGIN; ... COMMIT;` migration that:
     * preflight-asserts the 18-arg target function exists;
     * `CREATE OR REPLACE FUNCTION private._internal_gate4b_property_update(...)`
       with the **identical signature/SECURITY DEFINER/SET search_path = ''**
       from 0077 and fixed `array_append` logic;
     * re-runs `REVOKE ALL ON FUNCTION private._internal_gate4b_property_update(...)
       FROM PUBLIC, anon, authenticated`;
     * invariants `DO` block asserts the replaced body no longer contains
       the forbidden `_changed := _changed || '<lit>'` pattern and does
       contain `array_append(_changed, ...)`.
   The public wrapper `public.server_gate4b_property_update` is **not**
   touched (its `REVOKE`/`GRANT EXECUTE TO service_role` from 0077 stay).
5. `docs/gate4b-rpc-migrations/0081_gate4b_corrective_app_events_service_role_grants.sql`
   — single `BEGIN; ... COMMIT;` migration that:
     * preflight-asserts `public.app_events` exists and its id sequence is
       still `public.app_events_id_seq`;
     * Table grants: revoke all from anon/authenticated/PUBLIC; grant
       SELECT to authenticated; grant INSERT to service_role.
     * Sequence grants: revoke all from anon/authenticated/PUBLIC; grant
       USAGE to service_role.
     * No service_role SELECT on table or sequence.
     * Invariants `DO` block uses catalog ACL via `aclexplode` against
       `pg_class.relacl` (including `grantee = 0` for the PUBLIC pseudo-role)
       and asserts:
       - service_role has INSERT on `public.app_events`,
       - service_role does not have table SELECT/UPDATE/DELETE/TRUNCATE/REFERENCES/TRIGGER/MAINTAIN,
       - authenticated has table SELECT only,
       - anon and PUBLIC have no table privileges,
       - service_role has USAGE on `public.app_events_id_seq`,
       - service_role does not have sequence SELECT/UPDATE,
       - anon, authenticated, and PUBLIC have no sequence privileges.

## Code change required in `src/lib/app-events.server.ts`?

**No.** The TypeScript layer is already correct:

- `recordEventBestEffort` and `recordEventStrict` both call
  `supabaseAdmin.from('app_events').insert(buildRow(args))` without
  `.select()`, so the new grant set (INSERT + sequence USAGE only) is
  sufficient.
- `buildRow` already filters metadata through the per-event-type
  allow-list defined in the same file.
- No new event types, no new columns, no shape change.

## Apply / check order (do NOT execute yet — review only)

When approval is granted, apply in this order against the proof DB:

1. `psql ... -v ON_ERROR_STOP=1 -f docs/gate4b-rpc-migrations/0080_gate4b_corrective_update_array_append.sql`
2. `psql ... -v ON_ERROR_STOP=1 -f docs/gate4b-rpc-migrations/0081_gate4b_corrective_app_events_service_role_grants.sql`
3. Re-run the existing post-apply checks (no script changes required):
   - `scripts/check-gate4b-baseline.ps1` (omit `-ExpectNoRpc` because RPC pack is already applied)
   - `scripts/check-gate4b-rpc.ps1`
   - `scripts/check-grants-global.ps1`
4. Re-run the Gate 4B server-function smoke. The previously failing
   sequence (create → list → update real → update no-op → clear total_floors →
   set_status → trash → restore → list → cleanup-trash) must now complete with:
   - update real: `metadata.changed_fields = ['title']`,
   - update no-op: no new `app_events` row (sentinel `no_op` dropped by sanitizer),
   - clear `total_floors`: `metadata.changed_fields = ['total_floors']`,
   - `property.*` events appearing in `public.app_events` (7 rows total).

   Local smoke harness (drives the TS handler layer, not raw table writes):

   ```powershell
   $env:SUPABASE_URL = "<project-url>"
   $env:SUPABASE_SERVICE_ROLE_KEY = "<service-role-key>"
   # optional overrides:
   # $env:GATE4B_SMOKE_WORKSPACE_ID = "<uuid>"
   # $env:GATE4B_SMOKE_ACTOR_USER_ID = "<uuid>"
   # Optional read-only DB URL for app_events verification (see below):
   # $env:GATE4B_SMOKE_DB_URL = "postgres://<readonly-user>:...@.../postgres"
   bun run scripts/smoke-gate4b-server-functions.ts
   # or: npm exec tsx scripts/smoke-gate4b-server-functions.ts
   ```

   Workspace/actor discovery: the harness resolves the
   `(workspace_id, actor_user_id)` pair from `public.workspace_members`
   (ordered by `created_at`) — it does NOT read `public.workspaces` and
   does NOT filter on a `deleted_at` column (neither table has one in
   this schema). Set both env overrides to skip the lookup entirely;
   set just one to constrain the lookup to that workspace or that user.

   `app_events` verification: `service_role` intentionally has **no
   SELECT** on `public.app_events` (only INSERT, per the approved Gate 4B
   grant posture). The harness therefore reads events via a direct
   read-only Postgres connection when `GATE4B_SMOKE_DB_URL` (or `DB_URL`)
   is set, using the `pg` npm package (install with `npm i -D pg` or
   `bun add -d pg` if not already present). When no DB URL is supplied,
   the harness SKIPS the event assertions with a clear warning and the
   property-handler steps still run to completion. The DB URL is never
   logged.

   **Read-permission fallback:** if the supplied `GATE4B_SMOKE_DB_URL`
   role cannot `SELECT` on `public.app_events` (PostgreSQL `42501` /
   "permission denied for table app_events"), the harness ALSO treats
   the event-verification block as SKIPPED rather than failing the
   smoke. It prints:
   `app_events verification skipped: provided DB_URL cannot SELECT public.app_events.`
   The Gate 4B property server-function smoke passes independently of
   this verification. Full `app_events` metadata verification requires a
   `DB_URL` role with `SELECT` on `public.app_events`, or a future
   approved read-only verification helper. **No additional grants should
   be added just for the smoke harness without review** (do not grant
   `SELECT` to `service_role`).

   The script calls the Gate 4B server handlers (createProperty →
   listDefaultProperties → updateProperty real/no-op/clear total_floors →
   setPropertyStatus → trashProperty → restoreProperty →
   listDefaultProperties → final trashProperty), uses
   `owner_contact_id = null` and title prefix `GATE4B_SMOKE_`, and when a
   DB URL is supplied also asserts the 7-event `property.*` sequence (no
   event for the no-op update) and metadata sanitization (no
   price/address/address_text/owner_contact_id/area_id/raw payload/row
   diffs/no_op/slug_redacted; `changed_fields` is `string[]`). The test
   property is always left soft-deleted (no hard delete; audit trail
   preserved). Cleanup catch treats `gate4b.property_already_trashed` as
   harmless so it doesn't shadow the real failure.

   **Final cleanup verification (no direct `public.properties` SELECT):**
   the harness does NOT read `public.properties` directly — neither
   `service_role` nor the supplied `DB_URL` role is assumed to have
   table `SELECT` under the approved Gate 4B posture. The authoritative
   final-cleanup result is the final `trashProperty` PASS; the harness
   additionally re-calls `handleListDefaultProperties` and asserts the
   test property is absent (recorded as
   `final cleanup verified via listDefaultProperties absence`). If
   `GATE4B_SMOKE_DB_URL` is supplied, an optional debug probe queries
   `SELECT deleted_at FROM public.properties WHERE id = $1`; on
   PostgreSQL `42501` / "permission denied" the probe is SKIPPED with
   the warning
   `final deleted_at direct verification skipped: DB_URL role cannot SELECT public.properties.`
   and never marked fatal. **Do not grant `SELECT` on
   `public.properties` just for the smoke harness.**
5. The patched artifact checker (`scripts/check-gate4b-rpc-artifact.ps1`)
   must also pass on its own: run it standalone to confirm the new
   `_changed := _changed || '...'` guard reports 0 and exits 0.

## Smoke check additions (documented for the next smoke run)

When the smoke is replayed, assert all of the following before declaring
the foundation green:

| Step | Expected DTO/state |
| --- | --- |
| `updateProperty({ title: 'X v2' })` | `metadata.changed_fields = ['title']`, returns property row |
| `updateProperty({ op_type: 'rent' })` | `metadata.changed_fields = ['op_type']` |
| `updateProperty({}, clear_fields: ['address_text'])` | `metadata.changed_fields = ['address_text']`, row.address_text IS NULL |
| `updateProperty(<same values>)` (no-op) | `metadata.no_op === true`, no new `app_events` row, updated_at unchanged |
| Any successful op | matching `property.*` row visible in `public.app_events` with sanitized metadata only |

## Open questions

- The corrective 0080 migration must keep the signature **byte-identical**
  to 0077 (same parameter order, defaults, and types). The forward-only
  preflight uses `to_regprocedure(...)` to assert that. If, between now
  and apply time, anyone re-applies 0077 with a different signature, 0080
  will fail at the preflight stage instead of silently installing an
  overload — please confirm that is the desired behavior.
- 0081 grants `USAGE` (not `SELECT, UPDATE`) on the sequence. That is
  sufficient for `nextval()` because the column default
  `nextval('app_events_id_seq'::regclass)` runs in the inserting role and
  only needs `USAGE`. Please confirm this matches the project's grant
  posture preference; if `SELECT` on the sequence is also wanted (e.g.
  for `currval()` introspection), add a follow-up.
- No change to `src/lib/app-events.server.ts` is included. If the team
  later wants `recordEventStrict` to `.select('id')` for stronger
  diagnostics, a separate corrective grant (`GRANT SELECT ON TABLE
  public.app_events TO service_role`) would be required first.

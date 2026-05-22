# Gate 4A — RPC planning open questions (REVIEW ONLY)

Decisions needed from Codex before any RPC SQL or server function is written.

## Q1 — Exact RPC signatures

Proposed in `rpc-contracts.md`. Key choices:

- **Q1.a** Single `_payload jsonb` (used by Gate 3) vs. explicit typed
  arguments per mutation. Plan defaults to `jsonb` for `create` / `update`
  (variable-shape) and explicit typed args (`_request_id`, `_to_status_slug`,
  etc.) for narrow mutations. **Confirm.**
- **Q1.b** `set_areas` payload shape: `_preferred jsonb` as
  `[{area_id, weight?}]` + `_excluded jsonb` as `[uuid]`. Alternative:
  collapse to one `_areas jsonb` with `{ preferred, excluded }`. Plan: two
  args (clearer call sites). **Confirm.**
- **Q1.c** `set_vocab_*`: five separate RPCs per category, or one
  `server_gate4a_request_set_vocab(_category text, _term_ids jsonb)`? Plan:
  five separate RPCs (typed at the SQL level; trigger-friendly; matches
  audit metadata `category` value cleanly). **Confirm.**

## Q2 — `list` helper: SQL RPC vs server-side select

Plan: server-side typed select using the **authenticated** client (RLS).
This gives us:
- exact same visibility as a UI `SELECT` would have;
- no extra SECURITY DEFINER surface;
- easy join with `customers` to add the trashed-customer exclusion;
- works for both `default_list` (excludes trashed customers) and a future
  `trash_list` that admins might use.

Alternative: a SQL RPC. We'd need it only if we wanted to compute counts /
aggregates that span private rows owned by other users — which we
explicitly do **not** want (would leak private Talep counts).

**Default: server-side select, no SQL RPC. Confirm.**

## Q3 — Status slug allowed in event metadata?

`customer_request.status_changed` metadata: plan includes `from_slug` and
`to_slug`. Status slugs (`open`, `paused`, `fulfilled`, `cancelled`) are
global vocabulary and not workspace-specific, so they carry no PII.

Alternatives:
- (A) include both slugs (current plan)
- (B) include only `to_slug`
- (C) include neither — emit `{}` and rely on `subject_id` + DB scan for analytics.

Recommendation: **(A)**. Slugs are non-PII and analytics-useful. **Confirm.**

## Q4 — Event insertion: best-effort post-RPC vs in-RPC atomic

Plan: **best-effort post-RPC** (server fn calls
`recordEventBestEffort` after a successful RPC). Matches Gate 3 for
non-bearer lifecycle events. Trade-offs:

- **Best-effort:** lifecycle mutation is never rolled back by audit failure;
  simpler error surface; audit gaps possible if `app_events` insert fails.
- **In-RPC atomic:** audit and write succeed/fail together; requires the RPC
  to compose the PII-safe metadata itself (duplicates the allow-list logic
  in PL/pgSQL); harder to keep in sync with the TS allow-list map.

Recommendation: **best-effort, same as Gate 3**. **Confirm.**

## Q5 — Typed error catalog finalization

`rpc-contracts.md` lists 23 codes. Confirm:
- naming convention `gate4a.<snake_case>` matches expected style.
- `gate4a.internal_error` reserved for fall-through (any non-matched
  Postgres error / non-`gate4a.*` raise) so the server fn never throws a
  bare `Error` to the client.
- typed errors raised via `RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='gate4a.<code>: ...'`
  (default SQLSTATE for plain `RAISE EXCEPTION`); error mapper matches on
  message prefix, ignores SQLSTATE.

**Question:** do we want to reserve a SQLSTATE range (e.g. P4xxx) per code
instead of/in addition to message prefix? Plan says no (message prefix is
enough and matches Gate 3); confirm.

## Q6 — Should `set_visibility` no-op raise or return ok?

Two options:
- (A) raise `gate4a.visibility_unchanged` so the UI can show "no change".
- (B) return ok silently and skip the audit event.

Recommendation: **(B)** silent no-op + skip event. Less noise for retries.
**Confirm.**

## Q7 — Owner-on-restore for trashed rows

Trashed rows are visible via `contacts_select_trash`-style policy only to
workspace admins, not to the original owner (per current Gate 4A RLS:
`customer_requests` has no `_select_trash` policy at all).

The plan loads via `SECURITY DEFINER` and checks
`owner_user_id = _actor_user_id`, so the owner can restore even though they
cannot `SELECT` the trashed row from the client.

**Question:** is that the desired UX? Or should restore be admin-only,
matching Gate 3 customers? Plan defaults to **owner-can-restore** because
the row creator is the natural restorer; admins are not envisioned for
solo-first. **Confirm.**

## Q8 — `set_areas` weight bounds

`customer_request_areas_preferred.weight` is `smallint NOT NULL DEFAULT 0`.
Plan accepts any `smallint` in range. UI is likely to use only `{0, 1, 2}`
buckets.

**Question:** clamp weight to `[0, 10]` at the RPC, or allow full
`smallint`? Plan: allow full range (RPC is the API surface); UI restricts.
**Confirm.**

## Q9 — Max array sizes

Plan defaults (from `customer-requests.schemas.ts`):
- `set_areas.preferred ≤ 64`, `excluded ≤ 64`
- `set_features.required ≤ 64`, `excluded ≤ 64`
- `set_vocab_*.term_ids ≤ 32`

These are generous for typical use; small enough to prevent DoS on the
trigger-validated bulk insert. **Confirm bounds.**

## Q10 — Linked-customer behavior on hard delete

Out of scope here (purge workflow is Gate 1 deletion). Plan only confirms
that:
- soft-trash of customer does not revoke owner read on the request;
- `default_list` excludes the request;
- hard-delete of customer cascades to `customer_requests` only when the
  Gate 1 purge workflow runs, not via these RPCs.

**Question:** does Codex want a separate `default_list_with_trashed_customer`
admin variant, or strictly hide such rows from any UI? Plan: hide. **Confirm.**

## Q11 — `app_events.workspace_id` for `customer_request.*`

Plan: every emitted event carries `workspace_id = customer_requests.workspace_id`
of the affected row. RPC returns it; server fn passes it through. **Confirm.**

## Q12 — Subject typing

Plan: `subject_type = 'customer_request'`, `subject_id = '<uuid>'`. Matches
Gate 3 style (`subject_type = 'contact'` / `'customer'`). **Confirm.**

## Readiness

Once Codex resolves Q1–Q12, implementation can proceed in this order:
1. SQL: `private._internal_gate4a_*` + `public.server_gate4a_*` (one migration).
2. `app-events.server.ts` allow-list extension for the 9 event types.
3. `customer-requests.server.ts` + `customer-requests.functions.ts` +
   `customer-requests.schemas.ts` + error mapper + UI error map.
4. Static + sanitize tests, then runtime DB integration tests.
5. UI (out of scope here — separate Gate 4A UI PR).

# Current Status

## What works today (live in preview)

- **Auth:** email/password signup + login. Google OAuth wired via
  Lovable broker. `on_auth_user_created` trigger creates the profile +
  personal workspace.
- **Contacts:** list, create, detail view, edit, trash, restore — all
  via Gate 3 RPCs. `app_events` rows emitted per action.
- **Customers:** create-from-contact, list, detail view, assign,
  change status, trash, restore — all via Gate 3 RPCs.
- **Storage:** Gate 2 buckets + intent-based signed upload flow exist
  at the schema and server-function layer. No UI surface yet uses it.
- **Vocabulary / areas / feature tags (Gate 4-0):** seeded and readable.
- **Customer Requests schema (Gate 4A):** table + joins + RLS + grants
  + seed (`customer_request_status` vocabulary) + extended
  `app_events.event_type` CHECK are applied. No write path is callable
  yet — that's the paused RPC layer.

## What is wired but unverified end-to-end

- Storage signed-upload flow: server functions exist, no live UI smoke
  yet.
- Cron endpoint `src/routes/api/public/cron/cleanup-temp-uploads.ts`:
  implemented and unit-tested, not yet scheduled.

## What is paused

- **Gate 4A RPC apply.** Consolidated artifact
  `/mnt/documents/gate4a_rpc_consolidated.sql`
  (SHA-256 `439cd698ee4479c9a2acf9d19e8c9fc60997c8c4c4a25d52fe354d8483875f81`;
  re-baselined after provenance review — prior unreproducible handoff SHA
  `92b9841015fd940019370b38eb5259fcbfdb278eb472bb1d9dcfeded469185f7` is
  superseded. Surface: **13 private mutation cores + 14 public wrappers,
  `default_list` is a public read RPC.**)
  is prepared and reviewed, NOT applied.
- All downstream work that depends on Gate 4A RPC:
  - TypeScript server functions for `customer_request.*`.
  - UI for customer requests.
  - Emitting `customer_request.*` app_events.
  - Gate 4B properties.
  - Customer Memory.
  - Activities.
  - Matching.

## Why paused

Lovable Cloud managed Supabase does not expose the migration/admin DB
URL to the agent in this project. The Gate 4A RPC artifact must be
applied as one script with one outer transaction (no chunking), and
the available apply paths in this environment either:
- chunk the script and break the outer transaction, or
- run as a role without the privileges some `private` schema operations
  require.

The applied-as-one-script requirement is structural, not cosmetic — the
artifact's invariants (`0057`) assume the helper functions, internal
implementations, and public wrappers all exist atomically.

## Current decision

Proceed with the **own-Supabase proof migration** path described in
`SUPABASE_MIGRATION_PLAN.md`:

1. Build this handoff pack (current step).
2. GitHub sync the codebase.
3. Create a new Supabase project under the user's account.
4. Create a new Lovable proof project connected to that own-Supabase via
   the Supabase integration (NOT Lovable Cloud).
5. Replay all migrations + apply Gate 4A RPC artifact directly via
   `psql -f` on the user's own DB URL.
6. Run the test plan from `TEST_EXPECTATIONS.md`.
7. Decide whether to continue building on the new project.

The current Lovable Cloud project remains **untouched and fully
operational as the fallback** throughout proof and for at least 30 days
after any cutover.

# Known Blockers

## 1. Lovable Cloud managed Supabase cannot be swapped in-place

Once Lovable Cloud is enabled on a project, the managed Supabase backend
is bound to that project and cannot be disconnected or replaced with a
self-managed Supabase connection. The Cloud-managed files
(`src/integrations/supabase/*`, `.env`, `supabase/config.toml`
`project_id`) are auto-regenerated and would fight any custom config.

**Implication:** moving to own-Supabase requires a **new Lovable project**.
The current project stays as the fallback.

## 2. Chat history and version history do not transfer

Lovable chat history and per-project version snapshots are scoped to the
project ID and do not move to a new project. `mem://` project memory
likewise stays with the original project.

**Mitigation:** this handoff pack. The new project must read
`docs/handoff/**` as its first action so it inherits the relevant
context.

## 3. Gate 4A RPC artifact — RESOLVED (applied & verified)

- Path on the proof workstation: `.generated/gate4a_rpc_consolidated.sql`
  (historical handoff path: `/mnt/documents/gate4a_rpc_consolidated.sql`).
- SHA-256: `439cd698ee4479c9a2acf9d19e8c9fc60997c8c4c4a25d52fe354d8483875f81`
  (re-baselined after provenance review; prior unreproducible handoff SHA
  `92b9841015fd940019370b38eb5259fcbfdb278eb472bb1d9dcfeded469185f7` is
  superseded. Surface composition: **13 private mutation cores + 14 public
  wrappers, with `default_list` as a public read RPC.**)
- **Status:** ✅ applied and verified green on the own-Supabase proof DB
  via `scripts/replay-gate4a-rpc.ps1` +
  `scripts/check-gate4a-rpc.ps1` + `scripts/check-grants-global.ps1`.
  No longer a blocker.

## 4. No chunking allowed for the Gate 4A RPC migration (contract)

The artifact must be applied as **one full script with its single outer
transaction intact**. Splitting it (paste-in-chunks UIs, multi-statement
runners that wrap each batch in its own transaction) breaks the
invariants in `0057_gate4a_rpc_grants_and_invariants.sql` which assume
the helpers, internal implementations, and public wrappers all become
visible atomically. `psql -f` is the intended apply path. This rule was
honored on the own-Supabase proof DB apply and remains the contract for
any future re-apply or fresh project bootstrap.

## 5. Supabase migration/admin DB access on Lovable Cloud (historical)

On the **old Lovable Cloud project**, the agent did not have direct
migration-role DB URL access. The available apply paths either chunked
the script or ran with insufficient privileges for some `private` schema
operations. That is why §3 was previously blocked there and why the
own-Supabase migration in §1 was undertaken. The own-Supabase proof DB
now hosts the applied Gate 4A RPC surface.


## 6. Handoff pack required before any new project work

The new Lovable project will start with a blank chat. Without the
handoff pack committed in the repo, the new project's agent has no way
to learn the architecture, gate status, applied artifacts, security
invariants, or migration order. Do not open the new project before
`docs/handoff/**` is committed and pushed.

## 7. Cloud disconnect is one-way

If a project ever enables Lovable Cloud, even briefly, on the new
project, it cannot be undone for that project. Hard rule for the new
project: **do not click Enable Lovable Cloud**. Use Connectors →
Supabase instead.

# Roadmap

## Done

1. ✅ Handoff pack — `docs/handoff/**`.
2. ✅ GitHub sync.
3. ✅ Own Supabase project (eu-west-1).
4. ✅ New Lovable proof project connected to own Supabase via the
   Supabase integration (NOT Lovable Cloud).
5. ✅ Replay all migrations per `DATABASE_MIGRATION_ORDER.md`.
6. ✅ Gate 4A RPC consolidated artifact applied via `psql -f`
   (one script, one outer transaction) and verified green by
   `scripts/check-gate4a-rpc.ps1` + `scripts/check-grants-global.ps1`.
7. ✅ Gate 4B baseline migrations (`0070`–`0074`, `0076`) applied.
8. ✅ Gate 4B RPC consolidated artifact (`0075`) applied via `psql -f`
   (one script, one outer transaction) and verified green by
   `scripts/check-gate4b-rpc.ps1` + `scripts/check-grants-global.ps1`.

## Immediate (do next)

9. ⏭ Gate 4B TypeScript server function planning/implementation per
   `docs/gate4b-rpc-migrations/0079_gate4b_server_function_contracts.md`.
10. ⏭ Gate 4B UI — property create / list / status / trash / restore.
11. ⏭ Emit `property.*` app_events from the server functions.
12. ⏭ Run remaining items in `TEST_EXPECTATIONS.md` end-to-end.
13. ⏭ Cutover decision: continue on the new project or refine.

## Next


9. **Gate 4A server functions** — TypeScript wrappers calling
   `server_gate4a_request_*` RPCs.
10. **Gate 4A UI** — customer request create / list / detail / edit /
    trash / restore.
11. **Emit `customer_request.*` app_events** from the server functions.
12. **Gate 4B Properties** — listings schema + RPCs + UI.
13. **Customer Memory** — per-customer durable notes/facts the agent
    and AI can query.
14. **Activities** — calls, viewings, follow-ups, tasks.
15. **Matching** — surface properties that fit a customer request.
16. **Documents** — generated PDFs (offers, contracts, viewing slips).
17. **Reporting** — pipeline, conversion, agent performance.
18. **Plan limits / billing** — SaaS-ready.

## Long-term

- Second Lovable project in a dedicated product workspace, pointed at a
  fresh Pro-tier Supabase, for the real sellable SaaS (see
  `.lovable/plan.md` §10).
- Custom domain + branded auth emails.
- i18n full pass (TR primary, EN secondary).
- Audit & security review pass before opening to paying customers.

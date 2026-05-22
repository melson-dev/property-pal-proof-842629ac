# Roadmap

## Immediate (do now)

1. ✅ Handoff pack — `docs/handoff/**` (this step).
2. ⏭ GitHub sync — connect current project to a fresh GitHub repo.
3. ⏭ Create own Supabase project (free tier, eu-west-1).
4. ⏭ Create new Lovable proof project, connect to own Supabase via
   Supabase integration (NOT Lovable Cloud).
5. ⏭ Replay all migrations per `DATABASE_MIGRATION_ORDER.md`.
6. ⏭ Apply Gate 4A RPC consolidated artifact via `psql -f` (one script,
   one transaction).
7. ⏭ Run test plan per `TEST_EXPECTATIONS.md`.
8. ⏭ Cutover decision: continue on the new project or refine.

## After migration is green

9. **Gate 4A server functions** — TypeScript wrappers calling
   `server_gate4a_customer_request_*` RPCs.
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

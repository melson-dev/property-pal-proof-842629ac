# Gate 3 SQL parseability smoke test (G3-T102)

Review-only. Not yet wired into CI. Describes the exact checks the implementation
gate (3A) must add to `vitest` (static text scan) plus a one-shot psql parse
against a throwaway DB.

## A. Static text scan (runs in CI without a DB)

For every file under `docs/gate3-migrations/*.sql` (and, once promoted, every
file under `supabase/migrations/00{20..28}_gate3_*.sql`):

1. **Forbid the legacy DO-block terminator.**
   Regex (multiline): `^end\s*\$\$\s*;\s*$` MUST NOT match any line.
   Failure: `gate3.sql_style.do_block_terminator_legacy` with file + line.

2. **Require explicit `END;` on its own line followed by `$$;`.**
   For every line matching `^do\s*\$\$\s*$`, walk forward until the matching
   closing line. The two trailing lines of that block must be:
   ```
   END;
   $$;
   ```
   (Whitespace tolerated; case-insensitive on `END`.) Failure:
   `gate3.sql_style.do_block_terminator_missing_explicit_end`.

3. **No stray `private.gate3_mutation_dto` references.**
   The v7 refactor removed the composite type. Any remaining occurrence in
   `docs/gate3-migrations/*.sql` or `docs/gate3-server-functions/*.md` (outside
   historical changelog sections) is a drift signal.

## B. Live parse (runs against a scratch DB, optional in CI)

Spin up a disposable Postgres (e.g. `pg_tmp` or the existing supabase-local
db), then for each migration file:

```sh
psql "$SCRATCH_DB_URL" -v ON_ERROR_STOP=1 -f docs/gate3-migrations/0020_gate3_extensions_enums.sql
# ... repeated for 0021..0028 in order
```

A successful run proves PL/pgSQL parseability end-to-end and exercises every
DO-block self-check (extension schema, app_events CHECK, RPC invariants,
return-type invariant, lock-order trigger bindings).

## C. Acceptance

- All three classes (forbidden-pattern, required-pattern, parse) must pass.
- Failure of any single check fails Gate 3 sub-gate 3A.

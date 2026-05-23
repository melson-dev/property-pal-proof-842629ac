# Database Migration Replay Order

Apply each `.sql` file as one `psql -f` invocation against the target
project's DB URL, **in this order, stopping on any error.** Markdown
files are specifications and tests, NOT SQL — skip in replay (listed at
the bottom for reference).

## Replay order (SQL only)

```
docs/gate1-migrations/0001_extensions_and_schemas.sql
docs/gate1-migrations/0002_enums.sql
docs/gate1-migrations/0003_tables.sql
docs/gate1-migrations/0004_functions_private.sql
docs/gate1-migrations/0005_functions_public.sql
docs/gate1-migrations/0006_triggers.sql
docs/gate1-migrations/0007_rls_policies.sql
docs/gate1-migrations/0008_grants.sql
docs/gate1-migrations/0009_gate1_corrective_spec_alignment.sql

docs/gate2-migrations/0010_gate2_storage_buckets.sql
docs/gate2-migrations/0011_gate2_storage_helpers.sql
docs/gate2-migrations/0012_gate2_storage_policies.sql
docs/gate2-migrations/0013_gate2_app_events.sql
docs/gate2-migrations/0014_gate2_storage_upload_intents.sql
docs/gate2-migrations/0015_gate2_rate_limit.sql
docs/gate2-migrations/0016_gate2_grants.sql

docs/gate3-migrations/0020_gate3_extensions_enums.sql
docs/gate3-migrations/0021_gate3_contacts_table.sql
docs/gate3-migrations/0022_gate3_customers_table.sql
docs/gate3-migrations/0023_gate3_indexes.sql
docs/gate3-migrations/0024_gate3_helpers.sql
docs/gate3-migrations/0025_gate3_triggers.sql
docs/gate3-migrations/0026_gate3_rls.sql
docs/gate3-migrations/0027_gate3_app_events_check.sql
docs/gate3-migrations/0028_gate3_rpcs.sql
docs/gate3-migrations/0029_gate3_revoke_client_table_write_privileges.sql
docs/gate3-migrations/0030_gate3_revoke_client_table_maintain_privileges.sql

docs/gate4-0-migrations/0030_gate4_0_enums.sql
docs/gate4-0-migrations/0031_gate4_0_vocabulary_terms.sql
docs/gate4-0-migrations/0032_gate4_0_areas.sql
docs/gate4-0-migrations/0033_gate4_0_feature_tags.sql
docs/gate4-0-migrations/0035_gate4_0_rls_grants.sql
docs/gate4-0-migrations/0037_gate4_0_revoke_client_table_write_privileges.sql

docs/gate4a-migrations/0040_gate4a_vocab_category_premigration.sql
docs/gate4a-migrations/0041_gate4a_customer_requests.sql
docs/gate4a-migrations/0042_gate4a_customer_request_joins.sql
docs/gate4a-migrations/0043_gate4a_rls_grants.sql
docs/gate4a-migrations/0051_gate4a_revoke_client_table_write_privileges.sql

docs/gate4a-seed-migrations/0048_gate4a_customer_request_status_seed.sql

docs/gate4a-app-events-migrations/0050_gate4a_app_events_check.sql

# === Gate 4A RPC — apply as ONE script, ONE outer transaction, NO chunking ===
# This consolidated artifact contains 0052–0057 AND 0060. Do NOT apply 0060
# separately afterwards — it is already inside the artifact.
/mnt/documents/gate4a_rpc_consolidated.sql
#  SHA-256: 439cd698ee4479c9a2acf9d19e8c9fc60997c8c4c4a25d52fe354d8483875f81
#    (re-baselined after provenance review; prior unreproducible handoff SHA
#     92b9841015fd940019370b38eb5259fcbfdb278eb472bb1d9dcfeded469185f7 is
#     superseded. Surface: 13 private mutation cores + 14 public wrappers,
#     default_list is a public read RPC.)
#  Consolidates, in order:
#    docs/gate4a-rpc-migrations/0052_gate4a_rpc_helpers.sql
#    docs/gate4a-rpc-migrations/0053_gate4a_rpc_core_create_update.sql
#    docs/gate4a-rpc-migrations/0054_gate4a_rpc_core_status_visibility_trash_restore.sql
#    docs/gate4a-rpc-migrations/0055_gate4a_rpc_core_set_prefs.sql
#    docs/gate4a-rpc-migrations/0056_gate4a_rpc_public_wrappers.sql
#    docs/gate4a-rpc-migrations/0057_gate4a_rpc_grants_and_invariants.sql
#    docs/gate4a-rpc-migrations/0060_gate4a_area_weight_check.sql
```


## Bootstrap (after all SQL above)

After at least one user has signed up on the new project and the
`on_auth_user_created` trigger has created their profile + personal
workspace, apply a filled-in copy of
`supabase/seeds/template/0001_bootstrap_platform_admin.sql.template`
(replace `<BOOTSTRAP_USER_ID>` with the new user's `auth.users.id`).

Do NOT commit the filled-in copy. Place it under
`supabase/seeds/local/` (gitignored) or pipe directly to `psql`.

## Files to SKIP in replay (markdown specs / tests)

```
docs/gate4-0-migrations/0034_gate4_0_seed_manifest.md
docs/gate4-0-migrations/0036_gate4_0_tests.md
docs/gate4a-migrations/0044_gate4a_seed_manifest.md
docs/gate4a-migrations/0045_gate4a_app_events.md
docs/gate4a-migrations/0046_gate4a_rpc_contracts.md
docs/gate4a-migrations/0047_gate4a_tests.md
docs/gate4a-seed-migrations/0049_gate4a_seed_tests.md
docs/gate4a-app-events-migrations/0051_gate4a_app_events_tests.md
docs/gate4a-rpc-migrations/0058_gate4a_rpc_tests.md
docs/gate4a-rpc-migrations/0059_gate4a_server_function_contracts.md
```

These are read by humans and by future server-function authors, not by
the database.

## Hard rules

- **Gate 4A RPC must be applied as one full script with its single outer
  transaction intact.** Do NOT split, do NOT paste in chunks via a UI
  that wraps each batch in its own transaction. `psql -f` is the
  intended path.
- After Gate 4A RPC: run the verification queries inside
  `0057_gate4a_rpc_grants_and_invariants.sql` (or its post-apply checks
  in `0058_gate4a_rpc_tests.md`) before declaring it green.
- Run `supabase--linter` (or dashboard linter) after the full replay and
  resolve all ERROR-level findings before continuing.

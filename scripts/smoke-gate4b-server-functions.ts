// Gate 4B — Local server-function smoke harness.
//
// Drives the existing Gate 4B TypeScript handlers (src/lib/properties.server.ts)
// against a real Supabase project, going through the SECURITY DEFINER
// `server_gate4b_*` RPCs and `recordEventBestEffort`. Never touches
// `public.properties` or `public.app_events` directly.
//
// LOCAL-ONLY. Service-role key required. Never commit secrets.
//
// Run (bun, recommended):
//   $env:SUPABASE_URL="..." ; $env:SUPABASE_SERVICE_ROLE_KEY="..." ; `
//     bun run scripts/smoke-gate4b-server-functions.ts
//
// Optional overrides:
//   $env:GATE4B_SMOKE_WORKSPACE_ID="..."
//   $env:GATE4B_SMOKE_ACTOR_USER_ID="..."
//   $env:GATE4B_SMOKE_DB_URL="postgres://..."   # read-only DB URL for
//                                                # app_events verification.
//                                                # Required to assert the
//                                                # 7-event property.* sequence
//                                                # and metadata sanitization,
//                                                # because service_role has
//                                                # NO SELECT on app_events
//                                                # by design. Aliased as DB_URL.
//
// If unset, the harness reads the first workspace and first member of
// that workspace via the service-role client (read-only lookups).

import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import {
  handleCreateProperty,
  handleListDefaultProperties,
  handleUpdateProperty,
  handleSetPropertyStatus,
  handleTrashProperty,
  handleRestoreProperty,
} from '../src/lib/properties.server';

// ---------- preflight ----------

const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_SERVICE_ROLE_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;
const WORKSPACE_OVERRIDE = process.env.GATE4B_SMOKE_WORKSPACE_ID;
const ACTOR_OVERRIDE = process.env.GATE4B_SMOKE_ACTOR_USER_ID;
const SMOKE_DB_URL =
  process.env.GATE4B_SMOKE_DB_URL ?? process.env.DB_URL ?? '';

if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) {
  console.error(
    'FATAL: SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.',
  );
  process.exit(2);
}

// IMPORTANT: properties.server.ts imports `@/integrations/supabase/client.server`
// which constructs its own admin client from SUPABASE_URL +
// SUPABASE_SERVICE_ROLE_KEY. We only need a separate admin client here for
// read-only lookup of workspace/actor and post-hoc audit checks.
const admin: SupabaseClient = createClient(
  SUPABASE_URL,
  SUPABASE_SERVICE_ROLE_KEY,
  { auth: { persistSession: false, autoRefreshToken: false } },
);

// ---------- helpers ----------

const TITLE_PREFIX = 'GATE4B_SMOKE_';
const FORBIDDEN_META_KEYS = new Set([
  'price',
  'address',
  'address_text',
  'owner_contact_id',
  'area_id',
  'payload',
  'row',
  'diff',
  'no_op',
  'slug_redacted',
]);

type StepResult = { name: string; pass: boolean; note?: string };
const steps: StepResult[] = [];

function rec(name: string, pass: boolean, note?: string) {
  steps.push({ name, pass, note });
  // eslint-disable-next-line no-console
  console.log(`${pass ? 'PASS' : 'FAIL'}  ${name}${note ? '  — ' + note : ''}`);
}

function fail(msg: string): never {
  console.error(`FATAL: ${msg}`);
  throw new Error(msg);
}

async function resolveWorkspaceAndActor(): Promise<{
  workspace_id: string;
  actor_user_id: string;
}> {
  const workspace_override = WORKSPACE_OVERRIDE ?? '';
  const actor_override = ACTOR_OVERRIDE ?? '';

  // Fast path: both env overrides supplied — skip the DB lookup entirely.
  if (workspace_override && actor_override) {
    return { workspace_id: workspace_override, actor_user_id: actor_override };
  }

  // Discover a (workspace_id, user_id) pair via workspace_members alone.
  // NOTE: public.workspaces has NO deleted_at column in this schema; do not
  // filter on it. workspace_members columns: workspace_id, user_id, role,
  // created_at (no deleted_at / inactive flag).
  let query = admin
    .from('workspace_members')
    .select('workspace_id, user_id, created_at')
    .order('created_at', { ascending: true })
    .limit(1);

  if (workspace_override) query = query.eq('workspace_id', workspace_override);
  if (actor_override) query = query.eq('user_id', actor_override);

  const { data, error } = await query;
  if (error) fail(`workspace_members lookup failed: ${error.message}`);
  if (!data || data.length === 0) {
    fail(
      'no workspace_members row found. Set GATE4B_SMOKE_WORKSPACE_ID and ' +
        'GATE4B_SMOKE_ACTOR_USER_ID to a valid (workspace, member) pair, or ' +
        'seed at least one workspace_members row in the proof DB.',
    );
  }
  const row = data![0] as { workspace_id: string; user_id: string };
  return {
    workspace_id: workspace_override || row.workspace_id,
    actor_user_id: actor_override || row.user_id,
  };
}

function checkSanitizedMetadata(
  event_type: string,
  metadata: Record<string, unknown> | null,
): { ok: boolean; note: string } {
  const m = metadata ?? {};
  for (const k of Object.keys(m)) {
    if (FORBIDDEN_META_KEYS.has(k)) {
      return { ok: false, note: `forbidden key '${k}' in ${event_type}` };
    }
  }
  if ('changed_fields' in m) {
    const cf = (m as { changed_fields: unknown }).changed_fields;
    if (!Array.isArray(cf) || !cf.every((x) => typeof x === 'string')) {
      return { ok: false, note: `changed_fields not string[] in ${event_type}` };
    }
  }
  return { ok: true, note: 'meta clean' };
}

type AppEventRow = {
  event_type: string;
  metadata: Record<string, unknown> | null;
  occurred_at: string;
  id: number;
};

// service_role intentionally has NO SELECT on public.app_events (only
// INSERT, per the approved Gate 4B grant posture). Reads MUST go through
// a direct read-only DB_URL (psql / pg). When no DB_URL is supplied we
// SKIP the event verification block with a clear warning instead of
// failing the smoke. Never log DB_URL.
async function fetchEventsViaDbUrl(
  workspace_id: string,
  property_id: string,
): Promise<AppEventRow[] | null> {
  if (!SMOKE_DB_URL) return null;
  let pg: typeof import('pg');
  try {
    pg = await import('pg');
  } catch {
    console.warn(
      'WARN: GATE4B_SMOKE_DB_URL set but "pg" is not installed. ' +
        'Install with `npm i -D pg` (or `bun add -d pg`) to enable ' +
        'read-only app_events verification. Skipping event assertions.',
    );
    return null;
  }
  const client = new pg.Client({ connectionString: SMOKE_DB_URL });
  await client.connect();
  try {
    const res = await client.query(
      `SELECT id, event_type, metadata, occurred_at
         FROM public.app_events
        WHERE workspace_id = $1
          AND subject_type = 'property'
          AND subject_id   = $2
        ORDER BY id ASC`,
      [workspace_id, property_id],
    );
    return res.rows.map((r) => ({
      id: Number(r.id),
      event_type: String(r.event_type),
      metadata:
        r.metadata && typeof r.metadata === 'object'
          ? (r.metadata as Record<string, unknown>)
          : null,
      occurred_at: String(r.occurred_at),
    }));
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    // PostgreSQL "insufficient_privilege" (SQLSTATE 42501) — the DB_URL
    // role cannot SELECT public.app_events. This is NOT a property-flow
    // failure; treat as a skipped verification with a clear warning.
    const code = (err as { code?: string } | null)?.code;
    if (code === '42501' || /permission denied/i.test(msg)) {
      console.warn(
        '\nWARN: app_events verification skipped: provided DB_URL cannot ' +
          'SELECT public.app_events (permission denied). Property ' +
          'server-function flow is unaffected. To enable event ' +
          'verification, supply a DB_URL whose role has SELECT on ' +
          'public.app_events (no grant change should be made just for ' +
          'the smoke harness without review).',
      );
      return null;
    }
    throw err;
  } finally {
    await client.end().catch(() => {});
  }
}

// ---------- main ----------

async function main() {
  console.log('=== Gate 4B server-function smoke ===');
  const { workspace_id, actor_user_id } = await resolveWorkspaceAndActor();
  console.log('workspace_id    =', workspace_id);
  console.log('actor_user_id   =', actor_user_id);

  const ctx = { userId: actor_user_id, correlationId: 'smoke-gate4b' };
  const title = `${TITLE_PREFIX}${Date.now()}`;
  let property_id: string | undefined;

  try {
    // 1. create
    const created = await handleCreateProperty(
      {
        workspace_id,
        title,
        op_type: 'sale',
        currency_code: 'TRY',
        owner_contact_id: null,
        total_floors: 5,
        floor: 2,
      },
      ctx,
    );
    property_id = created.property_id;
    rec('createProperty', true, `property_id=${property_id}`);
    console.log('property_id     =', property_id);

    // 2. list — confirm visible
    const list1 = await handleListDefaultProperties({ workspace_id }, ctx);
    const list1Rows = (list1.rows ?? []) as Array<{ id?: string; property_id?: string }>;
    const seen1 = list1Rows.some((r) => r.id === property_id || r.property_id === property_id);
    if (!seen1) {
      console.log(
        `  list1 shape: count=${list1Rows.length} firstKeys=${
          list1Rows[0] ? Object.keys(list1Rows[0]).join(',') : '(empty)'
        }`,
      );
    }
    rec('listDefaultProperties (after create)', seen1);

    // 3. real update — title change
    const newTitle = `${title}_v2`;
    await handleUpdateProperty(
      { property_id: property_id!, title: newTitle },
      ctx,
    );
    rec('updateProperty (title change)', true);

    // 4. no-op update — same title
    await handleUpdateProperty(
      { property_id: property_id!, title: newTitle },
      ctx,
    );
    rec('updateProperty (no-op)', true);

    // 5. clear nullable field total_floors
    await handleUpdateProperty(
      { property_id: property_id!, clear_fields: ['total_floors'] },
      ctx,
    );
    rec('updateProperty (clear total_floors)', true);

    // 6. setStatus → passive
    await handleSetPropertyStatus(
      { property_id: property_id!, status_slug: 'passive' },
      ctx,
    );
    rec('setPropertyStatus → passive', true);

    // 7. trash
    await handleTrashProperty(
      { property_id: property_id!, reason: 'mistake' },
      ctx,
    );
    rec('trashProperty', true);

    // 8. restore
    await handleRestoreProperty({ property_id: property_id! }, ctx);
    rec('restoreProperty', true);

    // 9. list again — confirm visible after restore
    const list2 = await handleListDefaultProperties({ workspace_id }, ctx);
    const list2Rows = (list2.rows ?? []) as Array<{ id?: string; property_id?: string }>;
    const seen2 = list2Rows.some((r) => r.id === property_id || r.property_id === property_id);
    if (!seen2) {
      console.log(
        `  list2 shape: count=${list2Rows.length} firstKeys=${
          list2Rows[0] ? Object.keys(list2Rows[0]).join(',') : '(empty)'
        }`,
      );
    }
    rec('listDefaultProperties (after restore)', seen2);

    // 10. final cleanup trash (soft-delete)
    await handleTrashProperty(
      { property_id: property_id!, reason: 'other' },
      ctx,
    );
    rec('trashProperty (final cleanup)', true);

    // ----- app_events assertions -----
    // service_role has no SELECT on public.app_events by design. We use a
    // read-only DB_URL (psql/pg) when supplied; otherwise we skip with a
    // clear warning and leave the property-handler results green.
    const events = await fetchEventsViaDbUrl(workspace_id, property_id!);
    if (events === null) {
      if (!SMOKE_DB_URL) {
        console.warn(
          '\nWARN: app_events read verification skipped because ' +
            'service_role intentionally has no SELECT; provide ' +
            'GATE4B_SMOKE_DB_URL for read-only verification.',
        );
        rec('app_events verification', true, 'skipped (no DB_URL)');
      } else {
        // fetchEventsViaDbUrl already printed the permission-denied warning.
        rec(
          'app_events verification',
          true,
          'skipped (DB_URL role lacks SELECT on public.app_events)',
        );
      }
    } else {
      console.log('\n--- emitted app_events ---');
      for (const e of events) {
        console.log(
          `  ${e.occurred_at}  #${e.id}  ${e.event_type}  ${JSON.stringify(e.metadata ?? {})}`,
        );
      }

      const expectedSequence = [
        'property.created',
        'property.updated', // title
        'property.updated', // total_floors clear
        'property.status_changed',
        'property.trashed',
        'property.restored',
        'property.trashed', // final cleanup
      ];
      const actualSequence = events.map((e) => e.event_type);
      const sequenceMatch =
        actualSequence.length === expectedSequence.length &&
        actualSequence.every((t, i) => t === expectedSequence[i]);
      rec(
        'event sequence (no event for no-op)',
        sequenceMatch,
        `expected=${expectedSequence.join(',')} actual=${actualSequence.join(',')}`,
      );

      let allMetaClean = true;
      for (const e of events) {
        const r = checkSanitizedMetadata(e.event_type, e.metadata);
        if (!r.ok) {
          allMetaClean = false;
          rec(`metadata sanitized: ${e.event_type}`, false, r.note);
        }
      }
      if (allMetaClean) rec('metadata sanitized (all events)', true);

      const updateEvents = events.filter((e) => e.event_type === 'property.updated');
      const titleEvt = updateEvents[0];
      const clearEvt = updateEvents[1];
      if (titleEvt) {
        const cf = (titleEvt.metadata as { changed_fields?: unknown })?.changed_fields;
        rec(
          'updated.changed_fields includes "title"',
          Array.isArray(cf) && (cf as string[]).includes('title'),
          `cf=${JSON.stringify(cf)}`,
        );
      }
      if (clearEvt) {
        const cf = (clearEvt.metadata as { changed_fields?: unknown })?.changed_fields;
        rec(
          'updated.changed_fields includes "total_floors"',
          Array.isArray(cf) && (cf as string[]).includes('total_floors'),
          `cf=${JSON.stringify(cf)}`,
        );
      }
    }

    // ----- final cleanup verification (no direct properties SELECT) -----
    // The harness must NOT read public.properties directly: service_role
    // / DB_URL roles do not have table SELECT under the approved Gate 4B
    // posture. Authoritative cleanup result is the final
    // trashProperty PASS above; we additionally verify absence from the
    // default list via the server-function handler.
    const listFinal = await handleListDefaultProperties({ workspace_id }, ctx);
    const listFinalRows = (listFinal.rows ?? []) as Array<{
      id?: string;
      property_id?: string;
    }>;
    const stillVisible = listFinalRows.some(
      (r) => r.id === property_id || r.property_id === property_id,
    );
    rec(
      'final cleanup verified via listDefaultProperties absence',
      !stillVisible,
      stillVisible ? 'property still present in default list' : undefined,
    );

    // Optional direct deleted_at probe via DB_URL (debug only). If the
    // DB_URL role lacks SELECT on public.properties (permission denied /
    // 42501), skip with a clear warning — never fatal.
    if (SMOKE_DB_URL) {
      try {
        const pg = await import('pg');
        const client = new pg.Client({ connectionString: SMOKE_DB_URL });
        await client.connect();
        try {
          const res = await client.query(
            'SELECT deleted_at FROM public.properties WHERE id = $1',
            [property_id!],
          );
          const softDeleted = !!res.rows[0]?.deleted_at;
          rec('final deleted_at direct verification (debug)', softDeleted);
        } finally {
          await client.end().catch(() => {});
        }
      } catch (probeErr) {
        const pmsg = probeErr instanceof Error ? probeErr.message : String(probeErr);
        const pcode = (probeErr as { code?: string } | null)?.code;
        if (pcode === '42501' || /permission denied/i.test(pmsg)) {
          console.warn(
            '\nWARN: final deleted_at direct verification skipped: ' +
              'DB_URL role cannot SELECT public.properties.',
          );
        } else {
          console.warn(`\nWARN: final deleted_at direct probe failed: ${pmsg}`);
        }
      }
    }
  } catch (err) {
    const msg = (err as Error)?.message ?? String(err);
    rec('smoke aborted', false, msg);
    // Attempt cleanup
    if (property_id) {
      try {
        await handleTrashProperty(
          { property_id, reason: 'other' },
          ctx,
        );
        console.error(`Cleanup trash attempted for ${property_id}`);
      } catch (cleanupErr) {
        const cmsg = (cleanupErr as Error)?.message ?? String(cleanupErr);
        // Already trashed by an earlier successful step — harmless, do not
        // obscure the real failure above.
        if (cmsg.includes('property_already_trashed')) {
          console.error(`Cleanup noop for ${property_id}: already trashed`);
        } else {
          console.error(`Cleanup trash failed for ${property_id}: ${cmsg}`);
        }
      }
    }
    console.error('\nFAILURE REPORT:', msg);
    summarize();
    process.exit(1);
  }

  summarize();
  const anyFail = steps.some((s) => !s.pass);
  process.exit(anyFail ? 1 : 0);
}

function summarize() {
  const pass = steps.filter((s) => s.pass).length;
  const total = steps.length;
  console.log(`\n=== SUMMARY: ${pass}/${total} steps passed ===`);
}

main().catch((e) => {
  console.error('Unhandled:', (e as Error).message);
  // Use exitCode + return so Node can flush stdio and close open libuv
  // handles (Supabase keepalive sockets) cleanly instead of asserting
  // `!(handle->flags & UV_HANDLE_CLOSING)` on hard process.exit().
  process.exitCode = 1;
});

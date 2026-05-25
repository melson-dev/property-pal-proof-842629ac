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
  let workspace_id = WORKSPACE_OVERRIDE ?? '';
  let actor_user_id = ACTOR_OVERRIDE ?? '';

  if (!workspace_id) {
    const { data, error } = await admin
      .from('workspaces')
      .select('id')
      .is('deleted_at', null)
      .order('created_at', { ascending: true })
      .limit(1);
    if (error) fail(`workspace lookup failed: ${error.message}`);
    if (!data || data.length === 0) fail('no workspace found');
    workspace_id = (data![0] as { id: string }).id;
  }

  if (!actor_user_id) {
    const { data, error } = await admin
      .from('workspace_members')
      .select('user_id')
      .eq('workspace_id', workspace_id)
      .order('created_at', { ascending: true })
      .limit(1);
    if (error) fail(`workspace member lookup failed: ${error.message}`);
    if (!data || data.length === 0) {
      fail(`no member found for workspace ${workspace_id}`);
    }
    actor_user_id = (data![0] as { user_id: string }).user_id;
  }

  return { workspace_id, actor_user_id };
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

async function fetchEvents(
  workspace_id: string,
  property_id: string,
): Promise<
  Array<{ event_type: string; metadata: Record<string, unknown> | null; created_at: string }>
> {
  const { data, error } = await admin
    .from('app_events')
    .select('event_type, metadata, created_at')
    .eq('workspace_id', workspace_id)
    .eq('subject_type', 'property')
    .eq('subject_id', property_id)
    .order('created_at', { ascending: true });
  if (error) fail(`app_events read failed: ${error.message}`);
  return (data ?? []) as Array<{
    event_type: string;
    metadata: Record<string, unknown> | null;
    created_at: string;
  }>;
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
    const seen1 = (list1.rows as Array<{ id?: string }>).some(
      (r) => r.id === property_id,
    );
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
    const seen2 = (list2.rows as Array<{ id?: string }>).some(
      (r) => r.id === property_id,
    );
    rec('listDefaultProperties (after restore)', seen2);

    // 10. final cleanup trash (soft-delete)
    await handleTrashProperty(
      { property_id: property_id!, reason: 'other' },
      ctx,
    );
    rec('trashProperty (final cleanup)', true);

    // ----- app_events assertions -----
    const events = await fetchEvents(workspace_id, property_id!);
    console.log('\n--- emitted app_events ---');
    for (const e of events) {
      console.log(`  ${e.created_at}  ${e.event_type}  ${JSON.stringify(e.metadata ?? {})}`);
    }

    const expectedSequence = [
      'property.created',
      'property.updated',        // title
      'property.updated',        // total_floors clear
      'property.status_changed',
      'property.trashed',
      'property.restored',
      'property.trashed',        // final cleanup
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

    // ----- final state check (read via service role only for verification) -----
    const { data: finalRow, error: finalErr } = await admin
      .from('properties')
      .select('id, deleted_at')
      .eq('id', property_id!)
      .single();
    if (finalErr) fail(`final state read failed: ${finalErr.message}`);
    const softDeleted = !!(finalRow as { deleted_at: string | null }).deleted_at;
    rec('final cleanup: property soft-deleted', softDeleted);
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
        console.error(
          `Cleanup trash failed for ${property_id}: ${(cleanupErr as Error).message}`,
        );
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
  process.exit(1);
});

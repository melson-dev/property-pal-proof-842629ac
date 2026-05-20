// SERVER-ONLY. All Supabase admin / service-role usage lives here.
// Never include signed_upload_url, signed read url, token, or provider response body
// in thrown errors, logs, events, or test snapshots.
import { randomUUID, randomBytes } from 'node:crypto';
import type { SupabaseClient } from '@supabase/supabase-js';
import { supabaseAdmin } from '@/integrations/supabase/client.server';
import type { Database } from '@/integrations/supabase/types';
import {
  TEMP_BUCKET,
  MIME_EXT,
  TEMP_MAX_BYTES,
  INTENT_TTL_SECONDS,
  SIGNED_READ_TTL_DEFAULT,
  SIGNED_READ_TTL_MAX,
  VALIDATED_TTL_HOURS,
} from './storage.constants';
import {
  UploadInitInput,
  SignedReadUrlInput,
  TempKeyInput,
  type UploadInitInput as UploadInitInputT,
  type SignedReadUrlInput as SignedReadUrlInputT,
  type TempKeyInput as TempKeyInputT,
} from './storage.schemas';
import { recordEventStrict, recordEventBestEffort } from './app-events.server';
import { consumeRateLimit } from './rate-limit.server';

export class StorageFnError extends Error {
  status: number;
  code: string;
  constructor(status: number, code: string, message?: string) {
    super(message ?? code);
    this.status = status;
    this.code = code;
  }
}

const fail = (status: number, code: string): never => {
  throw new StorageFnError(status, code);
};

// Startup guard — block silent downgrade to .list()
function assertInfoApi() {
  const fileApi = supabaseAdmin.storage.from(TEMP_BUCKET) as unknown as {
    info?: unknown;
  };
  if (typeof fileApi.info !== 'function') {
    throw new Error('info_api_unavailable');
  }
}

// Generate a non-PII opaque key segment.
function shortId(): string {
  return randomBytes(16).toString('base64url');
}

function parseWorkspaceFromKey(key: string): string | null {
  // Mirrors private._internal_storage_workspace_id: workspace/{uuid}/{rest}
  if (!key || key.length === 0 || key.length > 1024) return null;
  if (key.endsWith('/')) return null;
  if (key.includes('..') || key.includes('//') || key.includes('\\\\')) return null;
  if (!key.startsWith('workspace/')) return null;
  const parts = key.split('/');
  if (parts.length < 3) return null;
  const ws = parts[1];
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(ws)) return null;
  if (!parts[2] || parts[2].length === 0) return null;
  return ws;
}

type Ctx = {
  supabase: SupabaseClient<Database>;
  userId: string;
};

// ============================================================
// uploadInit
// ============================================================
export async function handleUploadInit(
  rawInput: unknown,
  ctx: Ctx,
): Promise<{
  temp_bucket_id: typeof TEMP_BUCKET;
  temp_object_key: string;
  signed_upload_url: string;
  expires_at_app: string;
  expires_at_provider: string;
  max_bytes: number;
}> {
  let input: UploadInitInputT;
  try {
    input = UploadInitInput.parse(rawInput);
  } catch {
    fail(400, 'invalid_input');
  }
  input = input!;

  const workspace_id = input.target_payload.workspace_id;

  // Role check via RLS-scoped client (acts as the user).
  const { data: roleOk, error: roleErr } = await ctx.supabase.rpc(
    'current_user_has_min_workspace_role',
    { _workspace_id: workspace_id, _min: 'agent' },
  );
  if (roleErr || roleOk !== true) fail(403, 'forbidden');

  let allowed: boolean;
  try {
    allowed = await consumeRateLimit(workspace_id, 'storage.upload_init');
  } catch {
    fail(429, 'rate_limited');
    return undefined as never;
  }
  if (!allowed) fail(429, 'rate_limited');

  assertInfoApi();

  const ext = MIME_EXT[input.mime];
  const temp_object_key = `workspace/${workspace_id}/uploads/${ctx.userId}/${shortId()}.${ext}`;
  const now = new Date();
  const appExpires = new Date(now.getTime() + INTENT_TTL_SECONDS * 1000);

  const { data: intent, error: insertErr } = await supabaseAdmin
    .from('storage_upload_intents')
    .insert({
      workspace_id,
      actor_user_id: ctx.userId,
      temp_bucket_id: TEMP_BUCKET,
      target_kind: 'workspace_temp_upload',
      target_payload: { workspace_id } as any,
      temp_object_key,
      expected_mime: input.mime,
      expected_size_bytes: input.size_bytes,
      status: 'initialized',
      app_expires_at: appExpires.toISOString(),
    })
    .select('id')
    .single();

  if (insertErr || !intent) fail(500, 'internal_error');

  const intentId = intent!.id;

  const { data: signed, error: signErr } = await supabaseAdmin.storage
    .from(TEMP_BUCKET)
    .createSignedUploadUrl(temp_object_key);

  if (signErr || !signed?.signedUrl) {
    await supabaseAdmin.from('storage_upload_intents').delete().eq('id', intentId);
    fail(500, 'internal_error');
  }

  const signedUrl = signed!.signedUrl;

  // STRICT audit BEFORE returning bearer credential.
  try {
    await recordEventStrict({
      event_type: 'storage.upload_init',
      workspace_id,
      actor_user_id: ctx.userId,
      subject_type: 'storage_object',
      subject_id: temp_object_key,
      metadata: {
        bucket_id: TEMP_BUCKET,
        object_key: temp_object_key,
        expected_mime: input.mime,
        expected_size_bytes: input.size_bytes,
      } as any,
    });
  } catch {
    // Compensating cleanup: delete intent + best-effort remove object.
    await supabaseAdmin.from('storage_upload_intents').delete().eq('id', intentId);
    try {
      await supabaseAdmin.storage.from(TEMP_BUCKET).remove([temp_object_key]);
    } catch {
      // swallow — object likely not uploaded yet
    }
    // Do NOT log the signed URL or provider response.
    fail(500, 'internal_error');
  }

  return {
    temp_bucket_id: TEMP_BUCKET,
    temp_object_key,
    signed_upload_url: signedUrl,
    expires_at_app: appExpires.toISOString(),
    expires_at_provider: new Date(now.getTime() + 2 * 60 * 60 * 1000).toISOString(),
    max_bytes: TEMP_MAX_BYTES,
  };
}

// ============================================================
// signedReadUrl
// ============================================================
export async function handleSignedReadUrl(
  rawInput: unknown,
  ctx: Ctx,
): Promise<{ url: string; expires_at: string }> {
  let input: SignedReadUrlInputT;
  try {
    input = SignedReadUrlInput.parse(rawInput);
  } catch {
    fail(400, 'invalid_input');
  }
  input = input!;

  const parsed_ws = parseWorkspaceFromKey(input.object_key);
  if (!parsed_ws) fail(403, 'forbidden');

  if (input.bucket === TEMP_BUCKET) {
    const { data: intent, error: intentErr } = await supabaseAdmin
      .from('storage_upload_intents')
      .select('actor_user_id, workspace_id, temp_bucket_id, target_kind')
      .eq('temp_bucket_id', TEMP_BUCKET)
      .eq('temp_object_key', input.object_key)
      .maybeSingle();
    if (intentErr || !intent) fail(403, 'forbidden');
    if (
      intent!.actor_user_id !== ctx.userId ||
      intent!.workspace_id !== parsed_ws ||
      intent!.temp_bucket_id !== TEMP_BUCKET ||
      intent!.target_kind !== 'workspace_temp_upload'
    ) {
      fail(403, 'forbidden');
    }
  } else {
    // property-photos / generated-documents → workspace-member, platform admin denied.
    const { data: isMember, error: memErr } = await ctx.supabase.rpc(
      'current_user_is_workspace_member',
      { _workspace_id: parsed_ws! },
    );
    if (memErr || isMember !== true) fail(403, 'forbidden');
  }

  let allowed: boolean;
  try {
    allowed = await consumeRateLimit(parsed_ws!, 'storage.signed_url.read');
  } catch {
    fail(429, 'rate_limited');
    return undefined as never;
  }
  if (!allowed) fail(429, 'rate_limited');

  const ttl = Math.min(
    Math.max(input.ttl_seconds ?? SIGNED_READ_TTL_DEFAULT, 1),
    SIGNED_READ_TTL_MAX,
  );

  const { data: signed, error: signErr } = await supabaseAdmin.storage
    .from(input.bucket)
    .createSignedUrl(input.object_key, ttl);
  if (signErr || !signed?.signedUrl) fail(500, 'internal_error');

  const url = signed!.signedUrl;
  const expires_at = new Date(Date.now() + ttl * 1000).toISOString();

  try {
    await recordEventStrict({
      event_type: 'storage.signed_url_issued',
      workspace_id: parsed_ws!,
      actor_user_id: ctx.userId,
      subject_type: 'storage_object',
      subject_id: input.object_key,
      metadata: {
        bucket_id: input.bucket,
        object_key: input.object_key,
        ttl_seconds: ttl,
      } as any,
    });
  } catch {
    // URL never leaves the server. No url field in response.
    fail(500, 'internal_error');
  }

  return { url, expires_at };
}

// ============================================================
// commitUpload / validateUpload
// ============================================================
export async function handleCommitUpload(
  rawInput: unknown,
  ctx: Ctx,
): Promise<{ ok: true; size: number; mime: string }> {
  let input: TempKeyInputT;
  try {
    input = TempKeyInput.parse(rawInput);
  } catch {
    fail(400, 'invalid_input');
  }
  input = input!;

  assertInfoApi();

  const { data: intent, error: intentErr } = await supabaseAdmin
    .from('storage_upload_intents')
    .select(
      'id, status, workspace_id, actor_user_id, temp_bucket_id, target_kind, expected_mime, expected_size_bytes, app_expires_at',
    )
    .eq('temp_object_key', input.temp_object_key)
    .maybeSingle();
  if (intentErr || !intent) fail(403, 'forbidden');

  if (intent!.status === 'validated') fail(409, 'already_validated');
  if (intent!.status !== 'initialized') fail(409, 'invalid_state');

  const parsed_ws = parseWorkspaceFromKey(input.temp_object_key);
  if (
    !parsed_ws ||
    parsed_ws !== intent!.workspace_id ||
    intent!.temp_bucket_id !== TEMP_BUCKET ||
    intent!.target_kind !== 'workspace_temp_upload'
  ) {
    fail(403, 'forbidden');
  }
  if (intent!.actor_user_id !== ctx.userId) fail(403, 'forbidden');

  if (new Date(intent!.app_expires_at).getTime() < Date.now()) {
    await supabaseAdmin
      .from('storage_upload_intents')
      .update({ status: 'expired', failure_reason: 'app_expired' })
      .eq('id', intent!.id);
    try {
      await supabaseAdmin.storage.from(TEMP_BUCKET).remove([input.temp_object_key]);
    } catch {
      /* ignore */
    }
    fail(410, 'expired');
  }

  // Defense in depth: caller still has agent role.
  const { data: roleOk } = await ctx.supabase.rpc('current_user_has_min_workspace_role', {
    _workspace_id: intent!.workspace_id,
    _min: 'agent',
  });
  if (roleOk !== true) fail(403, 'forbidden');

  // REQUIRED: use .info(). Never .list() as fallback.
  const fileApi = supabaseAdmin.storage.from(TEMP_BUCKET) as unknown as {
    info: (path: string) => Promise<{
      data: { contentType?: string; size?: number; metadata?: { mimetype?: string; size?: number } } | null;
      error: { message: string; status?: number } | null;
    }>;
  };
  const { data: info, error: infoErr } = await fileApi.info(input.temp_object_key);

  if (infoErr || !info) {
    // Missing object or other read failure → mark failed.
    await supabaseAdmin
      .from('storage_upload_intents')
      .update({ status: 'failed', failure_reason: 'object_missing' })
      .eq('id', intent!.id);
    fail(409, 'invalid_object');
  }

  const observedMime = info!.contentType ?? info!.metadata?.mimetype ?? '';
  const observedSize = info!.size ?? info!.metadata?.size ?? -1;

  if (observedMime !== intent!.expected_mime || observedSize > intent!.expected_size_bytes) {
    try {
      await supabaseAdmin.storage.from(TEMP_BUCKET).remove([input.temp_object_key]);
    } catch {
      /* ignore */
    }
    await supabaseAdmin
      .from('storage_upload_intents')
      .update({ status: 'failed', failure_reason: 'mime_or_size_mismatch' })
      .eq('id', intent!.id);
    fail(409, 'invalid_object');
  }

  await supabaseAdmin
    .from('storage_upload_intents')
    .update({ status: 'validated', validated_at: new Date().toISOString() })
    .eq('id', intent!.id);

  await recordEventBestEffort({
    event_type: 'storage.upload_validated',
    workspace_id: intent!.workspace_id,
    actor_user_id: ctx.userId,
    subject_type: 'storage_object',
    subject_id: input.temp_object_key,
    metadata: {
      bucket_id: TEMP_BUCKET,
      object_key: input.temp_object_key,
      size: observedSize,
      mime: observedMime,
    } as any,
  });

  return { ok: true, size: observedSize, mime: observedMime };
}

// ============================================================
// deleteTempUpload
// ============================================================
export async function handleDeleteTempUpload(
  rawInput: unknown,
  ctx: Ctx,
): Promise<{ ok: true }> {
  let input: TempKeyInputT;
  try {
    input = TempKeyInput.parse(rawInput);
  } catch {
    fail(400, 'invalid_input');
  }
  input = input!;

  const parsed_ws = parseWorkspaceFromKey(input.temp_object_key);
  if (!parsed_ws) fail(400, 'invalid_input');

  const { data: intent, error: intentErr } = await supabaseAdmin
    .from('storage_upload_intents')
    .select('id, status, workspace_id, actor_user_id, temp_bucket_id, target_kind')
    .eq('temp_object_key', input.temp_object_key)
    .maybeSingle();
  if (intentErr || !intent) fail(404, 'not_found');

  if (
    intent!.temp_bucket_id !== TEMP_BUCKET ||
    intent!.target_kind !== 'workspace_temp_upload' ||
    intent!.workspace_id !== parsed_ws
  ) {
    fail(403, 'forbidden');
  }
  if (intent!.actor_user_id !== ctx.userId) fail(403, 'forbidden');

  const { data: roleOk } = await ctx.supabase.rpc('current_user_has_min_workspace_role', {
    _workspace_id: intent!.workspace_id,
    _min: 'agent',
  });
  if (roleOk !== true) fail(403, 'forbidden');

  try {
    await supabaseAdmin.storage.from(TEMP_BUCKET).remove([input.temp_object_key]);
  } catch {
    /* tolerated; idempotent */
  }

  if (intent!.status === 'initialized') {
    await supabaseAdmin
      .from('storage_upload_intents')
      .update({ status: 'expired', failure_reason: 'deleted_by_user' })
      .eq('id', intent!.id);
  }

  await recordEventBestEffort({
    event_type: 'storage.delete',
    workspace_id: intent!.workspace_id,
    actor_user_id: ctx.userId,
    subject_type: 'storage_object',
    subject_id: input.temp_object_key,
    metadata: { bucket_id: TEMP_BUCKET, object_key: input.temp_object_key } as any,
  });

  return { ok: true };
}

// ============================================================
// cleanupTempUploads (called from HMAC-verified cron route)
// ============================================================
export async function runCleanupTempUploads(): Promise<{
  deleted_objects: number;
  expired_intents: number;
  validated_reaped: number;
}> {
  let expired_intents = 0;
  let validated_reaped = 0;
  let deleted_objects = 0;

  const nowIso = new Date().toISOString();
  const staleValidatedIso = new Date(
    Date.now() - VALIDATED_TTL_HOURS * 3600 * 1000,
  ).toISOString();

  // 1. Expired initialized intents
  const { data: expiredRows } = await supabaseAdmin
    .from('storage_upload_intents')
    .select('id, temp_object_key')
    .eq('status', 'initialized')
    .lt('app_expires_at', nowIso)
    .limit(500);
  for (const row of expiredRows ?? []) {
    try {
      await supabaseAdmin.storage.from(TEMP_BUCKET).remove([row.temp_object_key]);
    } catch (e) {
      console.error('[cleanup] remove failed', (e as Error)?.message);
    }
    const { error: updErr } = await supabaseAdmin
      .from('storage_upload_intents')
      .update({ status: 'expired', failure_reason: 'app_expired' })
      .eq('id', row.id);
    if (!updErr) expired_intents++;
  }

  // 2. Stale validated intents
  const { data: staleRows } = await supabaseAdmin
    .from('storage_upload_intents')
    .select('id, temp_object_key')
    .eq('status', 'validated')
    .lt('validated_at', staleValidatedIso)
    .limit(500);
  for (const row of staleRows ?? []) {
    try {
      await supabaseAdmin.storage.from(TEMP_BUCKET).remove([row.temp_object_key]);
    } catch (e) {
      console.error('[cleanup] remove failed', (e as Error)?.message);
    }
    const { error: updErr } = await supabaseAdmin
      .from('storage_upload_intents')
      .update({ status: 'expired', failure_reason: 'validated_unclaimed_ttl' })
      .eq('id', row.id);
    if (!updErr) validated_reaped++;
  }

  // 3. Orphan objects in temp-uploads older than 24h with no intent.
  // Bounded pass — sweep top-level workspace folders, listing one level deep.
  // (Best-effort; future gates may add a worker.)
  const cutoffMs = Date.now() - VALIDATED_TTL_HOURS * 3600 * 1000;
  try {
    const { data: rootList } = await supabaseAdmin.storage
      .from(TEMP_BUCKET)
      .list('', { limit: 1000 });
    for (const folder of rootList ?? []) {
      if (folder.id !== null) continue; // only folders
      // Walk one workspace folder; rely on storage_upload_intents to detect orphans.
      const { data: wsList } = await supabaseAdmin.storage
        .from(TEMP_BUCKET)
        .list(folder.name, { limit: 1000 });
      for (const obj of wsList ?? []) {
        if (obj.id === null) continue; // skip subfolders here (depth-limited sweep)
        const createdMs = obj.created_at ? Date.parse(obj.created_at) : Date.now();
        if (createdMs >= cutoffMs) continue;
        const fullKey = `${folder.name}/${obj.name}`;
        const { data: intentRow } = await supabaseAdmin
          .from('storage_upload_intents')
          .select('id')
          .eq('temp_object_key', fullKey)
          .maybeSingle();
        if (intentRow) continue;
        try {
          await supabaseAdmin.storage.from(TEMP_BUCKET).remove([fullKey]);
          deleted_objects++;
        } catch (e) {
          console.error('[cleanup] orphan remove failed', (e as Error)?.message);
        }
      }
    }
  } catch (e) {
    console.error('[cleanup] orphan scan failed', (e as Error)?.message);
  }

  await recordEventBestEffort({
    event_type: 'storage.cleanup_temp',
    workspace_id: null,
    actor_user_id: null,
    metadata: { deleted_objects, expired_intents, validated_reaped } as any,
  });

  return { deleted_objects, expired_intents, validated_reaped };
}

// Silence unused-import warnings while keeping type surface stable.
void randomUUID;

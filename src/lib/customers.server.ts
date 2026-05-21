// Gate 3D — Customers server-only handlers.
//
// SERVER-ONLY. Same invariants as contacts.server.ts.

import { supabaseAdmin } from '@/integrations/supabase/client.server';
import { recordEventBestEffort, type EventType } from './app-events.server';
import { mapGate3Error, Gate3ApiError } from './gate3-errors.server';
import { logGate3Error, logGate3Warn } from './gate3-log.server';
import {
  CUSTOMER_MUTABLE_FIELDS,
  CustomerStatus,
  type CustomerCreateInput,
  type CustomerUpdateInput,
  type CustomerChangeStatusInput,
  type CustomerAssignInput,
  type CustomerTrashInput,
  type CustomerRestoreInput,
} from './gate3.schemas';

type RpcDto = {
  row_id: string;
  workspace_id: string;
  event_type: string;
  metadata: Record<string, unknown>;
};

type Ctx = { userId: string; correlationId?: string };

const CUSTOMER_FIELD_NAME = /^[a-z_][a-z0-9_]{0,63}$/;
const CUSTOMER_FIELD_SET = new Set<string>(CUSTOMER_MUTABLE_FIELDS);
const STATUS_SET = new Set<string>(CustomerStatus.options);

export function sanitizeCustomerMetadata(
  event: EventType,
  raw: Record<string, unknown> | null | undefined,
  ctx: Ctx,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  if (!raw || typeof raw !== 'object') return out;

  if (event === 'customer.updated') {
    const arr = (raw as { changed_fields?: unknown }).changed_fields;
    if (Array.isArray(arr)) {
      const kept: string[] = [];
      let dropped = 0;
      for (const item of arr) {
        if (
          typeof item === 'string' &&
          CUSTOMER_FIELD_NAME.test(item) &&
          CUSTOMER_FIELD_SET.has(item)
        ) {
          kept.push(item);
        } else {
          dropped += 1;
        }
      }
      out.changed_fields = kept;
      if (dropped > 0) {
        logGate3Warn({
          fn: 'customer.update',
          event,
          note: `dropped_changed_fields=${dropped}`,
          correlationId: ctx.correlationId,
        });
      }
    } else {
      out.changed_fields = [];
    }
    return out;
  }

  if (event === 'customer.status_changed') {
    const from = (raw as { from?: unknown }).from;
    const to = (raw as { to?: unknown }).to;
    if (typeof from === 'string' && STATUS_SET.has(from)) out.from = from;
    if (typeof to === 'string' && STATUS_SET.has(to)) out.to = to;
    return out;
  }

  if (event === 'customer.assigned') {
    // RPC DTO carries assigned_to_present:boolean (privacy-safe by RPC design).
    // We never persist names/emails/display_name regardless of input.
    const p = (raw as { assigned_to_present?: unknown }).assigned_to_present;
    if (typeof p === 'boolean') out.assigned_to_present = p;
    return out;
  }

  if (event === 'customer.trashed') {
    const r = (raw as { reason?: unknown }).reason;
    if (typeof r === 'string' && /^[a-z_]{1,32}$/.test(r)) out.reason = r;
    return out;
  }

  // created / restored have no metadata fields.
  return out;
}

async function callRpc(
  fnName: string,
  rpc: string,
  args: Record<string, unknown>,
  ctx: Ctx,
): Promise<RpcDto> {
  const cleaned: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(args)) {
    if (v !== undefined) cleaned[k] = v;
  }
  const { data, error } = await supabaseAdmin.rpc(rpc as never, cleaned as never);
  if (error) {
    const api = mapGate3Error(error);
    logGate3Error({
      fn: fnName,
      event: 'unknown',
      apiCode: api.code,
      gate3Code: api.gate3Code,
      correlationId: ctx.correlationId,
    });
    throw api;
  }
  if (!data || typeof data !== 'object') {
    const api = new Gate3ApiError(500, 'INTERNAL');
    logGate3Error({ fn: fnName, event: 'unknown', apiCode: api.code, correlationId: ctx.correlationId });
    throw api;
  }
  return data as RpcDto;
}

async function recordSafe(
  fnName: string,
  dto: RpcDto,
  event: EventType,
  ctx: Ctx,
): Promise<void> {
  try {
    const metadata = sanitizeCustomerMetadata(event, dto.metadata, ctx);
    await recordEventBestEffort({
      event_type: event,
      workspace_id: dto.workspace_id ?? null,
      actor_user_id: ctx.userId,
      subject_type: 'customer',
      subject_id: dto.row_id,
      metadata,
    });
  } catch {
    logGate3Warn({ fn: fnName, event, note: 'event_record_threw', correlationId: ctx.correlationId });
  }
}

// ---------- handlers ----------

export async function handleCustomerCreate(
  data: CustomerCreateInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const payload: Record<string, unknown> = {};
  if (data.workspace_id !== undefined) payload.workspace_id = data.workspace_id; // advisory
  if (data.status !== undefined) payload.status = data.status;
  if (data.source !== undefined) payload.source = data.source;
  if (data.channel !== undefined) payload.channel = data.channel;
  if (data.assigned_to !== undefined) payload.assigned_to = data.assigned_to;
  if (data.account_owner_user_id !== undefined) {
    payload.account_owner_user_id = data.account_owner_user_id;
  }
  const dto = await callRpc(
    'customer.create',
    'server_gate3_customer_create',
    {
      _actor_user_id: ctx.userId,
      _contact_id: data.contact_id,
      _payload: payload,
    },
    ctx,
  );
  await recordSafe('customer.create', dto, 'customer.created', ctx);
  return { row_id: dto.row_id };
}

export async function handleCustomerUpdate(
  data: CustomerUpdateInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const payload: Record<string, unknown> = {};
  if (data.source !== undefined) payload.source = data.source;
  if (data.channel !== undefined) payload.channel = data.channel;
  if (data.account_owner_user_id !== undefined) {
    payload.account_owner_user_id = data.account_owner_user_id;
  }
  const dto = await callRpc(
    'customer.update',
    'server_gate3_customer_update',
    {
      _actor_user_id: ctx.userId,
      _customer_id: data.customer_id,
      _payload: payload,
    },
    ctx,
  );
  await recordSafe('customer.update', dto, 'customer.updated', ctx);
  return { row_id: dto.row_id };
}

export async function handleCustomerChangeStatus(
  data: CustomerChangeStatusInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const dto = await callRpc(
    'customer.changeStatus',
    'server_gate3_customer_change_status',
    {
      _actor_user_id: ctx.userId,
      _customer_id: data.customer_id,
      _to_status: data.to_status,
    },
    ctx,
  );
  await recordSafe('customer.changeStatus', dto, 'customer.status_changed', ctx);
  return { row_id: dto.row_id };
}

export async function handleCustomerAssign(
  data: CustomerAssignInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const dto = await callRpc(
    'customer.assign',
    'server_gate3_customer_assign',
    {
      _actor_user_id: ctx.userId,
      _customer_id: data.customer_id,
      _assigned_to: data.assigned_to,
    },
    ctx,
  );
  await recordSafe('customer.assign', dto, 'customer.assigned', ctx);
  return { row_id: dto.row_id };
}

export async function handleCustomerTrash(
  data: CustomerTrashInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const dto = await callRpc(
    'customer.trash',
    'server_gate3_customer_trash',
    {
      _actor_user_id: ctx.userId,
      _customer_id: data.customer_id,
      _reason: data.reason,
    },
    ctx,
  );
  await recordSafe('customer.trash', dto, 'customer.trashed', ctx);
  return { row_id: dto.row_id };
}

export async function handleCustomerRestore(
  data: CustomerRestoreInput,
  ctx: Ctx,
): Promise<{ row_id: string }> {
  const dto = await callRpc(
    'customer.restore',
    'server_gate3_customer_restore',
    {
      _actor_user_id: ctx.userId,
      _customer_id: data.customer_id,
    },
    ctx,
  );
  await recordSafe('customer.restore', dto, 'customer.restored', ctx);
  return { row_id: dto.row_id };
}

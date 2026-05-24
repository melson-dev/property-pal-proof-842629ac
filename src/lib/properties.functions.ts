// Gate 4B — Properties / Mülk public createServerFn entry points.
//
// IMPORT-BOUNDARY RULES (asserted by gate4b-static.test.ts):
//   * MUST NOT import @/integrations/supabase/client.server at module scope
//   * MUST NOT import any *.server.ts at module scope
//   * MUST NOT re-export anything from any *.server.ts
//   * MUST NOT use `export * from`
//
// Server-only handlers are loaded via DYNAMIC import inside each handler body.
// Zod schemas live in properties.schemas.ts (client-safe) so
// .inputValidator stays synchronous.
//
// HARD RULE:
//   `_actor_user_id` must come ONLY from context.userId. No handler may
//   read actor/user fields from the input payload. Schemas are .strict()
//   so spoof fields are rejected at parse time too.
//
// `setPropertyVisibility` is exposed as future-proofing per
// docs/gate4b-rpc-migrations/0079 §7 — NOT to be surfaced in the UI yet
// (visibility always sent as `private`).
import { createServerFn } from '@tanstack/react-start';
import { setResponseStatus } from '@tanstack/react-start/server';
import { requireSupabaseAuth } from '@/integrations/supabase/auth-middleware';
import {
  PropertyCreateInput,
  PropertyUpdateInput,
  PropertySetStatusInput,
  PropertySetVisibilityInput,
  PropertyTrashInput,
  PropertyRestoreInput,
  PropertyDefaultListInput,
} from './properties.schemas';

type ErrorEnvelope = { error: { code: string } };

async function runOrEnvelope<T>(fn: () => Promise<T>): Promise<T | ErrorEnvelope> {
  try {
    return await fn();
  } catch (e) {
    const status = (e as { httpStatus?: number })?.httpStatus ?? 500;
    const code = (e as { code?: string })?.code ?? 'gate4b.internal_error';
    setResponseStatus(status);
    // Never leak message/detail/gate4bCode in API body.
    return { error: { code } };
  }
}

export const createProperty = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => PropertyCreateInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCreateProperty } = await import('./properties.server');
    return runOrEnvelope(() => handleCreateProperty(data, { userId: context.userId }));
  });

export const updateProperty = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => PropertyUpdateInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleUpdateProperty } = await import('./properties.server');
    return runOrEnvelope(() => handleUpdateProperty(data, { userId: context.userId }));
  });

export const setPropertyStatus = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => PropertySetStatusInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetPropertyStatus } = await import('./properties.server');
    return runOrEnvelope(() => handleSetPropertyStatus(data, { userId: context.userId }));
  });

export const setPropertyVisibility = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => PropertySetVisibilityInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetPropertyVisibility } = await import('./properties.server');
    return runOrEnvelope(() => handleSetPropertyVisibility(data, { userId: context.userId }));
  });

export const trashProperty = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => PropertyTrashInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleTrashProperty } = await import('./properties.server');
    return runOrEnvelope(() => handleTrashProperty(data, { userId: context.userId }));
  });

export const restoreProperty = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => PropertyRestoreInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleRestoreProperty } = await import('./properties.server');
    return runOrEnvelope(() => handleRestoreProperty(data, { userId: context.userId }));
  });

export const listDefaultProperties = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => PropertyDefaultListInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleListDefaultProperties } = await import('./properties.server');
    return runOrEnvelope(() => handleListDefaultProperties(data, { userId: context.userId }));
  });

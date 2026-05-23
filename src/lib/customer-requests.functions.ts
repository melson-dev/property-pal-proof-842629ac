// Gate 4A — Customer Requests / Talep public createServerFn entry points.
//
// IMPORT-BOUNDARY RULES (asserted by gate4a-static.test.ts):
//   * MUST NOT import @/integrations/supabase/client.server at module scope
//   * MUST NOT import any *.server.ts at module scope
//   * MUST NOT re-export anything from any *.server.ts
//   * MUST NOT use `export * from`
//
// Server-only handlers are loaded via DYNAMIC import inside each handler body.
// Zod schemas live in customer-requests.schemas.ts (client-safe) so
// .inputValidator stays synchronous — mirrors Gate 3.
//
// HARD RULE (asserted by G4A-S14):
//   `_actor_user_id` must come ONLY from context.userId. No handler may
//   ever read `data._actor_user_id` / `data.actor_user_id` / `data.userId`.
//   Schemas are .strict() so spoof fields are rejected at parse time too.
//
// Default list: POST chosen to match Gate 3's existing server-fn convention
// (every Gate 3 server fn uses POST; there is no existing GET list server
// fn to mirror). POST also keeps complex/optional arg encoding consistent
// across the surface and avoids URL-arg quoting gotchas.
import { createServerFn } from '@tanstack/react-start';
import { setResponseStatus } from '@tanstack/react-start/server';
import { requireSupabaseAuth } from '@/integrations/supabase/auth-middleware';
import {
  CustomerRequestCreateInput,
  CustomerRequestUpdateInput,
  CustomerRequestSetStatusInput,
  CustomerRequestSetVisibilityInput,
  CustomerRequestTrashInput,
  CustomerRequestRestoreInput,
  CustomerRequestSetAreasInput,
  CustomerRequestSetFeaturesInput,
  CustomerRequestSetVocabInput,
  CustomerRequestDefaultListInput,
} from './customer-requests.schemas';

type ErrorEnvelope = { error: { code: string } };

async function runOrEnvelope<T>(fn: () => Promise<T>): Promise<T | ErrorEnvelope> {
  try {
    return await fn();
  } catch (e) {
    const status = (e as { httpStatus?: number })?.httpStatus ?? 500;
    const code = (e as { code?: string })?.code ?? 'gate4a.internal_error';
    setResponseStatus(status);
    // Never leak message/detail/gate4aCode in API body.
    return { error: { code } };
  }
}

export const createCustomerRequest = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestCreateInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCreateCustomerRequest } = await import('./customer-requests.server');
    return runOrEnvelope(() => handleCreateCustomerRequest(data, { userId: context.userId }));
  });

export const updateCustomerRequest = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestUpdateInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleUpdateCustomerRequest } = await import('./customer-requests.server');
    return runOrEnvelope(() => handleUpdateCustomerRequest(data, { userId: context.userId }));
  });

export const setCustomerRequestStatus = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestSetStatusInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetCustomerRequestStatus } = await import('./customer-requests.server');
    return runOrEnvelope(() => handleSetCustomerRequestStatus(data, { userId: context.userId }));
  });

export const setCustomerRequestVisibility = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestSetVisibilityInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetCustomerRequestVisibility } = await import('./customer-requests.server');
    return runOrEnvelope(() =>
      handleSetCustomerRequestVisibility(data, { userId: context.userId }),
    );
  });

export const trashCustomerRequest = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestTrashInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleTrashCustomerRequest } = await import('./customer-requests.server');
    return runOrEnvelope(() => handleTrashCustomerRequest(data, { userId: context.userId }));
  });

export const restoreCustomerRequest = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestRestoreInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleRestoreCustomerRequest } = await import('./customer-requests.server');
    return runOrEnvelope(() => handleRestoreCustomerRequest(data, { userId: context.userId }));
  });

export const setCustomerRequestAreas = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestSetAreasInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetCustomerRequestAreas } = await import('./customer-requests.server');
    return runOrEnvelope(() => handleSetCustomerRequestAreas(data, { userId: context.userId }));
  });

export const setCustomerRequestFeatures = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestSetFeaturesInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetCustomerRequestFeatures } = await import('./customer-requests.server');
    return runOrEnvelope(() => handleSetCustomerRequestFeatures(data, { userId: context.userId }));
  });

export const setCustomerRequestVocabPurposes = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestSetVocabInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetCustomerRequestVocabPurposes } = await import('./customer-requests.server');
    return runOrEnvelope(() =>
      handleSetCustomerRequestVocabPurposes(data, { userId: context.userId }),
    );
  });

export const setCustomerRequestVocabPropertyTypes = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestSetVocabInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetCustomerRequestVocabPropertyTypes } = await import(
      './customer-requests.server'
    );
    return runOrEnvelope(() =>
      handleSetCustomerRequestVocabPropertyTypes(data, { userId: context.userId }),
    );
  });

export const setCustomerRequestVocabRoomCounts = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestSetVocabInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetCustomerRequestVocabRoomCounts } = await import('./customer-requests.server');
    return runOrEnvelope(() =>
      handleSetCustomerRequestVocabRoomCounts(data, { userId: context.userId }),
    );
  });

export const setCustomerRequestVocabFloorPrefs = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestSetVocabInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetCustomerRequestVocabFloorPrefs } = await import('./customer-requests.server');
    return runOrEnvelope(() =>
      handleSetCustomerRequestVocabFloorPrefs(data, { userId: context.userId }),
    );
  });

export const setCustomerRequestVocabBuildingAgePrefs = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestSetVocabInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSetCustomerRequestVocabBuildingAgePrefs } = await import(
      './customer-requests.server'
    );
    return runOrEnvelope(() =>
      handleSetCustomerRequestVocabBuildingAgePrefs(data, { userId: context.userId }),
    );
  });

export const listDefaultCustomerRequests = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRequestDefaultListInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleListDefaultCustomerRequests } = await import('./customer-requests.server');
    return runOrEnvelope(() =>
      handleListDefaultCustomerRequests(data, { userId: context.userId }),
    );
  });

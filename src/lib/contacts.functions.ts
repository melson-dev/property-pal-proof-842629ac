// Gate 3D — Contacts public createServerFn entry points.
//
// IMPORT-BOUNDARY RULES (enforced by gate3-static.test.ts):
//   * MUST NOT import @/integrations/supabase/client.server at module scope
//   * MUST NOT import any *.server.ts at module scope
//   * MUST NOT re-export anything from any *.server.ts
//   * MUST NOT use `export * from`
//
// Server-only handlers are loaded via DYNAMIC import inside each handler body.
// Zod schemas live in gate3.schemas.ts (client-safe) so .inputValidator stays
// synchronous, mirroring storage.functions.ts.
import { createServerFn } from '@tanstack/react-start';
import { setResponseStatus } from '@tanstack/react-start/server';
import { requireSupabaseAuth } from '@/integrations/supabase/auth-middleware';
import {
  ContactCreateInput,
  ContactUpdateInput,
  ContactTrashInput,
  ContactRestoreInput,
} from './gate3.schemas';

type ErrorEnvelope = { error: { code: string } };

async function runOrEnvelope<T>(fn: () => Promise<T>): Promise<T | ErrorEnvelope> {
  try {
    return await fn();
  } catch (e) {
    const status = (e as { httpStatus?: number })?.httpStatus ?? 500;
    const code = (e as { code?: string })?.code ?? 'INTERNAL';
    setResponseStatus(status);
    // Never leak message/details/gate3Code in API body.
    return { error: { code } };
  }
}

export const contactCreate = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => ContactCreateInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleContactCreate } = await import('./contacts.server');
    return runOrEnvelope(() => handleContactCreate(data, { userId: context.userId }));
  });

export const contactUpdate = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => ContactUpdateInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleContactUpdate } = await import('./contacts.server');
    return runOrEnvelope(() => handleContactUpdate(data, { userId: context.userId }));
  });

export const contactTrash = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => ContactTrashInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleContactTrash } = await import('./contacts.server');
    return runOrEnvelope(() => handleContactTrash(data, { userId: context.userId }));
  });

export const contactRestore = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => ContactRestoreInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleContactRestore } = await import('./contacts.server');
    return runOrEnvelope(() => handleContactRestore(data, { userId: context.userId }));
  });

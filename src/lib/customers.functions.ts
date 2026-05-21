// Gate 3D — Customers public createServerFn entry points.
//
// Same import-boundary rules as contacts.functions.ts.
import { createServerFn } from '@tanstack/react-start';
import { setResponseStatus } from '@tanstack/react-start/server';
import { requireSupabaseAuth } from '@/integrations/supabase/auth-middleware';
import {
  CustomerCreateInput,
  CustomerUpdateInput,
  CustomerChangeStatusInput,
  CustomerAssignInput,
  CustomerTrashInput,
  CustomerRestoreInput,
} from './gate3.schemas';

type ErrorEnvelope = { error: { code: string } };

async function runOrEnvelope<T>(fn: () => Promise<T>): Promise<T | ErrorEnvelope> {
  try {
    return await fn();
  } catch (e) {
    const status = (e as { httpStatus?: number })?.httpStatus ?? 500;
    const code = (e as { code?: string })?.code ?? 'INTERNAL';
    setResponseStatus(status);
    return { error: { code } };
  }
}

export const customerCreate = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerCreateInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCustomerCreate } = await import('./customers.server');
    return runOrEnvelope(() => handleCustomerCreate(data, { userId: context.userId }));
  });

export const customerUpdate = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerUpdateInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCustomerUpdate } = await import('./customers.server');
    return runOrEnvelope(() => handleCustomerUpdate(data, { userId: context.userId }));
  });

export const customerChangeStatus = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerChangeStatusInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCustomerChangeStatus } = await import('./customers.server');
    return runOrEnvelope(() => handleCustomerChangeStatus(data, { userId: context.userId }));
  });

export const customerAssign = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerAssignInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCustomerAssign } = await import('./customers.server');
    return runOrEnvelope(() => handleCustomerAssign(data, { userId: context.userId }));
  });

export const customerTrash = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerTrashInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCustomerTrash } = await import('./customers.server');
    return runOrEnvelope(() => handleCustomerTrash(data, { userId: context.userId }));
  });

export const customerRestore = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => CustomerRestoreInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCustomerRestore } = await import('./customers.server');
    return runOrEnvelope(() => handleCustomerRestore(data, { userId: context.userId }));
  });

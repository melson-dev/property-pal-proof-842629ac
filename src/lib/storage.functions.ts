// Gate 2B — public createServerFn entry points.
//
// IMPORT-BOUNDARY RULES (enforced; do not change without security review):
//   * MUST NOT import @/integrations/supabase/client.server
//   * MUST NOT import any *.server.ts at module scope
//   * MUST NOT re-export anything from any *.server.ts
//   * MUST NOT use `export * from` (any source)
//
// Server-only handlers are pulled in via DYNAMIC import inside each handler.
//
// Never include signed_upload_url, signed read url, token, or provider response body
// in thrown errors, logs, events, or test snapshots.
import { createServerFn } from '@tanstack/react-start';
import { setResponseStatus } from '@tanstack/react-start/server';
import { requireSupabaseAuth } from '@/integrations/supabase/auth-middleware';
import { UploadInitInput, SignedReadUrlInput, TempKeyInput } from './storage.schemas';

type ErrorEnvelope = { error: { code: string; message: string } };

async function runOrEnvelope<T>(fn: () => Promise<T>): Promise<T | ErrorEnvelope> {
  try {
    return await fn();
  } catch (e) {
    const status = (e as { status?: number })?.status ?? 500;
    const code = (e as { code?: string })?.code ?? 'internal_error';
    setResponseStatus(status);
    // Generic message only — never leak provider responses.
    return { error: { code, message: code } };
  }
}

export const uploadInit = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => UploadInitInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleUploadInit } = await import('./storage.server');
    return runOrEnvelope(() =>
      handleUploadInit(data, { supabase: context.supabase, userId: context.userId }),
    );
  });

export const signedReadUrl = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => SignedReadUrlInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleSignedReadUrl } = await import('./storage.server');
    return runOrEnvelope(() =>
      handleSignedReadUrl(data, { supabase: context.supabase, userId: context.userId }),
    );
  });

export const commitUpload = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => TempKeyInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCommitUpload } = await import('./storage.server');
    return runOrEnvelope(() =>
      handleCommitUpload(data, { supabase: context.supabase, userId: context.userId }),
    );
  });

// Alias bound to the same handler — both names invoke commitUpload.
export const validateUpload = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => TempKeyInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleCommitUpload } = await import('./storage.server');
    return runOrEnvelope(() =>
      handleCommitUpload(data, { supabase: context.supabase, userId: context.userId }),
    );
  });

export const deleteTempUpload = createServerFn({ method: 'POST' })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) => TempKeyInput.parse(input))
  .handler(async ({ data, context }) => {
    const { handleDeleteTempUpload } = await import('./storage.server');
    return runOrEnvelope(() =>
      handleDeleteTempUpload(data, { supabase: context.supabase, userId: context.userId }),
    );
  });

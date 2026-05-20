// Gate 2B — client-safe zod schemas. NO secrets.
import { z } from 'zod';
import {
  TEMP_MIME_ALLOW,
  TEMP_MAX_BYTES,
  SIGNED_READ_BUCKETS,
  SIGNED_READ_TTL_MAX,
} from './storage.constants';

export const UploadInitInput = z
  .object({
    target_kind: z.literal('workspace_temp_upload'),
    target_payload: z.object({ workspace_id: z.string().uuid() }).strict(),
    mime: z.enum(TEMP_MIME_ALLOW),
    size_bytes: z.number().int().positive().max(TEMP_MAX_BYTES),
  })
  .strict();
export type UploadInitInput = z.infer<typeof UploadInitInput>;

export const SignedReadUrlInput = z
  .object({
    bucket: z.enum(SIGNED_READ_BUCKETS),
    object_key: z.string().min(1).max(1024),
    ttl_seconds: z.number().int().positive().max(SIGNED_READ_TTL_MAX).optional(),
  })
  .strict();
export type SignedReadUrlInput = z.infer<typeof SignedReadUrlInput>;

export const TempKeyInput = z
  .object({ temp_object_key: z.string().min(1).max(1024) })
  .strict();
export type TempKeyInput = z.infer<typeof TempKeyInput>;

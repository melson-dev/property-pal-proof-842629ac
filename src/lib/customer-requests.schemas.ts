// Gate 4A — Zod input schemas for Customer Requests / Talep.
//
// CLIENT-SAFE FILE. Only Zod schemas + literal enums.
// Does NOT import client.server, app-events.server, or any *.server.ts.
//
// HARD RULE (asserted by gate4a-static.test.ts G4A-S13):
//   No schema declares `_actor_user_id`, `actor_user_id`, `userId`,
//   `owner_user_id`, or `created_by`. The actor is sourced exclusively
//   from `context.userId` inside the server fn handler.
//
// All schemas use `.strict()` so spoof fields are REJECTED at parse time,
// not silently stripped.

import { z } from 'zod';

// ---------- shared string enums (mirror Postgres enums) ----------
// Source of truth: docs/gate1-migrations/0002_enums.sql + 0020 + Gate 4A.
// Re-verified against src/integrations/supabase/types.ts at write time.

export const Visibility = z.enum(['private', 'workspace']);
export type Visibility = z.infer<typeof Visibility>;

export const OpType = z.enum(['sale', 'rent']);
export type OpType = z.infer<typeof OpType>;

export const CurrencyCode = z.enum(['TRY', 'USD', 'EUR', 'GBP']);
export type CurrencyCode = z.infer<typeof CurrencyCode>;

export const TrashReason = z.enum([
  'user_request',
  'duplicate',
  'mistake',
  'not_relevant',
  'other',
]);
export type TrashReason = z.infer<typeof TrashReason>;

/** Approved customer-request status slugs (server-side enforced too). */
export const StatusSlug = z.enum(['open', 'paused', 'fulfilled', 'cancelled']);
export type StatusSlug = z.infer<typeof StatusSlug>;

/** Mutable field allow-list for `Update.clear_fields` and changed-field sanitizer. */
export const CUSTOMER_REQUEST_MUTABLE_FIELDS = [
  'op_type',
  'currency_code',
  'budget_min',
  'budget_max',
  'min_gross_sqm',
  'max_gross_sqm',
] as const;
export const ClearableField = z.enum(CUSTOMER_REQUEST_MUTABLE_FIELDS);

const Uuid = z.string().uuid();

// ---------- create ----------

export const CustomerRequestCreateInput = z
  .object({
    customer_id: Uuid,
    op_type: OpType,
    currency_code: CurrencyCode,
    visibility: Visibility.optional(),
    budget_min: z.number().nonnegative().optional(),
    budget_max: z.number().nonnegative().optional(),
    min_gross_sqm: z.number().int().nonnegative().optional(),
    max_gross_sqm: z.number().int().nonnegative().optional(),
    status_slug: StatusSlug.optional(),
  })
  .strict()
  .superRefine((v, ctx) => {
    if (v.budget_min != null && v.budget_max != null && v.budget_min > v.budget_max) {
      ctx.addIssue({ code: 'custom', message: 'budget_range_invalid', path: ['budget_max'] });
    }
    if (v.min_gross_sqm != null && v.max_gross_sqm != null && v.min_gross_sqm > v.max_gross_sqm) {
      ctx.addIssue({ code: 'custom', message: 'sqm_range_invalid', path: ['max_gross_sqm'] });
    }
  });
export type CustomerRequestCreateInput = z.infer<typeof CustomerRequestCreateInput>;

// ---------- update ----------

export const CustomerRequestUpdateInput = z
  .object({
    request_id: Uuid,
    op_type: OpType.optional(),
    currency_code: CurrencyCode.optional(),
    budget_min: z.number().nonnegative().optional(),
    budget_max: z.number().nonnegative().optional(),
    min_gross_sqm: z.number().int().nonnegative().optional(),
    max_gross_sqm: z.number().int().nonnegative().optional(),
    clear_fields: z.array(ClearableField).max(CUSTOMER_REQUEST_MUTABLE_FIELDS.length).optional(),
  })
  .strict();
export type CustomerRequestUpdateInput = z.infer<typeof CustomerRequestUpdateInput>;

// ---------- status / visibility / trash / restore ----------

export const CustomerRequestSetStatusInput = z
  .object({
    request_id: Uuid,
    status_slug: StatusSlug,
  })
  .strict();
export type CustomerRequestSetStatusInput = z.infer<typeof CustomerRequestSetStatusInput>;

export const CustomerRequestSetVisibilityInput = z
  .object({
    request_id: Uuid,
    visibility: Visibility,
  })
  .strict();
export type CustomerRequestSetVisibilityInput = z.infer<typeof CustomerRequestSetVisibilityInput>;

export const CustomerRequestTrashInput = z
  .object({
    request_id: Uuid,
    reason: TrashReason,
  })
  .strict();
export type CustomerRequestTrashInput = z.infer<typeof CustomerRequestTrashInput>;

export const CustomerRequestRestoreInput = z
  .object({
    request_id: Uuid,
  })
  .strict();
export type CustomerRequestRestoreInput = z.infer<typeof CustomerRequestRestoreInput>;

// ---------- areas / features (bounded payloads) ----------

const AREAS_CAP = 64;
const FEATURES_CAP = 64;

export const PreferredArea = z
  .object({
    area_id: Uuid,
    weight: z.number().int().min(0).max(100).optional(),
  })
  .strict();

export const CustomerRequestSetAreasInput = z
  .object({
    request_id: Uuid,
    preferred: z.array(PreferredArea).max(AREAS_CAP).optional(),
    excluded: z.array(Uuid).max(AREAS_CAP).optional(),
  })
  .strict();
export type CustomerRequestSetAreasInput = z.infer<typeof CustomerRequestSetAreasInput>;

export const CustomerRequestSetFeaturesInput = z
  .object({
    request_id: Uuid,
    required: z.array(Uuid).max(FEATURES_CAP).optional(),
    excluded: z.array(Uuid).max(FEATURES_CAP).optional(),
  })
  .strict();
export type CustomerRequestSetFeaturesInput = z.infer<typeof CustomerRequestSetFeaturesInput>;

// ---------- vocab setters (shared shape) ----------

const VOCAB_CAP = 32;

export const CustomerRequestSetVocabInput = z
  .object({
    request_id: Uuid,
    term_ids: z.array(Uuid).max(VOCAB_CAP),
  })
  .strict();
export type CustomerRequestSetVocabInput = z.infer<typeof CustomerRequestSetVocabInput>;

// ---------- default list ----------

export const CustomerRequestDefaultListInput = z
  .object({
    workspace_id: Uuid,
    limit: z.number().int().min(1).max(200).optional(),
    offset: z.number().int().min(0).optional(),
  })
  .strict();
export type CustomerRequestDefaultListInput = z.infer<typeof CustomerRequestDefaultListInput>;

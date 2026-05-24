// Gate 4B — Zod input schemas for Properties / Mülk.
//
// CLIENT-SAFE FILE. Only Zod schemas + literal enums.
// Does NOT import client.server, app-events.server, or any *.server.ts.
//
// HARD RULE (asserted by gate4b-static.test.ts):
//   No schema declares `_actor_user_id`, `actor_user_id`, `userId`,
//   `owner_user_id`, or `created_by`. The actor is sourced exclusively
//   from `context.userId` inside the server fn handler.
//
// All schemas use `.strict()` so spoof fields are REJECTED at parse time.

import { z } from 'zod';

// ---------- shared string enums (mirror Postgres enums) ----------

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

/** Approved property status slugs (server-side enforced too). */
export const PropertyStatusSlug = z.enum([
  'active',
  'passive',
  'sold',
  'rented',
  'archived',
]);
export type PropertyStatusSlug = z.infer<typeof PropertyStatusSlug>;

/**
 * Mutable field allow-list for `Update.clear_fields` and the
 * changed-fields metadata sanitizer. Names ONLY; the values themselves
 * are PII-sensitive and are never written to app_events.
 */
export const PROPERTY_MUTABLE_FIELDS = [
  'title',
  'op_type',
  'currency_code',
  'price',
  'property_type_term_id',
  'room_count_term_id',
  'building_age_term_id',
  'area_id',
  'address_text',
  'gross_sqm',
  'net_sqm',
  'floor',
  'floor_label',
  'total_floors',
  'owner_contact_id',
] as const;
export const ClearableField = z.enum(PROPERTY_MUTABLE_FIELDS);

const Uuid = z.string().uuid();
const Title = z.string().trim().min(1).max(200);
const AddressText = z.string().trim().max(1024);
const FloorLabel = z.string().trim().max(64);
const NonNegNum = z.number().nonnegative();
const NonNegInt = z.number().int().nonnegative();
const Int = z.number().int();

function applyDimensionRefines<
  T extends {
    net_sqm?: number | null;
    gross_sqm?: number | null;
    floor?: number | null;
    total_floors?: number | null;
  },
>(v: T, ctx: z.RefinementCtx) {
  if (
    v.net_sqm != null &&
    v.gross_sqm != null &&
    v.net_sqm > v.gross_sqm
  ) {
    ctx.addIssue({ code: 'custom', path: ['net_sqm'], message: 'net_gt_gross' });
  }
  if (
    v.floor != null &&
    v.total_floors != null &&
    v.floor >= 0 &&
    v.floor > v.total_floors
  ) {
    ctx.addIssue({ code: 'custom', path: ['floor'], message: 'floor_gt_total' });
  }
}

// ---------- create ----------

export const PropertyCreateInput = z
  .object({
    workspace_id: Uuid,
    title: Title,
    op_type: OpType,
    currency_code: CurrencyCode.optional(),
    status_slug: PropertyStatusSlug.optional(),
    owner_contact_id: Uuid.nullable().optional(),
    property_type_term_id: Uuid.nullable().optional(),
    room_count_term_id: Uuid.nullable().optional(),
    building_age_term_id: Uuid.nullable().optional(),
    price: NonNegNum.nullable().optional(),
    area_id: Uuid.nullable().optional(),
    address_text: AddressText.nullable().optional(),
    gross_sqm: NonNegNum.nullable().optional(),
    net_sqm: NonNegNum.nullable().optional(),
    floor: Int.nullable().optional(),
    floor_label: FloorLabel.nullable().optional(),
    total_floors: NonNegInt.nullable().optional(),
    visibility: Visibility.optional(),
  })
  .strict()
  .superRefine(applyDimensionRefines);
export type PropertyCreateInput = z.infer<typeof PropertyCreateInput>;

// ---------- update ----------

export const PropertyUpdateInput = z
  .object({
    property_id: Uuid,
    title: Title.optional(),
    op_type: OpType.optional(),
    currency_code: CurrencyCode.optional(),
    price: NonNegNum.optional(),
    property_type_term_id: Uuid.optional(),
    room_count_term_id: Uuid.optional(),
    building_age_term_id: Uuid.optional(),
    area_id: Uuid.optional(),
    address_text: AddressText.optional(),
    gross_sqm: NonNegNum.optional(),
    net_sqm: NonNegNum.optional(),
    floor: Int.optional(),
    floor_label: FloorLabel.optional(),
    total_floors: NonNegInt.optional(),
    owner_contact_id: Uuid.optional(),
    clear_fields: z
      .array(ClearableField)
      .max(PROPERTY_MUTABLE_FIELDS.length)
      .optional(),
  })
  .strict()
  .superRefine(applyDimensionRefines);
export type PropertyUpdateInput = z.infer<typeof PropertyUpdateInput>;

// ---------- status / visibility / trash / restore ----------

export const PropertySetStatusInput = z
  .object({
    property_id: Uuid,
    status_slug: PropertyStatusSlug,
  })
  .strict();
export type PropertySetStatusInput = z.infer<typeof PropertySetStatusInput>;

export const PropertySetVisibilityInput = z
  .object({
    property_id: Uuid,
    visibility: Visibility,
  })
  .strict();
export type PropertySetVisibilityInput = z.infer<typeof PropertySetVisibilityInput>;

export const PropertyTrashInput = z
  .object({
    property_id: Uuid,
    reason: TrashReason,
  })
  .strict();
export type PropertyTrashInput = z.infer<typeof PropertyTrashInput>;

export const PropertyRestoreInput = z
  .object({
    property_id: Uuid,
  })
  .strict();
export type PropertyRestoreInput = z.infer<typeof PropertyRestoreInput>;

// ---------- default list ----------

export const PropertyDefaultListInput = z
  .object({
    workspace_id: Uuid,
    limit: z.number().int().min(1).max(200).optional(),
    offset: z.number().int().min(0).optional(),
  })
  .strict();
export type PropertyDefaultListInput = z.infer<typeof PropertyDefaultListInput>;

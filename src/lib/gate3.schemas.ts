// Gate 3D — Zod input schemas + shared string enums.
//
// CLIENT-SAFE FILE. Contains only Zod schemas and string literal enums.
// Does NOT import client.server, app-events.server, or any *.server.ts.
// Imported at module scope by:
//   - src/lib/contacts.functions.ts
//   - src/lib/customers.functions.ts
//   - src/lib/contacts.server.ts (server-only handler bodies)
//   - src/lib/customers.server.ts
//
// Schemas live here (not in *.server.ts) to satisfy the Gate 2B import boundary
// while still letting createServerFn's synchronous .inputValidator parse input.
// Documented as a minor v2 plan adjustment in the patch report.

import { z } from 'zod';

// ---------- shared enums (string literals, no PII) ----------

// IMPORTANT: these enums MUST match the dev-applied Postgres enums.
// Source of truth: supabase/migrations/0020_gate3_extensions_enums.sql.
// Gate 3E runtime tests verified the values below match the live DB.
export const TrashReason = z.enum([
  'user_request',
  'duplicate',
  'mistake',
  'not_relevant',
  'other',
]);
export type TrashReason = z.infer<typeof TrashReason>;

export const CustomerStatus = z.enum([
  'lead_new',
  'contacted',
  'qualified',
  'proposal',
  'negotiation',
  'won',
  'lost',
  'inactive',
]);
export type CustomerStatus = z.infer<typeof CustomerStatus>;

export const CustomerSource = z.enum([
  'unknown',
  'manual',
  'website_form',
  'referral',
  'phone_inbound',
  'walk_in',
  'import',
  'marketplace',
  'social_media',
  'partner',
]);
export type CustomerSource = z.infer<typeof CustomerSource>;

export const ContactKind = z.enum(['person', 'company']);
export type ContactKind = z.infer<typeof ContactKind>;

// ---------- mutable field allow-lists (used by server-side changed_fields filter) ----------

export const CONTACT_MUTABLE_FIELDS = [
  'kind',
  'first_name',
  'last_name',
  'company_name',
  'primary_email',
  'primary_phone_raw',
  'primary_phone_e164',
] as const;

export const CUSTOMER_MUTABLE_FIELDS = [
  'source',
  'channel',
  'account_owner_user_id',
] as const;

// ---------- contacts ----------

const phoneRaw = z.string().trim().min(1).max(64);
const emailField = z.string().trim().email().max(254);
const nameField = z.string().trim().min(1).max(100);
const companyField = z.string().trim().min(1).max(200);

export const ContactCreateInput = z
  .object({
    workspace_id: z.string().uuid(),
    kind: ContactKind.default('person'),
    first_name: nameField.optional(),
    last_name: nameField.optional(),
    company_name: companyField.optional(),
    primary_email: emailField.optional(),
    primary_phone_raw: phoneRaw.optional(),
  })
  .superRefine((v, ctx) => {
    if (v.kind === 'person' && !v.first_name && !v.last_name) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['first_name'],
        message: 'person_requires_first_or_last_name',
      });
    }
    if (v.kind === 'company' && !v.company_name) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['company_name'],
        message: 'company_requires_company_name',
      });
    }
  });
export type ContactCreateInput = z.infer<typeof ContactCreateInput>;

export const ContactUpdateInput = z.object({
  contact_id: z.string().uuid(),
  workspace_id: z.string().uuid().optional(), // advisory
  kind: ContactKind.optional(),
  first_name: nameField.nullable().optional(),
  last_name: nameField.nullable().optional(),
  company_name: companyField.nullable().optional(),
  primary_email: emailField.nullable().optional(),
  primary_phone_raw: phoneRaw.nullable().optional(),
});
export type ContactUpdateInput = z.infer<typeof ContactUpdateInput>;

export const ContactTrashInput = z.object({
  contact_id: z.string().uuid(),
  reason: TrashReason,
});
export type ContactTrashInput = z.infer<typeof ContactTrashInput>;

export const ContactRestoreInput = z.object({
  contact_id: z.string().uuid(),
});
export type ContactRestoreInput = z.infer<typeof ContactRestoreInput>;

// ---------- customers ----------

export const CustomerCreateInput = z.object({
  contact_id: z.string().uuid(),
  workspace_id: z.string().uuid().optional(), // advisory
  status: CustomerStatus.optional(),
  source: CustomerSource.optional(),
  channel: z.string().trim().min(1).max(100).optional(),
  assigned_to: z.string().uuid().optional(),
  account_owner_user_id: z.string().uuid().optional(),
});
export type CustomerCreateInput = z.infer<typeof CustomerCreateInput>;

export const CustomerUpdateInput = z.object({
  customer_id: z.string().uuid(),
  source: CustomerSource.optional(),
  channel: z.string().trim().min(1).max(100).nullable().optional(),
  account_owner_user_id: z.string().uuid().nullable().optional(),
});
export type CustomerUpdateInput = z.infer<typeof CustomerUpdateInput>;

export const CustomerChangeStatusInput = z.object({
  customer_id: z.string().uuid(),
  to_status: CustomerStatus,
});
export type CustomerChangeStatusInput = z.infer<typeof CustomerChangeStatusInput>;

export const CustomerAssignInput = z.object({
  customer_id: z.string().uuid(),
  assigned_to: z.string().uuid().nullable(),
});
export type CustomerAssignInput = z.infer<typeof CustomerAssignInput>;

export const CustomerTrashInput = z.object({
  customer_id: z.string().uuid(),
  reason: TrashReason,
});
export type CustomerTrashInput = z.infer<typeof CustomerTrashInput>;

export const CustomerRestoreInput = z.object({
  customer_id: z.string().uuid(),
});
export type CustomerRestoreInput = z.infer<typeof CustomerRestoreInput>;

// Gate 3D — metadata sanitization unit tests.
// Verifies:
//   - changed_fields is field-names-only (never values, never unknown columns)
//   - customer.assigned metadata is boolean-only (no UUIDs / names / emails)
//   - dropped fields emit a logGate3Warn line that contains no PII
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { sanitizeContactMetadata } from '../contacts.server';
import { sanitizeCustomerMetadata } from '../customers.server';

const ctx = { userId: '00000000-0000-0000-0000-000000000001' };

let warnSpy: ReturnType<typeof vi.spyOn>;
let errorSpy: ReturnType<typeof vi.spyOn>;

beforeEach(() => {
  warnSpy = vi.spyOn(console, 'warn').mockImplementation(() => {});
  errorSpy = vi.spyOn(console, 'error').mockImplementation(() => {});
});
afterEach(() => {
  warnSpy.mockRestore();
  errorSpy.mockRestore();
});

describe('changed_fields = field names only', () => {
  it('keeps only allow-listed contact column names; drops stray value keys', () => {
    const out = sanitizeContactMetadata(
      'contact.updated',
      {
        changed_fields: ['primary_email', 'primary_phone_raw'],
        primary_email: 'leak@example.com',
        first_name: 'Leak',
      },
      ctx,
    );
    expect(out).toEqual({ changed_fields: ['primary_email', 'primary_phone_raw'] });
    expect(out).not.toHaveProperty('primary_email');
    expect(out).not.toHaveProperty('first_name');
  });

  it('drops non-string / non-column entries and warns with a count only', () => {
    const out = sanitizeContactMetadata(
      'contact.updated',
      { changed_fields: ['primary_email', 'DROP TABLE', 'not_a_column', 42, null] },
      ctx,
    );
    expect(out).toEqual({ changed_fields: ['primary_email'] });
    expect(warnSpy).toHaveBeenCalledOnce();
    const line = warnSpy.mock.calls[0][0] as string;
    expect(line).toContain('dropped_changed_fields=4');
    expect(line).not.toContain('DROP TABLE');
    expect(line).not.toContain('not_a_column');
  });

  it('customer.updated allow-list keeps only mutable customer fields', () => {
    const out = sanitizeCustomerMetadata(
      'customer.updated',
      { changed_fields: ['source', 'channel', 'workspace_id', 'status', 'assigned_to'] },
      ctx,
    );
    // Only 'source' and 'channel' are mutable via customer.update RPC.
    expect(out).toEqual({ changed_fields: ['source', 'channel', 'account_owner_user_id'].filter((k) => ['source', 'channel'].includes(k)) });
    // Stricter shape check:
    expect(out.changed_fields).toEqual(['source', 'channel']);
  });
});

describe('customer.assigned metadata is UUID-free / PII-free', () => {
  it('keeps only assigned_to_present boolean; drops UUID/name/email/display_name keys', () => {
    const out = sanitizeCustomerMetadata(
      'customer.assigned',
      {
        assigned_to_present: true,
        assigned_to: '11111111-1111-1111-1111-111111111111',
        previous_assigned_to: '22222222-2222-2222-2222-222222222222',
        assigned_to_name: 'John Doe',
        assigned_to_email: 'john@example.com',
        display_name: 'JD',
      },
      ctx,
    );
    expect(out).toEqual({ assigned_to_present: true });
    expect(out).not.toHaveProperty('assigned_to');
    expect(out).not.toHaveProperty('assigned_to_name');
    expect(out).not.toHaveProperty('assigned_to_email');
    expect(out).not.toHaveProperty('display_name');
  });

  it('rejects non-boolean assigned_to_present', () => {
    const out = sanitizeCustomerMetadata(
      'customer.assigned',
      { assigned_to_present: 'true' },
      ctx,
    );
    expect(out).toEqual({});
  });
});

describe('customer.status_changed = enum tokens only', () => {
  it('keeps allow-listed status tokens', () => {
    const out = sanitizeCustomerMetadata(
      'customer.status_changed',
      { from: 'lead_new', to: 'won', actor_name: 'John' },
      ctx,
    );
    expect(out).toEqual({ from: 'lead_new', to: 'won' });
  });
  it('drops unknown status tokens', () => {
    const out = sanitizeCustomerMetadata(
      'customer.status_changed',
      { from: 'bogus', to: 'also_bogus' },
      ctx,
    );
    expect(out).toEqual({});
  });
});

describe('trashed reason is enum-token only', () => {
  it('contact.trashed keeps the reason', () => {
    const out = sanitizeContactMetadata('contact.trashed', { reason: 'duplicate' }, ctx);
    expect(out).toEqual({ reason: 'duplicate' });
  });
  it('drops free-form / long values', () => {
    const out = sanitizeContactMetadata(
      'contact.trashed',
      { reason: 'merged with john.doe@example.com' },
      ctx,
    );
    expect(out).toEqual({});
  });
});

describe('warn/error lines never include raw PII tokens', () => {
  it('dropped_changed_fields warn does not contain email/phone/name', () => {
    sanitizeContactMetadata(
      'contact.updated',
      {
        changed_fields: ['first_name', 'phone+90 555 secret', 'unknown_col'],
      },
      ctx,
    );
    const lines = warnSpy.mock.calls.map((c: unknown[]) => String(c[0])).join('\n');
    expect(lines).not.toContain('phone+90');
    expect(lines).not.toContain('secret');
    expect(lines).not.toContain('@example.com');
  });
});

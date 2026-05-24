// Gate 4B — metadata sanitizer unit tests.
import { describe, it, expect } from 'vitest';
import { sanitizeGate4bMetadata } from '../properties.server';

const ctx = { userId: '00000000-0000-0000-0000-000000000001' };

describe('sanitizeGate4bMetadata', () => {
  it('created: drops everything', () => {
    expect(
      sanitizeGate4bMetadata('property.created', { foo: 'bar', no_op: true, price: 9 }, ctx),
    ).toEqual({});
  });

  it('updated: keeps only allow-listed property field names', () => {
    expect(
      sanitizeGate4bMetadata(
        'property.updated',
        {
          changed_fields: ['title', 'price', 'address_text', 'ssn', 'DROP TABLE', 'op_type'],
        },
        ctx,
      ),
    ).toEqual({ changed_fields: ['title', 'price', 'address_text', 'op_type'] });
  });

  it('updated: missing array becomes empty []', () => {
    expect(sanitizeGate4bMetadata('property.updated', {}, ctx)).toEqual({
      changed_fields: [],
    });
  });

  it('visibility_changed: only enum values pass', () => {
    expect(
      sanitizeGate4bMetadata(
        'property.visibility_changed',
        { from: 'private', to: 'public', extra: 1 },
        ctx,
      ),
    ).toEqual({ from: 'private' });
  });

  it('status_changed: rejects slug_redacted sentinel and unknown slugs', () => {
    expect(
      sanitizeGate4bMetadata(
        'property.status_changed',
        { from_slug: 'active', to_slug: { slug_redacted: true }, no_op: true },
        ctx,
      ),
    ).toEqual({ from_slug: 'active' });
  });

  it('status_changed: keeps approved slugs only', () => {
    expect(
      sanitizeGate4bMetadata(
        'property.status_changed',
        { from_slug: 'active', to_slug: 'sold' },
        ctx,
      ),
    ).toEqual({ from_slug: 'active', to_slug: 'sold' });
  });

  it('trashed: keeps only known trash_reason', () => {
    expect(sanitizeGate4bMetadata('property.trashed', { reason: 'duplicate' }, ctx)).toEqual({
      reason: 'duplicate',
    });
    expect(sanitizeGate4bMetadata('property.trashed', { reason: 'whatever' }, ctx)).toEqual({});
  });

  it('restored: drops everything', () => {
    expect(
      sanitizeGate4bMetadata('property.restored', { foo: 'bar', reason: 'duplicate' }, ctx),
    ).toEqual({});
  });

  it('never persists no_op, slug_redacted, or PII keys regardless of event', () => {
    const events = [
      'property.created',
      'property.updated',
      'property.status_changed',
      'property.visibility_changed',
      'property.trashed',
      'property.restored',
    ] as const;
    const pii = {
      no_op: true,
      slug_redacted: true,
      price: 1000,
      address_text: '10 Downing',
      area_id: '00000000-0000-0000-0000-000000000002',
      owner_contact_id: '00000000-0000-0000-0000-000000000003',
      title: 'Leak Manor',
    };
    for (const e of events) {
      const out = sanitizeGate4bMetadata(e, pii, ctx);
      for (const k of Object.keys(pii)) {
        expect(out[k]).toBeUndefined();
      }
    }
  });
});

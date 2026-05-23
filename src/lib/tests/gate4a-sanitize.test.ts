// Gate 4A — metadata sanitizer unit tests.
// Verifies the per-event allow-list, sentinel rejection, and value-shape rules.
import { describe, it, expect } from 'vitest';
import { sanitizeGate4aMetadata } from '../customer-requests.server';

const ctx = { userId: '00000000-0000-0000-0000-000000000001' };

describe('sanitizeGate4aMetadata', () => {
  it('created: drops everything', () => {
    expect(
      sanitizeGate4aMetadata('customer_request.created', { foo: 'bar', no_op: true }, ctx),
    ).toEqual({});
  });

  it('updated: keeps only allow-listed column names', () => {
    expect(
      sanitizeGate4aMetadata(
        'customer_request.updated',
        { changed_fields: ['op_type', 'budget_min', 'ssn', 'DROP TABLE'] },
        ctx,
      ),
    ).toEqual({ changed_fields: ['op_type', 'budget_min'] });
  });

  it('updated: missing array becomes empty []', () => {
    expect(sanitizeGate4aMetadata('customer_request.updated', {}, ctx)).toEqual({
      changed_fields: [],
    });
  });

  it('visibility_changed: only enum values pass', () => {
    expect(
      sanitizeGate4aMetadata(
        'customer_request.visibility_changed',
        { from: 'private', to: 'public', extra: 1 },
        ctx,
      ),
    ).toEqual({ from: 'private' });
  });

  it('status_changed: rejects slug_redacted sentinel and unknown slugs', () => {
    expect(
      sanitizeGate4aMetadata(
        'customer_request.status_changed',
        {
          from_slug: 'open',
          to_slug: { slug_redacted: true },
          no_op: true,
        },
        ctx,
      ),
    ).toEqual({ from_slug: 'open' });
  });

  it('status_changed: keeps approved slugs only', () => {
    expect(
      sanitizeGate4aMetadata(
        'customer_request.status_changed',
        { from_slug: 'paused', to_slug: 'fulfilled' },
        ctx,
      ),
    ).toEqual({ from_slug: 'paused', to_slug: 'fulfilled' });
  });

  it('trashed: keeps only known trash_reason', () => {
    expect(
      sanitizeGate4aMetadata('customer_request.trashed', { reason: 'duplicate' }, ctx),
    ).toEqual({ reason: 'duplicate' });
    expect(
      sanitizeGate4aMetadata('customer_request.trashed', { reason: 'whatever' }, ctx),
    ).toEqual({});
  });

  it('areas_set: keeps non-negative integer counts only', () => {
    expect(
      sanitizeGate4aMetadata(
        'customer_request.areas_set',
        { preferred_count: 3, excluded_count: -1, area_id: 'leak' },
        ctx,
      ),
    ).toEqual({ preferred_count: 3 });
  });

  it('features_set: rejects floats and PII keys', () => {
    expect(
      sanitizeGate4aMetadata(
        'customer_request.features_set',
        { required_count: 2.5, excluded_count: 0, feature_slug: 'leak' },
        ctx,
      ),
    ).toEqual({ excluded_count: 0 });
  });

  it('vocab_set: enforces table-suffix category set', () => {
    expect(
      sanitizeGate4aMetadata(
        'customer_request.vocab_set',
        { category: 'purposes', count: 4, term_id: 'leak' },
        ctx,
      ),
    ).toEqual({ category: 'purposes', count: 4 });
    expect(
      sanitizeGate4aMetadata(
        'customer_request.vocab_set',
        { category: 'purpose', count: 4 }, // singular = wrong, must drop
        ctx,
      ),
    ).toEqual({ count: 4 });
  });

  it('never persists no_op or slug_redacted regardless of event', () => {
    const events = [
      'customer_request.created',
      'customer_request.updated',
      'customer_request.visibility_changed',
      'customer_request.status_changed',
      'customer_request.trashed',
      'customer_request.restored',
      'customer_request.areas_set',
      'customer_request.features_set',
      'customer_request.vocab_set',
    ] as const;
    for (const e of events) {
      const out = sanitizeGate4aMetadata(e, { no_op: true, slug_redacted: true }, ctx);
      expect(out.no_op).toBeUndefined();
      expect(out.slug_redacted).toBeUndefined();
    }
  });
});

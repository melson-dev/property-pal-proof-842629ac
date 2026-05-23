// Gate 4A — schema spoof-field rejection tests.
import { describe, it, expect } from 'vitest';
import {
  CustomerRequestCreateInput,
  CustomerRequestUpdateInput,
  CustomerRequestSetStatusInput,
  CustomerRequestTrashInput,
  CustomerRequestDefaultListInput,
} from '../customer-requests.schemas';

const UUID = '00000000-0000-0000-0000-000000000001';

describe('Gate 4A schemas — strict mode rejects spoof actor fields', () => {
  const SPOOF_KEYS = ['_actor_user_id', 'actor_user_id', 'userId', 'owner_user_id', 'created_by'];

  for (const key of SPOOF_KEYS) {
    it(`Create rejects ${key}`, () => {
      const r = CustomerRequestCreateInput.safeParse({
        customer_id: UUID,
        op_type: 'sale',
        currency_code: 'TRY',
        [key]: UUID,
      });
      expect(r.success).toBe(false);
    });
    it(`Update rejects ${key}`, () => {
      const r = CustomerRequestUpdateInput.safeParse({ request_id: UUID, [key]: UUID });
      expect(r.success).toBe(false);
    });
  }

  it('Create: range validators fire', () => {
    const r = CustomerRequestCreateInput.safeParse({
      customer_id: UUID,
      op_type: 'sale',
      currency_code: 'TRY',
      budget_min: 100,
      budget_max: 50,
    });
    expect(r.success).toBe(false);
  });

  it('SetStatus: only approved slugs accepted', () => {
    expect(CustomerRequestSetStatusInput.safeParse({ request_id: UUID, status_slug: 'open' }).success).toBe(true);
    expect(CustomerRequestSetStatusInput.safeParse({ request_id: UUID, status_slug: 'archived' }).success).toBe(false);
  });

  it('Trash: only enum reasons accepted', () => {
    expect(CustomerRequestTrashInput.safeParse({ request_id: UUID, reason: 'duplicate' }).success).toBe(true);
    expect(CustomerRequestTrashInput.safeParse({ request_id: UUID, reason: 'whatever' }).success).toBe(false);
  });

  it('DefaultList: enforces bounds on limit/offset', () => {
    expect(CustomerRequestDefaultListInput.safeParse({ workspace_id: UUID, limit: 500 }).success).toBe(false);
    expect(CustomerRequestDefaultListInput.safeParse({ workspace_id: UUID, offset: -1 }).success).toBe(false);
    expect(CustomerRequestDefaultListInput.safeParse({ workspace_id: UUID }).success).toBe(true);
  });
});

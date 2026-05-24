// Gate 4B — schema spoof-field rejection tests.
import { describe, it, expect } from 'vitest';
import {
  PropertyCreateInput,
  PropertyUpdateInput,
  PropertySetStatusInput,
  PropertySetVisibilityInput,
  PropertyTrashInput,
  PropertyDefaultListInput,
} from '../properties.schemas';

const UUID = '00000000-0000-0000-0000-000000000001';

describe('Gate 4B schemas — strict mode rejects spoof actor fields', () => {
  const SPOOF_KEYS = ['_actor_user_id', 'actor_user_id', 'userId', 'owner_user_id', 'created_by'];

  const baseCreate = {
    workspace_id: UUID,
    title: 'Sunny flat',
    op_type: 'sale',
  } as const;

  for (const key of SPOOF_KEYS) {
    it(`Create rejects ${key}`, () => {
      const r = PropertyCreateInput.safeParse({ ...baseCreate, [key]: UUID });
      expect(r.success).toBe(false);
    });
    it(`Update rejects ${key}`, () => {
      const r = PropertyUpdateInput.safeParse({ property_id: UUID, [key]: UUID });
      expect(r.success).toBe(false);
    });
  }

  it('Create: accepts minimum valid payload', () => {
    expect(PropertyCreateInput.safeParse(baseCreate).success).toBe(true);
  });

  it('Create: rejects empty/whitespace title', () => {
    expect(PropertyCreateInput.safeParse({ ...baseCreate, title: '   ' }).success).toBe(false);
  });

  it('Create: dimension cross-checks fire', () => {
    expect(
      PropertyCreateInput.safeParse({ ...baseCreate, net_sqm: 200, gross_sqm: 100 }).success,
    ).toBe(false);
    expect(
      PropertyCreateInput.safeParse({ ...baseCreate, floor: 5, total_floors: 3 }).success,
    ).toBe(false);
  });

  it('Update: dimension cross-checks fire', () => {
    expect(
      PropertyUpdateInput.safeParse({
        property_id: UUID,
        net_sqm: 200,
        gross_sqm: 100,
      }).success,
    ).toBe(false);
  });

  it('SetStatus: only approved slugs accepted', () => {
    expect(
      PropertySetStatusInput.safeParse({ property_id: UUID, status_slug: 'active' }).success,
    ).toBe(true);
    expect(
      PropertySetStatusInput.safeParse({ property_id: UUID, status_slug: 'fulfilled' }).success,
    ).toBe(false);
  });

  it('SetVisibility: only enum values accepted', () => {
    expect(
      PropertySetVisibilityInput.safeParse({ property_id: UUID, visibility: 'private' }).success,
    ).toBe(true);
    expect(
      PropertySetVisibilityInput.safeParse({ property_id: UUID, visibility: 'public' }).success,
    ).toBe(false);
  });

  it('Trash: only enum reasons accepted', () => {
    expect(
      PropertyTrashInput.safeParse({ property_id: UUID, reason: 'duplicate' }).success,
    ).toBe(true);
    expect(
      PropertyTrashInput.safeParse({ property_id: UUID, reason: 'whatever' }).success,
    ).toBe(false);
  });

  it('DefaultList: enforces bounds on limit/offset', () => {
    expect(
      PropertyDefaultListInput.safeParse({ workspace_id: UUID, limit: 500 }).success,
    ).toBe(false);
    expect(
      PropertyDefaultListInput.safeParse({ workspace_id: UUID, offset: -1 }).success,
    ).toBe(false);
    expect(PropertyDefaultListInput.safeParse({ workspace_id: UUID }).success).toBe(true);
  });

  it('Update: clear_fields restricted to mutable field allow-list', () => {
    expect(
      PropertyUpdateInput.safeParse({
        property_id: UUID,
        clear_fields: ['price', 'address_text'],
      }).success,
    ).toBe(true);
    expect(
      PropertyUpdateInput.safeParse({
        property_id: UUID,
        clear_fields: ['workspace_id'],
      }).success,
    ).toBe(false);
  });
});

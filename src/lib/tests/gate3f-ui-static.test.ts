// Gate 3F — UI static / AST guardrails.
// Enforces:
//   1. No direct DML (.insert/.update/.delete/.upsert) on contacts/customers in UI files.
//   2. UI never constructs `changed_fields`.
//   3. UI never writes to app_events.
//   4. UI never sets display_name in a payload.
//   5. UI never references contacts.notes.
//   6. Every UI mutation site imports from @/lib/contacts.functions or
//      @/lib/customers.functions (not the *.server modules).
//   7. UI files never import any *.server module.
//   8. Trash dialog requires a non-empty reason before invoking the server fn.

import { describe, it, expect } from 'vitest';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';

const ROOT = path.resolve('src');
const CRM_DIR = path.join(ROOT, 'components/crm');
const ROUTE_DIR = path.join(ROOT, 'routes');

function walk(dir: string): string[] {
  const out: string[] = [];
  for (const entry of readdirSync(dir)) {
    const full = path.join(dir, entry);
    const s = statSync(full);
    if (s.isDirectory()) out.push(...walk(full));
    else if (/\.(t|j)sx?$/.test(entry)) out.push(full);
  }
  return out;
}

const CRM_FILES = walk(CRM_DIR);
const ROUTE_FILES = walk(ROUTE_DIR).filter(
  (f) => /_authenticated\.(contacts|customers)/.test(path.basename(f)),
);
const UI_FILES = [...CRM_FILES, ...ROUTE_FILES];

function read(f: string): string {
  return readFileSync(f, 'utf8');
}
function strip(src: string): string {
  return src
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/^\s*\/\/.*$/gm, '')
    .replace(/(['"`])(?:\\.|(?!\1).)*\1/g, '""');
}

describe('Gate 3F — UI files exist', () => {
  it('has CRM components', () => expect(CRM_FILES.length).toBeGreaterThan(0));
  it('has authenticated routes', () => expect(ROUTE_FILES.length).toBeGreaterThan(0));
});

describe('Gate 3F — no direct DML on contacts/customers in UI', () => {
  const forbidden = /\.from\(\s*['"](contacts|customers)['"]\s*\)\s*\.(insert|update|delete|upsert)\s*\(/;
  for (const f of UI_FILES) {
    it(`${path.relative(ROOT, f)}: no DML`, () => {
      expect(read(f)).not.toMatch(forbidden);
    });
  }
});

describe('Gate 3F — UI never constructs changed_fields', () => {
  for (const f of UI_FILES) {
    it(`${path.relative(ROOT, f)}: no changed_fields literal`, () => {
      expect(strip(read(f))).not.toMatch(/\bchanged_fields\b/);
    });
  }
});

describe('Gate 3F — UI never writes app_events', () => {
  for (const f of UI_FILES) {
    it(`${path.relative(ROOT, f)}: no app_events write`, () => {
      const src = read(f);
      expect(src).not.toMatch(/\.from\(\s*['"]app_events['"]\s*\)\s*\.(insert|update|delete|upsert)\s*\(/);
    });
  }
});

describe('Gate 3F — UI never sets display_name in mutation payload', () => {
  for (const f of UI_FILES) {
    it(`${path.relative(ROOT, f)}: no display_name value assignment`, () => {
      // Forbid object-literal assignments like `display_name: someExpr` where the
      // value is NOT a TypeScript primitive type (string/null/undefined/etc).
      // This still allows TS type declarations like `display_name: string`.
      const s = strip(read(f));
      const bad = s.match(
        /[{,]\s*display_name\s*\??\s*:\s*(?!(?:string|number|boolean|null|undefined|unknown|any|React)\b)[A-Za-z_$][^,}\n;]*/g,
      );
      expect(bad ?? []).toEqual([]);
    });
  }
});


describe('Gate 3F — UI never references contacts.notes', () => {
  for (const f of UI_FILES) {
    it(`${path.relative(ROOT, f)}: no contacts.notes`, () => {
      expect(strip(read(f))).not.toMatch(/contacts\.notes|['"]notes['"]/);
    });
  }
});

describe('Gate 3F — UI imports go through *.functions, never *.server', () => {
  for (const f of UI_FILES) {
    it(`${path.relative(ROOT, f)}: no *.server import`, () => {
      const importLines = read(f)
        .split('\n')
        .filter((l) => /^\s*import\s/.test(l));
      for (const l of importLines) {
        expect(l, l).not.toMatch(/['"][^'"]*\.server['"]/);
        expect(l, l).not.toMatch(/contacts\.server|customers\.server/);
      }
    });
  }

  it('mutation sites import from contacts.functions / customers.functions', () => {
    const importers = UI_FILES.filter((f) =>
      /useServerFn|useMutation/.test(read(f)),
    );
    expect(importers.length).toBeGreaterThan(0);
    for (const f of importers) {
      const src = read(f);
      const usesContactFn = /from\s+['"]@\/lib\/contacts\.functions['"]/.test(src);
      const usesCustomerFn = /from\s+['"]@\/lib\/customers\.functions['"]/.test(src);
      expect(
        usesContactFn || usesCustomerFn,
        `${path.relative(ROOT, f)} should import a *.functions module`,
      ).toBe(true);
    }
  });
});

describe('Gate 3F — trash dialog requires non-empty reason before calling server fn', () => {
  const trashFile = path.join(CRM_DIR, 'TrashDialogs.tsx');
  it('TrashConfirmDialog gates submit on reason', () => {
    const src = read(trashFile);
    // Confirm button must be disabled when reason is empty AND must guard onClick with reason.
    expect(src).toMatch(/disabled=\{[^}]*!reason[^}]*\}/);
    expect(src).toMatch(/onClick=\{\(\)\s*=>\s*reason\s*&&\s*onConfirm\(reason\)\}/);
  });
});

describe('Gate 3F — error mapping never displays raw codes/errors', () => {
  const errFile = path.join(ROOT, 'lib/gate3-ui-errors.ts');
  const src = read(errFile);
  it('falls back to INTERNAL for unknown codes', () => {
    expect(src).toMatch(/INTERNAL/);
    expect(src).toMatch(/KNOWN_CODES/);
  });
  it('ErrorToast helper does not stringify error objects', () => {
    const toastFile = path.join(CRM_DIR, 'ErrorToast.tsx');
    const ts = strip(read(toastFile));
    expect(ts).not.toMatch(/JSON\.stringify/);
    expect(ts).not.toMatch(/error\.message/);
    expect(ts).not.toMatch(/\berror\.stack\b/);
  });
});

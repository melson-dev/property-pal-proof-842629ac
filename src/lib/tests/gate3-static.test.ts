// Gate 3D — static / AST guardrail tests.
// Enforces the import-boundary, single-RPC, no-direct-DML, and no-raw-console rules.
import { describe, it, expect } from 'vitest';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const SRC = path.resolve('src/lib');

function read(rel: string): string {
  return readFileSync(path.join(SRC, rel), 'utf8');
}
function stripComments(text: string): string {
  return text
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/^\s*\/\/.*$/gm, '')
    .replace(/(['"])(?:\\.|(?!\1).)*\1/g, '""'); // strip strings to avoid matching doc tokens
}

const FN_FILES = ['contacts.functions.ts', 'customers.functions.ts'];
const SERVER_FILES = ['contacts.server.ts', 'customers.server.ts'];
const ALL = [...FN_FILES, ...SERVER_FILES, 'gate3-errors.server.ts', 'gate3-log.server.ts'];

describe('Gate 3D — *.functions.ts import boundary', () => {
  for (const f of FN_FILES) {
    it(`${f}: no module-scope import of client.server or *.server`, () => {
      const src = stripComments(read(f));
      const firstDecl = src.search(/\n(export\s+(const|function|async\s+function)|async\s+function|function)\s/);
      const head = firstDecl > 0 ? src.slice(0, firstDecl) : src;
      expect(head).not.toMatch(/from\s+""/); // strings stripped; this matches "import X from <stripped>"
      // Re-check on un-stripped source to assert no .server import path:
      const raw = read(f);
      const importLines = raw.split('\n').filter((l) => /^\s*import\s/.test(l));
      for (const l of importLines) {
        expect(l, l).not.toMatch(/['"][^'"]*\.server['"]/);
        expect(l, l).not.toMatch(/@\/integrations\/supabase\/client\.server/);
      }
    });

    it(`${f}: no \`export * from\` and no re-export from *.server`, () => {
      const src = read(f);
      expect(src).not.toMatch(/export\s+\*\s+from/);
      expect(src).not.toMatch(/export\s+\{[^}]+\}\s+from\s+['"][^'"]*\.server['"]/);
    });

    it(`${f}: server-only handler import is dynamic and inside handler body`, () => {
      const src = read(f);
      const matches = [...src.matchAll(/import\(['"]\.\/(contacts|customers)\.server['"]\)/g)];
      expect(matches.length).toBeGreaterThan(0);
      const handlerIdx = src.indexOf('.handler(');
      for (const m of matches) {
        expect(m.index!).toBeGreaterThan(handlerIdx);
      }
    });
  }
});

describe('Gate 3D — no direct DML to contacts/customers', () => {
  for (const f of ALL) {
    it(`${f}: no .from('contacts'|'customers').<insert|update|delete|upsert>(`, () => {
      const src = stripComments(read(f));
      // We strip strings; re-scan raw for the literal pattern.
      const raw = read(f);
      const forbidden = /\.from\(\s*['"](contacts|customers)['"]\s*\)\s*\.(insert|update|delete|upsert)\s*\(/;
      expect(raw).not.toMatch(forbidden);
    });
  }
});

describe('Gate 3D — no auth.uid() / current_user_* in server code', () => {
  for (const f of [...SERVER_FILES, ...FN_FILES]) {
    it(`${f}: forbidden DB-side authz calls`, () => {
      const raw = read(f);
      expect(raw).not.toMatch(/\bauth\.uid\s*\(/);
      expect(raw).not.toMatch(/current_user_(is|has)_\w+\s*\(/);
    });
  }
});

describe('Gate 3D — exactly one server_gate3_ RPC call per handler', () => {
  for (const f of SERVER_FILES) {
    const src = read(f);
    // Each exported handler must contain exactly one 'server_gate3_<name>' literal.
    const handlerRe = /export\s+async\s+function\s+(handle\w+)\s*\([^)]*\)[^{]*\{([\s\S]*?)\n\}/g;
    const handlers = [...src.matchAll(handlerRe)];
    expect(handlers.length).toBeGreaterThan(0);
    for (const h of handlers) {
      it(`${f}::${h[1]} references exactly one server_gate3_ RPC name`, () => {
        const body = h[2];
        const calls = [...body.matchAll(/'server_gate3_[a-z_]+'/g)];
        expect(calls.length, `expected 1, got ${calls.length}`).toBe(1);
      });
    }
  }
});

describe('Gate 3D — only logGate3Error / logGate3Warn are used for logging', () => {
  for (const f of [...FN_FILES, ...SERVER_FILES, 'gate3-errors.server.ts']) {
    it(`${f}: no raw console.* calls (gate3-log.server.ts is the only allowed surface)`, () => {
      const src = stripComments(read(f));
      const matches = [...src.matchAll(/console\.(log|error|warn|info|debug)\s*\(/g)];
      expect(matches, `found ${matches.length} raw console calls`).toEqual([]);
    });
  }
});

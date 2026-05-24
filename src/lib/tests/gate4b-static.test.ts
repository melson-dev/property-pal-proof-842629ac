// Gate 4B — static / AST guardrail tests.
// Enforces import-boundary, single-RPC, no-direct-DML, no-raw-console,
// strict schemas (no actor spoof field), and `context.userId` actor source.
import { describe, it, expect } from 'vitest';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const SRC = path.resolve('src/lib');
const read = (rel: string) => readFileSync(path.join(SRC, rel), 'utf8');
const stripComments = (text: string) =>
  text
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/^\s*\/\/.*$/gm, '')
    .replace(/(['"])(?:\\.|(?!\1).)*\1/g, '""');

const FN_FILE = 'properties.functions.ts';
const SERVER_FILE = 'properties.server.ts';
const SCHEMA_FILE = 'properties.schemas.ts';
const ALL = [
  FN_FILE,
  SERVER_FILE,
  SCHEMA_FILE,
  'gate4b-errors.server.ts',
  'gate4b-log.server.ts',
  'gate4b-ui-errors.ts',
];

describe('Gate 4B — *.functions.ts import boundary', () => {
  it(`${FN_FILE}: no module-scope import of client.server or *.server`, () => {
    const importLines = read(FN_FILE)
      .split('\n')
      .filter((l) => /^\s*import\s/.test(l));
    for (const l of importLines) {
      expect(l, l).not.toMatch(/['"][^'"]*\.server['"]/);
      expect(l, l).not.toMatch(/@\/integrations\/supabase\/client\.server/);
    }
  });

  it(`${FN_FILE}: no \`export * from\` and no re-export from *.server`, () => {
    const src = stripComments(read(FN_FILE));
    expect(src).not.toMatch(/export\s+\*\s+from/);
    expect(src).not.toMatch(/export\s+\{[^}]+\}\s+from\s+['"][^'"]*\.server['"]/);
  });

  it(`${FN_FILE}: server-only handler import is dynamic and inside handler body`, () => {
    const src = read(FN_FILE);
    const matches = [...src.matchAll(/import\(['"]\.\/properties\.server['"]\)/g)];
    expect(matches.length).toBeGreaterThan(0);
    const firstHandler = src.indexOf('.handler(');
    for (const m of matches) expect(m.index!).toBeGreaterThan(firstHandler);
  });
});

describe('Gate 4B — no direct DML to properties*', () => {
  for (const f of ALL) {
    it(`${f}: no .from('properties').<dml>(`, () => {
      const raw = read(f);
      expect(raw).not.toMatch(
        /\.from\(\s*['"]propert(y|ies)[a-z_]*['"]\s*\)\s*\.(insert|update|delete|upsert)\s*\(/,
      );
    });
  }
});

describe('Gate 4B — no auth.uid() / current_user_* references', () => {
  for (const f of [FN_FILE, SERVER_FILE]) {
    it(`${f}: forbidden DB-side authz calls`, () => {
      const raw = read(f);
      expect(raw).not.toMatch(/\bauth\.uid\s*\(/);
      expect(raw).not.toMatch(/current_user_(is|has)_\w+\s*\(/);
    });
  }
});

describe('Gate 4B — exactly one server_gate4b_ RPC per exported handler', () => {
  const src = read(SERVER_FILE);
  const handlerRe =
    /export\s+async\s+function\s+(handle\w+)\s*\([^)]*\)[^{]*\{([\s\S]*?)\n\}/g;
  const handlers = [...src.matchAll(handlerRe)];
  it('finds public handlers', () => {
    expect(handlers.length).toBeGreaterThanOrEqual(7);
  });
  for (const h of handlers) {
    it(`${SERVER_FILE}::${h[1]} references exactly one server_gate4b_ RPC name`, () => {
      const calls = [...h[2].matchAll(/'server_gate4b_[a-z_]+'/g)];
      expect(calls.length, `expected 1 in ${h[1]}, got ${calls.length}`).toBe(1);
    });
  }
});

describe('Gate 4B — no raw console.* in server-fn code', () => {
  for (const f of [FN_FILE, SERVER_FILE, 'gate4b-errors.server.ts']) {
    it(`${f}: no raw console.* calls`, () => {
      const matches = [
        ...stripComments(read(f)).matchAll(/console\.(log|error|warn|info|debug)\s*\(/g),
      ];
      expect(matches, `found ${matches.length} raw console calls`).toEqual([]);
    });
  }
});

describe('Gate 4B — no actor/user spoof field in Zod schemas', () => {
  const raw = read(SCHEMA_FILE);
  const FORBIDDEN = ['_actor_user_id', 'actor_user_id', 'userId', 'owner_user_id', 'created_by'];
  for (const key of FORBIDDEN) {
    it(`schema must not declare \`${key}\``, () => {
      expect(raw, key).not.toMatch(new RegExp(`\\b${key}\\b\\s*:`));
    });
  }
  it('all schemas use .strict() so unknown fields are rejected', () => {
    const exportCount = (raw.match(/export\s+const\s+Property\w+Input\s*=/g) ?? []).length;
    const strictCount = (raw.match(/\.strict\(\)/g) ?? []).length;
    expect(strictCount).toBeGreaterThanOrEqual(exportCount);
  });
});

describe('Gate 4B — actor source is context.userId only', () => {
  const raw = read(FN_FILE);
  it('every handler references context.userId', () => {
    const handlerBodies = [
      ...raw.matchAll(/\.handler\(async\s*\(\{[^}]*\}\)\s*=>\s*\{([\s\S]*?)\n\s*\}\);/g),
    ];
    expect(handlerBodies.length).toBeGreaterThanOrEqual(7);
    for (const h of handlerBodies) expect(h[1]).toMatch(/context\.userId/);
  });
  it('no handler reads data._actor_user_id / data.actor_user_id / data.userId', () => {
    expect(raw).not.toMatch(/data\.(_?actor_user_id|userId)\b/);
  });
});

describe('Gate 4B — list endpoint emits no event', () => {
  const raw = read(SERVER_FILE);
  it('handleListDefaultProperties does not call recordSafe / recordEventBestEffort', () => {
    const m = raw.match(/handleListDefaultProperties[\s\S]*?\n\}/);
    expect(m).toBeTruthy();
    const body = m![0];
    expect(body).not.toMatch(/recordSafe\s*\(/);
    expect(body).not.toMatch(/recordEventBestEffort\s*\(/);
  });
});

describe('Gate 4B — app-events.server lists property.* events + allow-lists', () => {
  const raw = readFileSync(path.join(SRC, 'app-events.server.ts'), 'utf8');
  const REQUIRED = [
    'property.created',
    'property.updated',
    'property.status_changed',
    'property.visibility_changed',
    'property.trashed',
    'property.restored',
  ];
  for (const e of REQUIRED) {
    it(`EventType union and METADATA_ALLOWLIST include "${e}"`, () => {
      expect(raw).toMatch(new RegExp(`['"]${e.replace('.', '\\.')}['"]`));
    });
  }
});

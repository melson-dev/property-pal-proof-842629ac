// Gate 2B — import-boundary static checks.
// Verifies storage.functions.ts cannot reach service-role code at module scope,
// does not re-export server symbols, and does not use `export * from`.
import { describe, it, expect } from 'vitest';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import path from 'node:path';

const FN_FILE = path.resolve('src/lib/storage.functions.ts');
const SRC_ROOT = path.resolve('src');

function read(file: string): string {
  return readFileSync(file, 'utf8');
}

// Strip comments so the test does not match the doc/comment strings inside
// the file under test ("MUST NOT use `export * from`" etc.).
function stripComments(text: string): string {
  return text
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/^\s*\/\/.*$/gm, '');
}

describe('storage.functions.ts import boundary', () => {
  const src = stripComments(read(FN_FILE));

  it('T2B-1: does not import @/integrations/supabase/client.server at module scope', () => {
    const moduleScope = src.split(/\n(?:export\s+const|async\s+function|function)\s/)[0];
    expect(moduleScope).not.toMatch(/from\s+['"]@\/integrations\/supabase\/client\.server['"]/);
    expect(moduleScope).not.toMatch(/from\s+['"][^'"]*\.server['"]/);
  });

  it('T2B-2: does not import any *.server.ts at module scope', () => {
    const lines = src.split('\n');
    const moduleImports = lines
      .filter((l, i) => {
        // Anything before the first export/function declaration counts as module-scope import area.
        const firstDecl = lines.findIndex((x) =>
          /^(export\s+(const|async\s+function|function)|async\s+function|function)\s/.test(x),
        );
        return i < firstDecl && /^\s*import\s/.test(l);
      });
    for (const l of moduleImports) {
      expect(l, `import "${l}" must not point at *.server`).not.toMatch(/\.server['"]/);
    }
  });

  it('T2B-3: does not re-export anything from *.server.ts', () => {
    expect(src).not.toMatch(/export\s+\{[^}]+\}\s+from\s+['"][^'"]*\.server['"]/);
    expect(src).not.toMatch(/export\s+\*\s+from\s+['"][^'"]*\.server['"]/);
  });

  it('T2B-4: does not use `export * from` at all', () => {
    expect(src).not.toMatch(/export\s+\*\s+from/);
  });

  it('T2B-5: dynamic imports of storage.server are inside handler bodies', () => {
    const matches = [...src.matchAll(/import\(['"]\.\/storage\.server['"]\)/g)];
    expect(matches.length).toBeGreaterThan(0);
    // Each dynamic import should appear after a `.handler(` token.
    const handlerIdx = src.indexOf('.handler(');
    expect(handlerIdx).toBeGreaterThan(0);
    for (const m of matches) {
      expect(m.index!).toBeGreaterThan(handlerIdx);
    }
  });
});

describe('service-role client reachability from client-graph modules', () => {
  // Walk src/components, src/hooks, src/routes (excluding /api/), and verify
  // no module statically imports client.server or any *.server.ts file.
  const forbiddenPatterns = [
    /from\s+['"]@\/integrations\/supabase\/client\.server['"]/,
    /from\s+['"][^'"]*\.server['"]/,
  ];

  function* walk(dir: string): Generator<string> {
    let entries: string[];
    try {
      entries = readdirSync(dir);
    } catch {
      return;
    }
    for (const name of entries) {
      const full = path.join(dir, name);
      const st = statSync(full);
      if (st.isDirectory()) {
        // Skip server-only branches: api routes, the lib/*.server files themselves,
        // and the integrations/supabase folder (allowed home for client.server.ts).
        if (full.includes(`${path.sep}src${path.sep}routes${path.sep}api${path.sep}`)) continue;
        if (full.endsWith(`${path.sep}integrations${path.sep}supabase`)) continue;
        yield* walk(full);
      } else if (/\.(ts|tsx)$/.test(name)) {
        // Exclude *.server.* and test files themselves.
        if (/\.server\.tsx?$/.test(name)) continue;
        if (/\.test\.tsx?$/.test(name)) continue;
        if (full.includes(`${path.sep}tests${path.sep}`)) continue;
        yield full;
      }
    }
  }

  it('T2B-6: no component/hook/loader/shared module imports client.server or *.server', () => {
    const offenders: { file: string; line: string }[] = [];
    for (const file of walk(SRC_ROOT)) {
      const text = read(file);
      const lines = text.split('\n');
      for (const l of lines) {
        if (!/^\s*import\s/.test(l)) continue;
        for (const re of forbiddenPatterns) {
          if (re.test(l)) offenders.push({ file, line: l.trim() });
        }
      }
    }
    expect(offenders, JSON.stringify(offenders, null, 2)).toEqual([]);
  });

  it('T2B-7: api/public/cron route imports storage.server only via dynamic import', () => {
    const cron = read(path.resolve('src/routes/api/public/cron/cleanup-temp-uploads.ts'));
    expect(cron).not.toMatch(/^import[^\n]+storage\.server/m);
    expect(cron).toMatch(/await\s+import\(['"]@\/lib\/storage\.server['"]\)/);
  });
});

// Gate 4B — sole logging surface for Gate 4B server functions.
//
// PII-safe by construction. Same shape and rules as gate4a-log.server.ts.

type LogErrorArgs = {
  fn: string;
  event: string;
  apiCode: string;
  gate4bCode?: string;
  correlationId?: string;
};

type LogWarnArgs = {
  fn: string;
  event: string;
  note: string;
  correlationId?: string;
};

const SAFE_TOKEN = /^[a-z0-9_.\-:=]{1,128}$/i;

function safe(value: string | undefined): string | undefined {
  if (value == null) return undefined;
  if (typeof value !== 'string') return undefined;
  return SAFE_TOKEN.test(value) ? value : undefined;
}

function format(parts: Array<[string, string | undefined]>): string {
  const out: string[] = ['gate4b'];
  for (const [k, v] of parts) {
    const s = safe(v);
    if (s !== undefined) out.push(`${k}=${s}`);
  }
  return out.join(' ');
}

export function logGate4bError(args: LogErrorArgs): void {
  // eslint-disable-next-line no-console
  console.error(
    format([
      ['fn', args.fn],
      ['event', args.event],
      ['api', args.apiCode],
      ['gate4b', args.gate4bCode],
      ['corr', args.correlationId],
    ]),
  );
}

export function logGate4bWarn(args: LogWarnArgs): void {
  // eslint-disable-next-line no-console
  console.warn(
    format([
      ['fn', args.fn],
      ['event', args.event],
      ['note', args.note],
      ['corr', args.correlationId],
    ]),
  );
}

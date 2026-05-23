// Gate 4A — sole logging surface for Gate 4A server functions.
//
// PII-safe by construction. Same shape and rules as gate3-log.server.ts.
// Accepts ONLY:
//   - fn: stable server-fn name (e.g. "customer_request.create")
//   - event: stable app_event name (e.g. "customer_request.created")
//   - apiCode: stable mapped API code (e.g. "gate4a.not_owner")
//   - gate4aCode: optional gate4a.<token> (token only — no message tail)
//   - correlationId: optional request/correlation id
//   - note: short safe token (Warn only)
//
// Never accept raw error objects, data, input, payload, detail,
// constraint, or message. Output is a single key=value line written via
// console.error / console.warn. These are the ONLY console.* calls
// allowed in Gate 4A server-fn code.

type LogErrorArgs = {
  fn: string;
  event: string;
  apiCode: string;
  gate4aCode?: string;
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
  const out: string[] = ['gate4a'];
  for (const [k, v] of parts) {
    const s = safe(v);
    if (s !== undefined) out.push(`${k}=${s}`);
  }
  return out.join(' ');
}

export function logGate4aError(args: LogErrorArgs): void {
  // eslint-disable-next-line no-console
  console.error(
    format([
      ['fn', args.fn],
      ['event', args.event],
      ['api', args.apiCode],
      ['gate4a', args.gate4aCode],
      ['corr', args.correlationId],
    ]),
  );
}

export function logGate4aWarn(args: LogWarnArgs): void {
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

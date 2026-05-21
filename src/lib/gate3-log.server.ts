// Gate 3D — sole logging surface for Gate 3 server functions.
//
// PII-safe by construction. Accepts ONLY these fields:
//   - fn: stable server-fn name (e.g. "contact.create")
//   - event: stable app_event name (e.g. "contact.created")
//   - apiCode: stable mapped API code (e.g. "FORBIDDEN")
//   - gate3Code: optional gate3.<token> (token only — no message tail)
//   - correlationId: optional request/correlation id
//   - note: short safe string (e.g. "dropped_changed_fields=2") — Warn only
//
// Never accept raw error objects, data, input, payload, detail, constraint, message.
// Output is a single key=value line written via console.error / console.warn.
// These are the ONLY console.* calls allowed in Gate 3 server-fn code.

type LogErrorArgs = {
  fn: string;
  event: string;
  apiCode: string;
  gate3Code?: string;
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
  const out: string[] = ['gate3'];
  for (const [k, v] of parts) {
    const s = safe(v);
    if (s !== undefined) out.push(`${k}=${s}`);
  }
  return out.join(' ');
}

export function logGate3Error(args: LogErrorArgs): void {
  // eslint-disable-next-line no-console
  console.error(
    format([
      ['fn', args.fn],
      ['event', args.event],
      ['api', args.apiCode],
      ['gate3', args.gate3Code],
      ['corr', args.correlationId],
    ]),
  );
}

export function logGate3Warn(args: LogWarnArgs): void {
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

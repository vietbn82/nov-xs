// Shared helpers for slice components: escaping, API calls with ProblemDetails errors, and typed fields.
// A slice's FIELDS list mirrors its C# SaveRequest record (`vibe slice <Name> -Fields "..."` writes both):
//   { name: 'year', label: 'Year', type: 'int', required: true, min: 1900, max: 2100 }
//   type: text | longtext | int | decimal | bool | date | enum (options: [...]) | email | url; max = length for text.

export const escapeHtml = (value) => String(value ?? '').replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

/** fetch() that throws an Error carrying the HTTP status and the server's message (first validation error first). */
export async function send(method, url, body, etag) {
  const headers = {};
  if (body) headers['Content-Type'] = 'application/json';
  if (etag) headers['If-Match'] = etag;
  const res = await fetch(url, { method, headers, body: body ? JSON.stringify(body) : undefined });
  if (res.ok) return res;
  const problem = await res.json().catch(() => ({}));
  const firstError = Object.values(problem.errors ?? {}).flat()[0];
  throw Object.assign(new Error(firstError ?? problem.detail ?? problem.title ?? `HTTP ${res.status}`), { status: res.status });
}

const isNumber = (f) => f.type === 'int' || f.type === 'decimal';
const INPUT_TYPES = { int: 'number', decimal: 'number', date: 'date', email: 'email', url: 'url' };

function control(f, value) {
  const common = `data-field="${f.name}"${f.required ? ' required' : ''}`;
  if (f.type === 'bool') return `<input type="checkbox" ${common}${value ? ' checked' : ''} />`;
  if (f.type === 'enum') {
    const options = f.options.map((o) => `<option${o === value ? ' selected' : ''}>${escapeHtml(o)}</option>`).join('');
    return `<select class="input-field" ${common}>${f.required ? '' : '<option value="">—</option>'}${options}</select>`;
  }
  if (f.type === 'longtext') return `<textarea class="input-field" rows="2" maxlength="${f.max ?? 2000}" ${common}>${escapeHtml(value)}</textarea>`;
  const limits = isNumber(f)
    ? `${f.min != null ? ` min="${f.min}"` : ''}${f.max != null ? ` max="${f.max}"` : ''} step="${f.type === 'int' ? 1 : 'any'}"`
    : ` maxlength="${f.max ?? (f.type === 'url' ? 2000 : 200)}"`;
  return `<input class="input-field" type="${INPUT_TYPES[f.type] ?? 'text'}"${limits} ${common} value="${escapeHtml(value)}" />`;
}

/** Labelled inputs for the fields, filled from item (an empty form when omitted). */
export const fieldInputs = (fields, item = {}) =>
  fields.map((f) => `<label class="field${f.type === 'bool' ? ' field--check' : ''}"><span>${escapeHtml(f.label)}</span>${control(f, item[f.name])}</label>`).join('');

/** The fields' values as the API expects them: numbers, booleans, trimmed text, null when empty. */
export function readFields(root, fields) {
  const values = {};
  for (const f of fields) {
    const el = root.querySelector(`[data-field="${f.name}"]`);
    if (!el) continue;
    const text = el.value.trim();
    values[f.name] = f.type === 'bool' ? el.checked : text === '' ? null : isNumber(f) ? Number(text) : text;
  }
  return values;
}

/** Puts values back into the inputs (a draft kept across a reload). */
export function fillFields(root, fields, values) {
  for (const f of fields) {
    const el = root.querySelector(`[data-field="${f.name}"]`);
    if (!el || !(f.name in values)) continue;
    if (f.type === 'bool') el.checked = Boolean(values[f.name]);
    else el.value = values[f.name] ?? '';
  }
}

/** One muted line for a list row: "Author: Ada · Year: 1843 · Read" (empty and false values left out). */
export function fieldSummary(item, fields) {
  const parts = fields
    .filter((f) => item[f.name] != null && item[f.name] !== '' && item[f.name] !== false)
    .map((f) => (f.type === 'bool' ? escapeHtml(f.label) : `${escapeHtml(f.label)}: ${escapeHtml(item[f.name])}`));
  return parts.length ? `<span class="item-meta">${parts.join(' · ')}</span>` : '';
}

/** Valid values for every field, for tests and demos. */
export function exampleValues(fields) {
  const number = (f) => {
    if (f.min != null && f.max != null) return f.type === 'int' ? Math.ceil((f.min + f.max) / 2) : (f.min + f.max) / 2;
    return f.min ?? f.max ?? (f.type === 'int' ? 3 : 2.5);
  };
  const fixed = { text: 'example', longtext: 'example text', email: 'user@example.com', url: 'https://example.com/', date: '2026-01-31', bool: true };
  return Object.fromEntries(fields.map((f) => {
    const value = f.type === 'enum' ? f.options[0] : isNumber(f) ? number(f) : fixed[f.type] ?? 'example';
    return [f.name, typeof value === 'string' && f.max && f.type !== 'enum' ? value.slice(0, f.max) : value];
  }));
}

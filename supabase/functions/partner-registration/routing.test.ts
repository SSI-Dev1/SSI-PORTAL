// Every agreement action handled in agreements.ts must be routed to it by index.ts; otherwise the
// request falls through and fails with "Unknown request." (template preview, countersign, Sign MOU).
import { assertEquals } from 'jsr:@std/assert@1';

const dir = new URL('.', import.meta.url);
const index = await Deno.readTextFile(new URL('index.ts', dir));
const agreements = await Deno.readTextFile(new URL('agreements.ts', dir));
const actionsIn = (src: string) => [...new Set([...src.matchAll(/action === '([a-z_]+)'/g)].map((m) => m[1]))];
const listBefore = (marker: RegExp) => new Set([...(index.match(marker)?.[1] ?? '').matchAll(/'([a-z_]+)'/g)].map((m) => m[1]));

Deno.test('every signed-in agreement action is routed', () => {
  const handled = actionsIn(agreements.slice(agreements.indexOf('export async function staffAgreementAction')));
  const routed = listBefore(/if \(\[([^\]]+)\]\.includes\(action\)\) \{\s*const auth/);
  assertEquals(handled.filter((a) => !routed.has(a)), []);
});

Deno.test('every public agreement action is routed', () => {
  const start = agreements.indexOf('export async function publicAgreementAction');
  const handled = actionsIn(agreements.slice(start, agreements.indexOf('export async function deliveryDownload')));
  const routed = listBefore(/if \(!\[([^\]]+)\]\.includes\(action\)\) \{\s*throw new Fail\(400, 'Unknown request\.'\)/);
  assertEquals(handled.filter((a) => !routed.has(a)), []);
});

Deno.test('every public agreement action reaches the agreement handler', () => {
  const start = agreements.indexOf('export async function publicAgreementAction');
  const handled = actionsIn(agreements.slice(start, agreements.indexOf('export async function deliveryDownload')));
  const routed = listBefore(/if \(\[([^\]]+)\]\.includes\(action\)\) \{\s*return json\(200, await publicAgreementAction/);
  assertEquals(handled.filter((a) => !routed.has(a)), []);
});

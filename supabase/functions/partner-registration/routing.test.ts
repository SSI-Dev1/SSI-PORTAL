// Every signed-in agreement action handled in agreements.ts must be routed to it by index.ts;
// otherwise the request falls through to the public actions and fails with "Unknown request."
import { assertEquals } from 'jsr:@std/assert@1';

Deno.test('every staff agreement action is routed', async () => {
  const dir = new URL('.', import.meta.url);
  const index = await Deno.readTextFile(new URL('index.ts', dir));
  const agreements = await Deno.readTextFile(new URL('agreements.ts', dir));
  const staff = agreements.slice(agreements.indexOf('export async function staffAgreementAction'));
  const handled = [...new Set([...staff.matchAll(/action === '([a-z_]+)'/g)].map((m) => m[1]))];
  const list = index.match(/if \(\[([^\]]+)\]\.includes\(action\)\) \{\s*const auth/)?.[1] ?? '';
  const routed = new Set([...list.matchAll(/'([a-z_]+)'/g)].map((m) => m[1]));
  assertEquals(handled.filter((a) => !routed.has(a)), []);
});

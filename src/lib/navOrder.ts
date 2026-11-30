// Pure sidebar ordering (no imports), shared by the app and its tests.

/**
 * Applies a saved order to the sections the user may see. The first section (Dashboard) stays first;
 * saved sections follow in the saved order; sections not in the saved order (newly permitted, or added
 * later) keep their default position. Saved ids the user can no longer see are ignored.
 */
export function orderSections<T extends { id: string }>(sections: T[], saved?: string[] | null): T[] {
  if (!saved?.length || sections.length < 3) return sections;
  const [first, ...rest] = sections;
  const pos = new Map(saved.map((id, i) => [id, i]));
  const out = rest.filter((s) => pos.has(s.id)).sort((a, b) => pos.get(a.id)! - pos.get(b.id)!);
  rest.forEach((s, defaultIndex) => { if (!pos.has(s.id)) out.splice(Math.min(defaultIndex, out.length), 0, s); });
  return [first, ...out];
}

/**
 * Applies saved item orders inside sections (final specification): each section's items follow the
 * saved order; items not in it keep their default position; saved keys the user cannot see are ignored.
 */
export function orderItems<I extends { to: string }, T extends { id: string; items: I[] }>(sections: T[], saved?: Record<string, string[]> | null): T[] {
  if (!saved) return sections;
  return sections.map((sec) => {
    const list = saved[sec.id];
    if (!list?.length || sec.items.length < 2) return sec;
    const pos = new Map(list.map((k, i) => [k, i]));
    const out = sec.items.filter((x) => pos.has(x.to)).sort((a, b) => pos.get(a.to)! - pos.get(b.to)!);
    sec.items.forEach((x, defaultIndex) => { if (!pos.has(x.to)) out.splice(Math.min(defaultIndex, out.length), 0, x); });
    return { ...sec, items: out };
  });
}

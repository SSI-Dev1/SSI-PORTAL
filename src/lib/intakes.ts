// Intake choices for forms: the usual intake months for this year and the next two (Jan 2026 … Sep 2028 in 2026),
// so upcoming intakes can always be picked. Any other intake can still be typed ("+ Add intake").
const MONTHS = ['Jan', 'Feb', 'May', 'Jul', 'Sep'];

export function upcomingIntakes(now = new Date(), years = 3): string[] {
  const y = now.getFullYear();
  return Array.from({ length: years }, (_, i) => MONTHS.map((m) => `${m} ${y + i}`)).flat();
}

/** The list for a select: the given intakes first (e.g. a course's open intakes), then the upcoming ones, then the current value. */
export function intakeChoices(first: string[] = [], current = ''): string[] {
  return [...new Set([...first, ...upcomingIntakes(), ...(current.trim() ? [current.trim()] : [])])];
}

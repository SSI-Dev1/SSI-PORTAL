-- 0083_breakdown_filters.sql — run after 0082_guided_application_workflow.sql
-- (Supabase SQL Editor: Save this query as "0083_breakdown_filters")
--
-- Clickable status breakdowns (Students page, 1 Dec 2026): the list behind each figure is read with the same filters
-- plus one more — offer status (received = Conditional or Unconditional) and visa status. Several values allowed.
-- Safe to run more than once.
DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.app_records_filtered(jsonb)'::regprocedure) INTO body;
  IF position($q$filter_values(f, 'offer')$q$ in body) = 0 THEN
    body := replace(body, $q$    and (nullif(f ->> 'deferred', '') is null$q$,
      $q$    and (public.filter_values(f, 'offer') is null or coalesce(r.offer, 'none') = any (public.filter_values(f, 'offer'))
         or ('received' = any (public.filter_values(f, 'offer')) and r.offer in ('conditional', 'unconditional')))
    and (public.filter_values(f, 'visa') is null or coalesce(r.visa, 'none') = any (public.filter_values(f, 'visa')))
    and (nullif(f ->> 'deferred', '') is null$q$);
    IF position($q$filter_values(f, 'offer')$q$ in body) = 0 THEN RAISE EXCEPTION 'app_records_filtered was not patched'; END IF;
    EXECUTE body;
  END IF;
END $do$;

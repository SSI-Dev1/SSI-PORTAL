-- 0095: An activated partner registration can be deleted once its client is gone.
--
-- The deletion preview (0088) blocked a registration that was activated, even after its client had been permanently
-- deleted — and the agency, in turn, stays blocked while its registration is activated. With the client gone there was
-- no way out (AG-26-FE9469 / PR-26-2548F3, 16 Dec 2026). The block now applies only while the client record exists,
-- as its message says ("Delete the client in Clients & Branches first"). Deleting the registration unlinks the agency;
-- no client is created again (the onboarding sync needs an approved registration).
-- Safe to run more than once.
do $$
declare src text; out text;
begin
  src := pg_get_functiondef('public.deletion_preview(text, text[])'::regprocedure);
  out := replace(src, 'if r.partner_id is not null or r.status = ''activated'' then',
                      'if r.partner_id is not null then   -- 0095: only while the client exists');
  if out = src and src !~ '0095' then raise exception '0095: deletion_preview not patched'; end if;
  if src !~ '0095' then execute out; end if;
end $$;

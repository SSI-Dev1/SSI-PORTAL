-- 0094: Permanently deleting a client sticks; internal holding records cannot be deleted.
--
-- 1. Deleting a client in Clients & Branches came straight back: the agency's link was cleared (FK on delete set null),
--    and the onboarded-sync trigger (0064) saw an onboarded agency without a client and created a new one in the same
--    transaction (five times on 16 Dec 2026 for AG-26-FE9469). The deletion already flags the agency "needs
--    reconciliation" with the note 'Client record "…" permanently deleted by a Super Admin' (0053); the trigger now
--    leaves such an agency alone, as the delete screen says ("Agency List record
--    (flagged for reconciliation)"). Onboarding and the earlier repair paths are unchanged.
-- 2. The internal "Agency List (not onboarded)" holding record (0093) was deleted on 15 Dec 2026, so adding a student
--    under an agency that is not onboarded failed. It is created again, and internal records (it, and Direct if it
--    exists) are refused by the deletion preview and by the database itself.
-- Safe to run more than once.

-- =============================================================== 1. no automatic re-creation after a client is deleted
create or replace function public.agency_onboarded_sync()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- 0094: the client was removed (permanent deletion flags the agency first): wait for an administrator.
  if tg_op = 'UPDATE' and old.partner_id is not null and new.partner_id is null and new.needs_reconciliation
     and new.reconciliation_note like 'Client record % permanently deleted by a Super Admin' then return null; end if;
  if new.stage = 'onboarded' and new.partner_id is null
     and (tg_op = 'INSERT' or old.stage is distinct from new.stage or old.historical_status is distinct from new.historical_status
          or old.registration_id is distinct from new.registration_id or old.partner_id is not null) then
    perform public.sync_onboarded_agency_client(new.id,
      case when new.historical_status = 'approved' then 'Historical onboarding approved' else 'Partner registration completed' end);
  end if;
  return null;
end $$;

-- =============================================================== 2. internal holding records
insert into public.partners (id, name, code, contact_name, email, status, portal_enabled, commission_visible, internal)
values ('agency-list', 'Agency List (not onboarded)', 'AGENCYLIST', 'SSI GLOBAL', 'agency-list@ssiglobal.invalid', 'Onboarding', false, false, true)
on conflict (id) do update set internal = true, portal_enabled = false, commission_visible = false;

create or replace function public.guard_internal_partner_delete()
returns trigger language plpgsql set search_path = '' as $$
begin
  if old.internal then
    raise exception 'Internal SSI GLOBAL records (%) hold students and cannot be deleted.', old.name;
  end if;
  return old;
end $$;
drop trigger if exists partners_internal_delete_guard on public.partners;
create trigger partners_internal_delete_guard before delete on public.partners
  for each row execute function public.guard_internal_partner_delete();

-- The deletion screen shows it as blocked instead of failing on Delete.
create or replace function public.deletion_guard_internal(p_kind text, pv jsonb)
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when p_kind <> 'partner' then pv else
    pv || jsonb_build_object('items', x.items, 'eligible', (select count(*) from jsonb_array_elements(x.items) e where (e ->> 'eligible')::boolean))
  end
  from (select coalesce(jsonb_agg(case when exists (select 1 from public.partners o where o.id = it ->> 'id' and o.internal)
              then it || jsonb_build_object('eligible', false, 'blockers', coalesce(it -> 'blockers', '[]'::jsonb)
                     || to_jsonb('Internal SSI GLOBAL record — it holds students and cannot be deleted.'::text))
              else it end order by o), '[]'::jsonb) as items
        from jsonb_array_elements(coalesce(pv -> 'items', '[]'::jsonb)) with ordinality as t(it, o)) x;
$$;
revoke all on function public.deletion_guard_internal(text, jsonb) from public, anon, authenticated;

do $$
declare src text; out text;
begin
  src := pg_get_functiondef('public.deletion_preview(text, text[])'::regprocedure);
  out := replace(src, 'if p_kind <> ''partner_registration'' then return public.deletion_preview_v2(p_kind, p_ids); end if;',
    'if p_kind <> ''partner_registration'' then return public.deletion_guard_internal(p_kind, public.deletion_preview_v2(p_kind, p_ids)); end if;   -- 0094');
  if out = src and src !~ '0094' then raise exception '0094: deletion_preview not patched'; end if;
  if src !~ '0094' then execute out; end if;
end $$;

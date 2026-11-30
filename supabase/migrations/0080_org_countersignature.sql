-- 0080_org_countersignature.sql — run after 0079_hierarchy_tasks.sql
-- (Supabase SQL Editor: Save this query as "0080_org_countersignature")
--
-- SSI GLOBAL organisation counter-signature, configured once (30 Nov 2026).
-- * org_countersign_signatures: every version of SSI GLOBAL's legal name, authorised signatory, designation and the
--   uploaded official signature image (private storage path + SHA-256). One version is Active at most. Rows are never
--   deleted; a new upload is a new version. Only a Super Admin changes them (through the partner-registration
--   function, which validates the image); every change is in the audit log.
-- * Approve and Countersign uses the Active version automatically; each executed MOU keeps a snapshot of the version,
--   signatory, designation and legal name it was signed with, so a later change never alters executed MOUs.
-- * Nothing here can create or draw a signature: only an uploaded image is used.
-- Safe to run more than once.

create table if not exists public.org_countersign_signatures (
  id                    uuid primary key default gen_random_uuid(),
  version               integer not null unique,
  legal_name            text not null check (char_length(btrim(legal_name)) between 2 and 200),
  signatory_name        text not null check (char_length(btrim(signatory_name)) between 2 and 120),
  signatory_designation text not null check (char_length(btrim(signatory_designation)) between 2 and 120),
  storage_path          text not null unique,
  sha256                text not null,
  image_kind            text not null check (image_kind in ('png', 'jpg')),
  active                boolean not null default false,
  created_by            uuid,
  created_at            timestamptz not null default now(),
  status_changed_by     uuid,
  status_changed_at     timestamptz
);
create unique index if not exists org_countersign_one_active on public.org_countersign_signatures ((true)) where active;
alter table public.org_countersign_signatures enable row level security;
revoke all on public.org_countersign_signatures from anon, authenticated;   -- read through the functions below only

alter table public.registration_agreements add column if not exists countersign_signature_id uuid references public.org_countersign_signatures (id);
alter table public.registration_agreements add column if not exists ssi_legal_name text;

-- Settings (Super Admin): every version, newest first. No storage paths.
create or replace function public.org_countersign_settings()
returns table (id uuid, version integer, legal_name text, signatory_name text, signatory_designation text, sha256 text, image_kind text,
               active boolean, created_at timestamptz, created_by text, status_changed_at timestamptz, status_changed_by text, used_by bigint)
language sql stable security definer set search_path = '' as $$
  select s.id, s.version, s.legal_name, s.signatory_name, s.signatory_designation, s.sha256, s.image_kind, s.active, s.created_at,
         (select full_name from public.profiles where id = s.created_by), s.status_changed_at, (select full_name from public.profiles where id = s.status_changed_by),
         (select count(*) from public.registration_agreements a where a.countersign_signature_id = s.id)
  from public.org_countersign_signatures s
  where public.my_profile_ok() and public.is_super_admin()
  order by s.version desc;
$$;
revoke all on function public.org_countersign_settings() from public, anon;
grant execute on function public.org_countersign_settings() to authenticated;

-- Active / Inactive (Super Admin). Activating one makes the others inactive.
create or replace function public.set_org_countersign_status(p_id uuid, p_active boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare s public.org_countersign_signatures;
begin
  if not (public.my_profile_ok() and public.is_super_admin()) then raise exception 'Only a Super Admin can change the SSI GLOBAL counter-signature'; end if;
  select * into s from public.org_countersign_signatures where id = p_id for update;
  if s.id is null then raise exception 'Signature version not found'; end if;
  if s.active = coalesce(p_active, false) then return; end if;
  if p_active then
    update public.org_countersign_signatures set active = false, status_changed_by = auth.uid(), status_changed_at = now() where active and id <> p_id;
  end if;
  update public.org_countersign_signatures set active = coalesce(p_active, false), status_changed_by = auth.uid(), status_changed_at = now() where id = p_id;
  insert into public.audit_log (actor_id, actor_role, action, entity, entity_id, changes)
  values (auth.uid(), public.my_role(), case when p_active then 'org_countersign_activated' else 'org_countersign_deactivated' end,
          'org_countersign_signatures', p_id::text, jsonb_build_object('version', s.version, 'signatory', s.signatory_name));
end $$;
revoke all on function public.set_org_countersign_status(uuid, boolean) from public, anon;
grant execute on function public.set_org_countersign_status(uuid, boolean) to authenticated;

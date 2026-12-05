-- =====================================================================
-- ROLLBACK de M2 · plan_catalog_v2
-- Elimina lo que añadió M2. Requisitos previos (se comprueban abajo):
--   · M3/M4 ya revertidas (dependen de las versiones de catálogo);
--   · ninguna suscripción apunta al plan `free`.
-- No toca los planes core/flow/nexus ni sus capacidades originales.
-- =====================================================================
do $$
begin
  if exists (select 1 from public.subscriptions where plan_code = 'free') then
    raise exception 'Hay suscripciones con plan free: migrarlas antes de revertir M2.';
  end if;
end $$;

drop function if exists public.shinka_public_plans();
drop table    if exists public.billing_provider_plans;
drop table    if exists public.billing_plan_versions;

delete from public.plan_entitlements
 where (plan_code = 'free')
    or (plan_code in ('core', 'flow', 'nexus')
        and entitlement_key in ('leads_limit', 'services_limit', 'orders_limit', 'csv_import', 'advanced_reports'));

delete from public.plan_catalog where plan_code = 'free';

alter table public.plan_catalog drop constraint if exists plan_catalog_code_check;
alter table public.plan_catalog
  add constraint plan_catalog_code_check check (plan_code = any (array['core'::text, 'flow'::text, 'nexus'::text]));

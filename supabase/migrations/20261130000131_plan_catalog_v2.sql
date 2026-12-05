-- =====================================================================
-- SHINKA 2.0 · M2 · Catálogo de planes v2 (plan Gratis + catálogo versionado)
-- ---------------------------------------------------------------------
-- Aditiva y reversible (rollback en _rollback/…_plan_catalog_v2_down.sql).
--
-- No cambia lo que ven hoy los clientes:
--   · el plan `free` nace INACTIVO (is_active=false): no aparece en el catálogo
--     público ni en la interfaz actual hasta la puesta en marcha;
--   · las versiones de catálogo nacen en `draft`: nada se ofrece ni se cobra;
--   · las nuevas capacidades de los planes de pago solo AÑADEN permisos
--     (ilimitado / true); no quitan nada a nadie.
--
-- Qué añade:
--   1. plan_catalog admite el código `free`; entitlements del plan gratuito.
--   2. billing_plan_versions: precio por plan/intervalo/versión de catálogo
--      (histórico inmutable; una sola versión activa por plan e intervalo).
--   3. billing_provider_plans: IDs de producto/plan en PayPal por entorno
--      (sandbox/live) vinculados a una versión. Nunca se reutilizan IDs
--      antiguos: cada versión nueva crea sus propios planes.
--   4. shinka_public_plans(): lectura pública (anon) de planes, precios
--      activos, capacidades y política, sin exponer IDs de proveedor.
-- =====================================================================

-- 1) Plan gratuito ----------------------------------------------------
alter table public.plan_catalog drop constraint if exists plan_catalog_code_check;
alter table public.plan_catalog
  add constraint plan_catalog_code_check check (plan_code in ('free', 'core', 'flow', 'nexus'));

insert into public.plan_catalog
  (plan_code, display_name, description, monthly_price_cents, currency, is_active, display_order)
values
  ('free', 'SHINKA GRATIS', 'Un espacio de trabajo permanente con lo esencial para empezar.', 0, 'USD', false, 0)
on conflict (plan_code) do nothing;

insert into public.plan_entitlements (plan_code, entitlement_key, entitlement_value) values
  ('free', 'max_users',        '1'::jsonb),
  ('free', 'customers_limit',  '15'::jsonb),
  ('free', 'leads_limit',      '15'::jsonb),
  ('free', 'services_limit',   '8'::jsonb),
  ('free', 'orders_limit',     '25'::jsonb),
  ('free', 'storage_bytes',    '104857600'::jsonb),
  ('free', 'csv_import',       'false'::jsonb),
  ('free', 'advanced_reports', 'false'::jsonb),
  -- Planes de pago: solo se añaden permisos (nunca se quitan)
  ('core',  'leads_limit',      '"unlimited"'::jsonb),
  ('core',  'services_limit',   '"unlimited"'::jsonb),
  ('core',  'orders_limit',     '"unlimited"'::jsonb),
  ('core',  'csv_import',       'true'::jsonb),
  ('core',  'advanced_reports', 'false'::jsonb),
  ('flow',  'leads_limit',      '"unlimited"'::jsonb),
  ('flow',  'services_limit',   '"unlimited"'::jsonb),
  ('flow',  'orders_limit',     '"unlimited"'::jsonb),
  ('flow',  'csv_import',       'true'::jsonb),
  ('flow',  'advanced_reports', 'true'::jsonb),
  ('nexus', 'leads_limit',      '"unlimited"'::jsonb),
  ('nexus', 'services_limit',   '"unlimited"'::jsonb),
  ('nexus', 'orders_limit',     '"unlimited"'::jsonb),
  ('nexus', 'csv_import',       'true'::jsonb),
  ('nexus', 'advanced_reports', 'true'::jsonb)
on conflict (plan_code, entitlement_key) do nothing;

-- 2) Catálogo versionado ---------------------------------------------
create table if not exists public.billing_plan_versions (
  id               uuid primary key default gen_random_uuid(),
  kind             text not null check (kind in ('core', 'ai')),
  core_plan_code   text references public.plan_catalog (plan_code),
  ai_plan_code     text references public.ai_addon_catalog (plan_code),
  plan_code        text generated always as (coalesce(core_plan_code, ai_plan_code)) stored,
  catalog_version  text not null check (catalog_version ~ '^[0-9]{4}-[0-9]{2}(\.[0-9]+)?$'),
  billing_interval text not null check (billing_interval in ('month', 'year')),
  unit_amount_cents integer not null check (unit_amount_cents > 0),
  currency         text not null default 'USD' check (currency ~ '^[A-Z]{3}$'),
  display_name     text not null,
  status           text not null default 'draft' check (status in ('draft', 'active', 'retired')),
  definition_hash  text not null,
  notes            text not null default '',
  created_at       timestamptz not null default now(),
  activated_at     timestamptz,
  retired_at       timestamptz,
  constraint billing_plan_versions_kind_code_ck check (
    (kind = 'core' and core_plan_code is not null and ai_plan_code is null) or
    (kind = 'ai'   and ai_plan_code   is not null and core_plan_code is null)
  ),
  constraint billing_plan_versions_ai_monthly_ck check (kind = 'core' or billing_interval = 'month'),
  constraint billing_plan_versions_unique unique (kind, plan_code, catalog_version, billing_interval)
);
create unique index if not exists billing_plan_versions_one_active
  on public.billing_plan_versions (kind, plan_code, billing_interval) where status = 'active';

create table if not exists public.billing_provider_plans (
  id                  uuid primary key default gen_random_uuid(),
  plan_version_id     uuid not null references public.billing_plan_versions (id) on delete restrict,
  provider            text not null default 'paypal' check (provider = 'paypal'),
  environment         text not null check (environment in ('sandbox', 'live')),
  provider_product_id text not null,
  provider_plan_id    text not null,
  provider_status     text,
  verified_at         timestamptz,
  verified_amount_cents integer,
  verified_currency   text,
  created_by          uuid references auth.users (id) on delete set null,
  created_at          timestamptz not null default now(),
  constraint billing_provider_plans_provider_plan_unique unique (provider, environment, provider_plan_id),
  constraint billing_provider_plans_version_env_unique   unique (plan_version_id, environment)
);

alter table public.billing_plan_versions enable row level security;
alter table public.billing_provider_plans enable row level security;
-- Sin políticas para clientes: solo funciones SECURITY DEFINER y service_role.
revoke all on table public.billing_plan_versions  from anon, authenticated;
revoke all on table public.billing_provider_plans from anon, authenticated;

comment on table public.billing_plan_versions is
  'Precios por plan, intervalo y versión de catálogo. Histórico: no se edita un precio, se publica una versión nueva.';
comment on table public.billing_provider_plans is
  'IDs de producto/plan de PayPal por entorno y versión. Solo backend. Live solo con autorización del titular adulto.';

-- Semilla: catálogo 2026-12 en borrador. Importes en centavos de USD.
insert into public.billing_plan_versions
  (kind, core_plan_code, ai_plan_code, catalog_version, billing_interval, unit_amount_cents, currency, display_name, status, definition_hash, notes)
select v.kind, v.core_code, v.ai_code, '2026-12', v.itv, v.cents, 'USD', v.name, 'draft',
       encode(sha256(convert_to(v.kind || '|' || coalesce(v.core_code, v.ai_code) || '|2026-12|' || v.itv || '|' || v.cents || '|USD', 'UTF8')), 'hex'),
       v.notes
from (values
  ('core', 'core',  null,       'month',  400, 'SHINKA CORE · mensual',           'Intermedio. 4 USD/mes.'),
  ('core', 'core',  null,       'year',  4000, 'SHINKA CORE · anual',             'Anual = 10 meses (2 gratis).'),
  ('core', 'flow',  null,       'month',  800, 'SHINKA FLOW · mensual',           'Avanzado. 8 USD/mes.'),
  ('core', 'flow',  null,       'year',  8000, 'SHINKA FLOW · anual',             'Anual = 10 meses (2 gratis).'),
  ('core', 'nexus', null,       'month', 1600, 'SHINKA NEXUS · mensual',          'Superior. 16 USD/mes.'),
  ('core', 'nexus', null,       'year', 16000, 'SHINKA NEXUS · anual',            'Anual = 10 meses (2 gratis).'),
  ('ai',   null,    'launch',   'month',  149, 'SHINKA IA Launch · mensual',      '1.000 créditos/mes. Sin cambio de precio.'),
  ('ai',   null,    'pro',      'month',  499, 'SHINKA IA Pro · mensual',         '5.000 créditos/mes. Sin cambio de precio.'),
  ('ai',   null,    'business', 'month',  999, 'SHINKA IA Business · mensual',    '15.000 créditos/mes. Sin cambio de precio.')
) as v(kind, core_code, ai_code, itv, cents, name, notes)
on conflict on constraint billing_plan_versions_unique do nothing;

-- 3) Lectura pública del catálogo ------------------------------------
create or replace function public.shinka_public_plans()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'plans', coalesce((
      select jsonb_agg(t.p order by (t.p->>'display_order')::int)
      from (
        select jsonb_build_object(
          'plan_code',           pc.plan_code,
          'display_name',        pc.display_name,
          'description',         pc.description,
          'display_order',       pc.display_order,
          'currency',            pc.currency,
          'monthly_price_cents', pc.monthly_price_cents,
          'prices', coalesce((
            select jsonb_object_agg(v.billing_interval, jsonb_build_object(
                     'amount_cents', v.unit_amount_cents, 'currency', v.currency, 'catalog_version', v.catalog_version))
            from public.billing_plan_versions v
            where v.kind = 'core' and v.core_plan_code = pc.plan_code and v.status = 'active'
          ), '{}'::jsonb),
          'entitlements', coalesce((
            select jsonb_object_agg(e.entitlement_key, e.entitlement_value)
            from public.plan_entitlements e where e.plan_code = pc.plan_code
          ), '{}'::jsonb)
        ) as p
        from public.plan_catalog pc
        where pc.is_active
      ) t
    ), '[]'::jsonb),
    'ai_addons', coalesce((
      select jsonb_agg(t.a order by (t.a->>'display_order')::int)
      from (
        select jsonb_build_object(
          'plan_code',           ac.plan_code,
          'display_name',        ac.display_name,
          'description',         ac.description,
          'display_order',       ac.display_order,
          'monthly_credits',     ac.monthly_credits,
          'currency',            ac.currency,
          'monthly_price_cents', ac.monthly_price_cents,
          'prices', coalesce((
            select jsonb_object_agg(v.billing_interval, jsonb_build_object(
                     'amount_cents', v.unit_amount_cents, 'currency', v.currency, 'catalog_version', v.catalog_version))
            from public.billing_plan_versions v
            where v.kind = 'ai' and v.ai_plan_code = ac.plan_code and v.status = 'active'
          ), '{}'::jsonb)
        ) as a
        from public.ai_addon_catalog ac
        where ac.is_active
      ) t
    ), '[]'::jsonb),
    'policy', public.shinka_public_billing_policy()
  );
$$;
revoke execute on function public.shinka_public_plans() from public;
grant  execute on function public.shinka_public_plans() to anon, authenticated, service_role;

-- 4) Autoprueba (subtransacción que siempre se revierte) -----------------
do $m2_selftest$
declare
  v_owner uuid := gen_random_uuid();
  v_co    uuid;
  v_n     integer;
  v_j     jsonb;
  v_i     integer;
  v_ver   uuid;
begin
  begin
    -- 4.1 Semillas y restricciones
    select count(*) into v_n from public.billing_plan_versions where catalog_version = '2026-12' and status = 'draft';
    if v_n <> 9 then raise exception 'M2 autoprueba: se esperaban 9 versiones en borrador (hay %).', v_n; end if;
    select count(*) into v_n from public.plan_entitlements where plan_code = 'free';
    if v_n <> 8 then raise exception 'M2 autoprueba: el plan free debe tener 8 capacidades (hay %).', v_n; end if;
    begin
      insert into public.plan_catalog (plan_code, display_name, monthly_price_cents) values ('otro', 'Otro', 100);
      raise exception 'M2 autoprueba: un código de plan inválido debía rechazarse.';
    exception when check_violation then null; end;

    -- 4.2 El catálogo público no muestra free (inactivo) ni precios de versiones en borrador
    v_j := public.shinka_public_plans();
    if jsonb_array_length(v_j->'plans') <> 3 or jsonb_array_length(v_j->'ai_addons') <> 3 then
      raise exception 'M2 autoprueba: catálogo público inesperado: %', v_j;
    end if;
    if (v_j->'plans'->0->'prices') <> '{}'::jsonb then
      raise exception 'M2 autoprueba: las versiones en borrador no deben publicarse.';
    end if;

    -- 4.3 Una versión activa por plan e intervalo
    update public.billing_plan_versions set status = 'active', activated_at = now()
     where kind = 'core' and plan_code = 'core' and billing_interval = 'month' and catalog_version = '2026-12';
    v_j := public.shinka_public_plans();
    if (v_j->'plans'->0->'prices'->'month'->>'amount_cents')::int <> 400 then
      raise exception 'M2 autoprueba: la versión activa debía publicar 400 centavos: %', v_j->'plans'->0;
    end if;
    insert into public.billing_plan_versions
      (kind, core_plan_code, catalog_version, billing_interval, unit_amount_cents, display_name, status, definition_hash)
    values ('core', 'core', '2027-01', 'month', 500, 'x', 'draft', 'h');
    begin
      update public.billing_plan_versions set status = 'active'
       where kind = 'core' and plan_code = 'core' and billing_interval = 'month' and catalog_version = '2027-01';
      raise exception 'M2 autoprueba: dos versiones activas del mismo plan/intervalo debían rechazarse.';
    exception when unique_violation then null; end;

    -- 4.4 Un plan de proveedor por versión y entorno; IDs únicos por entorno
    select id into v_ver from public.billing_plan_versions
     where kind = 'core' and plan_code = 'flow' and billing_interval = 'month' and catalog_version = '2026-12';
    insert into public.billing_provider_plans (plan_version_id, environment, provider_product_id, provider_plan_id)
    values (v_ver, 'sandbox', 'PROD-SELFTEST', 'P-SELFTEST-1');
    begin
      insert into public.billing_provider_plans (plan_version_id, environment, provider_product_id, provider_plan_id)
      values (v_ver, 'sandbox', 'PROD-SELFTEST', 'P-SELFTEST-2');
      raise exception 'M2 autoprueba: una versión no puede tener dos planes en el mismo entorno.';
    exception when unique_violation then null; end;
    insert into public.billing_provider_plans (plan_version_id, environment, provider_product_id, provider_plan_id)
    values (v_ver, 'live', 'PROD-SELFTEST', 'P-SELFTEST-1');   -- mismo ID en otro entorno: permitido

    -- 4.5 Los clientes no leen las tablas de catálogo versionado ni de proveedor
    begin
      execute 'set local role anon';
      perform 1 from public.billing_provider_plans limit 1;
      execute 'reset role';
      raise exception 'M2 autoprueba: anon no debe leer billing_provider_plans.';
    exception when insufficient_privilege then null; end;
    begin
      execute 'set local role authenticated';
      perform 1 from public.billing_plan_versions limit 1;
      execute 'reset role';
      raise exception 'M2 autoprueba: authenticated no debe leer billing_plan_versions.';
    exception when insufficient_privilege then null; end;
    if not has_function_privilege('anon', 'public.shinka_public_plans()', 'execute') then
      raise exception 'M2 autoprueba: anon debe poder leer el catálogo público.';
    end if;

    -- 4.6 Plan gratuito de punta a punta: límites aplicados por triggers
    insert into auth.users (id, email, aud, role, email_confirmed_at)
    values (v_owner, 'm2-owner-' || v_owner || '@selftest.invalid', 'authenticated', 'authenticated', now());
    perform set_config('request.jwt.claims',
      jsonb_build_object('sub', v_owner, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    v_co := public.create_company('Autoprueba M2', 'USD');
    update public.subscriptions
       set trial_starts_at = now() - interval '8 days', trial_ends_at = now() - interval '1 day',
           current_period_start = now() - interval '8 days', current_period_end = now() - interval '1 day'
     where company_id = v_co;
    update public.billing_policy set value = 'true'::jsonb where key = 'free_tier_enabled';
    if public.get_effective_company_plan_code(v_co) <> 'free' then
      raise exception 'M2 autoprueba: tras la prueba debe aplicar el plan free.';
    end if;
    execute 'set local role authenticated';
    for v_i in 1..15 loop
      insert into public.customers (company_id, name) values (v_co, 'Cliente ' || v_i);
    end loop;
    begin
      insert into public.customers (company_id, name) values (v_co, 'Cliente 16');
      execute 'reset role';
      raise exception 'M2 autoprueba: el cliente 16 debía superar el límite del plan gratuito.';
    exception when check_violation then null; end;
    execute 'reset role';
    update public.plan_catalog set is_active = true where plan_code = 'free';
    if jsonb_array_length(public.shinka_public_plans()->'plans') <> 4 then
      raise exception 'M2 autoprueba: free activo debe aparecer en el catálogo público.';
    end if;
    update public.plan_catalog set is_active = false where plan_code = 'free';

    raise exception 'SHINKA_SELFTEST_OK';
  exception when others then
    if sqlerrm <> 'SHINKA_SELFTEST_OK' then
      raise;
    end if;
  end;
end
$m2_selftest$;

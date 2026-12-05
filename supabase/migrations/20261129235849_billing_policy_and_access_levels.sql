-- =====================================================================
-- SHINKA 2.0 · M1 · Política de facturación y niveles de acceso
-- ---------------------------------------------------------------------
-- Aditiva y reversible (rollback: supabase/migrations/_rollback/
-- 20261129235849_billing_policy_and_access_levels_down.sql).
--
-- Principio: esta migración NO cambia el comportamiento de producción.
-- Los valores iniciales de `billing_policy` reproducen el estado actual
-- (prueba de 7 días con CORE, sin plan gratuito, sin periodo de gracia).
-- El cambio comercial de SHINKA 2.0 (prueba de 14 días con FLOW, plan
-- gratuito permanente, gracia de 5 días) se activa en un script aparte,
-- supabase/cutover/2.0_go_live.sql, junto con la publicación del nuevo
-- frontend.
--
-- Qué añade:
--   1. billing_policy: reglas comerciales editables solo por el backend.
--   2. shinka_company_billing_state(): única fuente de verdad del acceso
--      (paid | trial | grace | free | none) y del plan efectivo.
--   3. shinka_company_has_product_access / get_effective_company_plan_code
--      / shinka_get_company_subscription_status reescritas sobre (2).
--      Las políticas RLS `shinka_subscription_required` NO cambian:
--      siguen llamando a shinka_company_has_product_access().
--   4. shinka_start_company_trial() lee la duración y el plan de la
--      política en lugar de tenerlos escritos en el código.
-- =====================================================================

-- 1) Política --------------------------------------------------------
create table if not exists public.billing_policy (
  key         text primary key check (key ~ '^[a-z][a-z0-9_]{1,63}$'),
  value       jsonb not null,
  description text  not null default '',
  updated_at  timestamptz not null default now(),
  updated_by  uuid references auth.users(id) on delete set null
);

alter table public.billing_policy enable row level security;
-- Sin políticas para clientes: solo service_role y funciones SECURITY DEFINER.
revoke all on table public.billing_policy from anon, authenticated;

comment on table public.billing_policy is
  'Reglas comerciales (prueba, plan gratuito, gracia). Solo backend; los clientes leen shinka_public_billing_policy().';

insert into public.billing_policy (key, value, description) values
  ('policy_version',        '"2026-11-legacy"'::jsonb, 'Etiqueta de la política comercial vigente para altas nuevas.'),
  ('trial_days',            '7'::jsonb,                'Días de prueba sin tarjeta para empresas nuevas (0 = sin prueba).'),
  ('trial_plan_code',       '"core"'::jsonb,           'Plan cuyo acceso se concede durante la prueba.'),
  ('free_plan_code',        '"free"'::jsonb,           'Plan permanente al terminar la prueba o la suscripción.'),
  ('free_tier_enabled',     'false'::jsonb,            'true: sin suscripción vigente la empresa conserva acceso con los límites del plan gratuito; false: queda bloqueada.'),
  ('grace_days',            '0'::jsonb,                'Días de acceso de pago tras un cobro fallido (past_due) antes de pasar al plan gratuito (0 = sin gracia).'),
  ('live_checkout_mode',    '"operators_only"'::jsonb, 'operators_only: solo operadores adultos autorizados pueden iniciar cobros reales; public: cualquier propietario.'),
  ('annual_discount_months','2'::jsonb,                'Meses gratis al elegir facturación anual (informativo para la página de precios).')
on conflict (key) do nothing;

-- Accesores internos (no expuestos a clientes) ------------------------
create or replace function public.shinka_policy_text(p_key text)
returns text
language sql stable security definer set search_path = ''
as $$
  select case when jsonb_typeof(value) = 'string' then value #>> '{}' end
  from public.billing_policy where key = p_key;
$$;

create or replace function public.shinka_policy_int(p_key text, p_default integer)
returns integer
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select case when jsonb_typeof(value) = 'number' then round((value #>> '{}')::numeric)::integer end
       from public.billing_policy where key = p_key),
    p_default);
$$;

create or replace function public.shinka_policy_bool(p_key text, p_default boolean)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select case when jsonb_typeof(value) = 'boolean' then (value #>> '{}')::boolean end
       from public.billing_policy where key = p_key),
    p_default);
$$;

revoke execute on function public.shinka_policy_text(text)          from public, anon, authenticated;
revoke execute on function public.shinka_policy_int(text, integer)   from public, anon, authenticated;
revoke execute on function public.shinka_policy_bool(text, boolean)  from public, anon, authenticated;
grant  execute on function public.shinka_policy_text(text)          to service_role;
grant  execute on function public.shinka_policy_int(text, integer)   to service_role;
grant  execute on function public.shinka_policy_bool(text, boolean)  to service_role;

-- Lectura pública de las reglas que se muestran en la página de precios.
create or replace function public.shinka_public_billing_policy()
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'policy_version',         coalesce(public.shinka_policy_text('policy_version'), ''),
    'trial_days',             coalesce(public.shinka_policy_int('trial_days', 0), 0),
    'trial_plan_code',        public.shinka_policy_text('trial_plan_code'),
    'free_tier_enabled',      coalesce(public.shinka_policy_bool('free_tier_enabled', false), false),
    'grace_days',             coalesce(public.shinka_policy_int('grace_days', 0), 0),
    'annual_discount_months', coalesce(public.shinka_policy_int('annual_discount_months', 0), 0)
  );
$$;
revoke execute on function public.shinka_public_billing_policy() from public;
grant  execute on function public.shinka_public_billing_policy() to anon, authenticated, service_role;

-- 2) Estado de facturación de una empresa ----------------------------
-- level:  paid  suscripción activa y vigente (o plan heredado basic/pro/lifetime)
--         trial prueba interna vigente
--         grace cobro fallido dentro de la gracia
--         free  sin suscripción vigente y plan gratuito habilitado
--         none  sin acceso
-- No comprueba pertenencia ni estado de la empresa: es interna.
create or replace function public.shinka_company_billing_state(p_company_id uuid)
returns table (
  level              text,
  plan_code          text,
  subscription_id    uuid,
  status             text,
  current_period_end timestamptz,
  trial_ends_at      timestamptz,
  grace_ends_at      timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with pol as (
    select
      greatest(0, coalesce(public.shinka_policy_int('grace_days', 0), 0))              as grace_days,
      coalesce(public.shinka_policy_bool('free_tier_enabled', false), false)           as free_on,
      coalesce(nullif(public.shinka_policy_text('free_plan_code'), ''), 'free')        as free_plan
  ),
  cand as (
    select 1 as prio, 'paid'::text as lvl, s.plan_code as pc, s.id as sid, s.status as st,
           s.current_period_end as cpe, s.trial_ends_at as tea, null::timestamptz as gea,
           s.updated_at as upd, s.created_at as cre
    from public.subscriptions s
    where s.company_id = p_company_id
      and s.status = 'active'
      and (s.current_period_end is null or s.current_period_end > now())

    union all
    select 2, 'trial', s.plan_code, s.id, s.status, s.current_period_end, s.trial_ends_at,
           null::timestamptz, s.updated_at, s.created_at
    from public.subscriptions s
    where s.company_id = p_company_id
      and s.status = 'trialing'
      and s.trial_starts_at <= now()
      and s.trial_ends_at > now()

    union all
    select 3, 'grace', s.plan_code, s.id, s.status, s.current_period_end, s.trial_ends_at,
           coalesce(s.current_period_end, s.updated_at) + make_interval(days => pol.grace_days),
           s.updated_at, s.created_at
    from public.subscriptions s cross join pol
    where s.company_id = p_company_id
      and s.status = 'past_due'
      and pol.grace_days > 0
      and coalesce(s.current_period_end, s.updated_at) + make_interval(days => pol.grace_days) > now()

    union all
    select 4, 'paid', c.plan, null::uuid, null::text, null::timestamptz, null::timestamptz,
           null::timestamptz, c.updated_at, c.created_at
    from public.companies c
    where c.id = p_company_id
      and c.plan in ('basic', 'pro', 'lifetime')

    union all
    select 5,
           case when pol.free_on then 'free' else 'none' end,
           case when pol.free_on then pol.free_plan end,
           null::uuid, null::text, null::timestamptz, null::timestamptz, null::timestamptz,
           now(), now()
    from pol
  )
  select lvl, pc, sid, st, cpe, tea, gea
  from cand
  order by prio, upd desc, cre desc
  limit 1;
$$;

revoke execute on function public.shinka_company_billing_state(uuid) from public, anon, authenticated;
grant  execute on function public.shinka_company_billing_state(uuid) to service_role;

-- 3) Puerta de acceso (usada por las políticas RLS) ------------------
create or replace function public.shinka_company_has_product_access(p_company_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select
    (select auth.uid()) is not null
    and exists (
      select 1
      from public.company_members cm
      join public.companies c on c.id = cm.company_id
      where cm.company_id = p_company_id
        and cm.user_id = (select auth.uid())
        and c.status = 'active'
    )
    and (
      exists (
        select 1 from public.shinka_company_billing_state(p_company_id) b
        where b.level <> 'none'
      )
      or exists (
        select 1
        from public.developer_plan_sessions dps
        join public.platform_developers pd
          on pd.user_id = dps.developer_user_id
         and pd.is_active = true
        join public.company_members cm
          on cm.company_id = dps.company_id
         and cm.user_id = dps.developer_user_id
         and cm.role = 'owner'
        where dps.company_id = p_company_id
          and dps.developer_user_id = (select auth.uid())
          and dps.expires_at > now()
      )
    );
$$;

-- 3b) Plan efectivo --------------------------------------------------
create or replace function public.get_effective_company_plan_code(p_company_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_plan_code text;
begin
  perform public.shinka_assert_company_admin_aal2(p_company_id);

  if v_user_id is null then
    return null;
  end if;

  if not exists (
    select 1 from public.company_members cm
    where cm.company_id = p_company_id and cm.user_id = v_user_id
  ) then
    raise exception 'No perteneces a esta empresa.';
  end if;

  -- Las simulaciones de plataforma siguen funcionando sin tocar la facturación.
  select s.simulated_plan_code into v_plan_code
  from public.developer_plan_sessions s
  where s.company_id = p_company_id
    and s.developer_user_id = v_user_id
    and s.expires_at > now()
    and exists (
      select 1 from public.platform_developers d
      where d.user_id = v_user_id and d.is_active = true
    )
    and exists (
      select 1 from public.company_members cm
      where cm.company_id = p_company_id
        and cm.user_id = v_user_id
        and cm.role = 'owner'
    )
  limit 1;

  if v_plan_code is not null then
    select pc.plan_code into v_plan_code
    from public.plan_catalog pc
    where lower(pc.plan_code) = lower(v_plan_code)
      and pc.is_active = true
    limit 1;
    return v_plan_code;
  end if;

  -- Una empresa suspendida o cerrada no tiene plan efectivo.
  if not exists (
    select 1 from public.companies c
    where c.id = p_company_id and c.status = 'active'
  ) then
    return null;
  end if;

  select b.plan_code into v_plan_code
  from public.shinka_company_billing_state(p_company_id) b;

  return v_plan_code;
end;
$$;

-- 3c) Estado de suscripción para la interfaz -------------------------
-- Conserva las claves anteriores (has_access, status, plan_code,
-- plan_name, trial_starts_at, trial_ends_at, current_period_end,
-- days_remaining) y añade las nuevas sin quitar ninguna.
create or replace function public.shinka_get_company_subscription_status(p_company_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_subscription public.subscriptions%rowtype;
  v_company public.companies%rowtype;
  v_state record;
  v_plan_name text;
  v_effective_name text;
  v_role text;
  v_is_developer boolean := false;
  v_has_access boolean := false;
  v_display_status text;
  v_days_remaining integer := 0;
begin
  if v_user_id is null then
    raise exception 'Debes iniciar sesión.';
  end if;

  select cm.role into v_role
  from public.company_members cm
  where cm.company_id = p_company_id and cm.user_id = v_user_id;

  if v_role is null then
    raise exception 'No perteneces a esta empresa.';
  end if;

  perform public.shinka_assert_company_admin_aal2(p_company_id);

  select c.* into v_company from public.companies c where c.id = p_company_id;
  if not found then
    raise exception 'La empresa no existe.';
  end if;

  select s.* into v_subscription
  from public.subscriptions s
  where s.company_id = p_company_id
  order by
    case when s.status = 'active' then 0 when s.status = 'trialing' then 1 else 2 end,
    s.updated_at desc,
    s.created_at desc
  limit 1;

  select b.* into v_state from public.shinka_company_billing_state(p_company_id) b;

  select exists (
    select 1
    from public.developer_plan_sessions dps
    join public.platform_developers pd
      on pd.user_id = dps.developer_user_id and pd.is_active = true
    join public.company_members cm
      on cm.company_id = dps.company_id
     and cm.user_id = dps.developer_user_id
     and cm.role = 'owner'
    where dps.company_id = p_company_id
      and dps.developer_user_id = v_user_id
      and dps.expires_at > now()
  ) into v_is_developer;

  if v_subscription.id is not null then
    select pc.display_name into v_plan_name
    from public.plan_catalog pc where pc.plan_code = v_subscription.plan_code;

    if v_subscription.status = 'trialing' and v_subscription.trial_ends_at > now() then
      v_days_remaining := greatest(
        0,
        ceil(extract(epoch from (v_subscription.trial_ends_at - now())) / 86400)::integer
      );
    end if;
  end if;

  v_has_access := (v_company.status = 'active' and v_state.level <> 'none') or v_is_developer;

  v_display_status := case
    when v_is_developer then 'developer'
    when v_subscription.id is null and v_has_access then 'legacy_active'
    when v_subscription.status = 'trialing'
         and coalesce(v_subscription.trial_ends_at, '-infinity'::timestamptz) <= now() then 'expired'
    when v_subscription.id is null then 'missing'
    else v_subscription.status
  end;

  select pc.display_name into v_effective_name
  from public.plan_catalog pc where pc.plan_code = v_state.plan_code;

  return jsonb_build_object(
    -- claves históricas (no cambiar)
    'has_access',         v_has_access,
    'status',             v_display_status,
    'plan_code',          coalesce(v_subscription.plan_code, nullif(v_company.plan, 'trial')),
    'plan_name',          coalesce(v_plan_name, case when v_company.plan in ('basic', 'pro', 'lifetime') then upper(v_company.plan) end),
    'trial_starts_at',    v_subscription.trial_starts_at,
    'trial_ends_at',      v_subscription.trial_ends_at,
    'current_period_end', v_subscription.current_period_end,
    'days_remaining',     v_days_remaining,
    -- claves nuevas de SHINKA 2.0
    'access_level',          case when v_is_developer then 'developer' else v_state.level end,
    'effective_plan_code',   v_state.plan_code,
    'effective_plan_name',   v_effective_name,
    'grace_ends_at',         v_state.grace_ends_at,
    'free_tier_enabled',     coalesce(public.shinka_policy_bool('free_tier_enabled', false), false),
    'billing_interval',      v_subscription.billing_interval,
    'unit_amount_cents',     v_subscription.unit_amount_cents,
    'currency',              v_subscription.currency,
    'cancel_at_period_end',  coalesce(v_subscription.cancel_at_period_end, false),
    'provider',              v_subscription.provider,
    'provider_environment',  v_subscription.provider_environment,
    'pending_plan_code',     v_subscription.paypal_pending_plan_code,
    'viewer_role',           v_role,
    'company_status',        v_company.status
  );
end;
$$;

-- 4) La prueba lee su duración y su plan de la política ---------------
create or replace function public.shinka_start_company_trial()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_started_at timestamptz := coalesce(new.created_at, now());
  v_days integer := greatest(0, coalesce(public.shinka_policy_int('trial_days', 7), 7));
  v_plan text := coalesce(nullif(public.shinka_policy_text('trial_plan_code'), ''), 'core');
  v_price integer;
  v_currency text;
begin
  -- Sin prueba: la empresa nace sin suscripción y queda en el plan gratuito
  -- si free_tier_enabled = true.
  if v_days = 0 then
    return new;
  end if;

  select pc.monthly_price_cents, pc.currency
    into v_price, v_currency
  from public.plan_catalog pc
  where pc.plan_code = v_plan
    and pc.is_active = true;

  if v_price is null then
    raise exception 'No se puede iniciar la prueba: el plan % no está publicado.', upper(v_plan);
  end if;

  insert into public.subscriptions (
    company_id, plan_code, provider, status, billing_interval, currency,
    unit_amount_cents, current_period_start, current_period_end,
    trial_starts_at, trial_ends_at, cancel_at_period_end, created_at, updated_at
  ) values (
    new.id, v_plan, 'shinka_free_trial', 'trialing', 'month', v_currency,
    v_price, v_started_at, v_started_at + make_interval(days => v_days),
    v_started_at, v_started_at + make_interval(days => v_days), false, now(), now()
  );

  return new;
end;
$$;

-- 5) Autoprueba --------------------------------------------------------
-- Se ejecuta dentro de una subtransacción que SIEMPRE se revierte: no deja
-- datos. Si cualquier comprobación falla, la migración completa se cancela.
do $m1_selftest$
declare
  v_owner uuid := gen_random_uuid();
  v_other uuid := gen_random_uuid();
  v_co    uuid;
  v_co2   uuid;
  v_co3   uuid;
  v_j     jsonb;
  v_n     integer;
begin
  begin
    insert into auth.users (id, email, aud, role, email_confirmed_at)
    values (v_owner, 'm1-owner-' || v_owner || '@selftest.invalid', 'authenticated', 'authenticated', now()),
           (v_other, 'm1-other-' || v_other || '@selftest.invalid', 'authenticated', 'authenticated', now());

    perform set_config('request.jwt.claims',
      jsonb_build_object('sub', v_owner, 'role', 'authenticated', 'aal', 'aal1')::text, true);

    -- 5.1 Alta de empresa: prueba inicial según la política vigente (7 días, CORE)
    v_co := public.create_company('Autoprueba M1', 'USD');
    select count(*) into v_n from public.subscriptions
     where company_id = v_co and plan_code = 'core' and status = 'trialing'
       and trial_ends_at - trial_starts_at = interval '7 days';
    if v_n <> 1 then
      raise exception 'M1 autoprueba: la prueba inicial debería ser CORE/7 días (filas=%).', v_n;
    end if;

    v_j := public.shinka_get_company_subscription_status(v_co);
    if not (v_j->>'has_access')::boolean or v_j->>'status' <> 'trialing' or v_j->>'access_level' <> 'trial'
       or v_j->>'effective_plan_code' <> 'core' or (v_j->>'days_remaining')::int <> 7 then
      raise exception 'M1 autoprueba: estado en prueba incorrecto: %', v_j;
    end if;
    if public.get_effective_company_plan_code(v_co) <> 'core' then
      raise exception 'M1 autoprueba: el plan efectivo en prueba debería ser core.';
    end if;

    -- RLS durante la prueba: el propietario escribe y lee
    execute 'set local role authenticated';
    insert into public.customers (company_id, name) values (v_co, 'Cliente de autoprueba');
    select count(*) into v_n from public.customers where company_id = v_co;
    execute 'reset role';
    if v_n <> 1 then
      raise exception 'M1 autoprueba: con prueba vigente el propietario debe poder usar sus datos (filas=%).', v_n;
    end if;

    -- 5.2 Prueba vencida y plan gratuito deshabilitado: bloqueo (igual que hoy)
    update public.subscriptions
       set trial_starts_at = now() - interval '8 days', trial_ends_at = now() - interval '1 day',
           current_period_start = now() - interval '8 days', current_period_end = now() - interval '1 day'
     where company_id = v_co;
    v_j := public.shinka_get_company_subscription_status(v_co);
    if (v_j->>'has_access')::boolean or v_j->>'access_level' <> 'none' or v_j->>'status' <> 'expired' then
      raise exception 'M1 autoprueba: prueba vencida sin plan gratuito debe quedar sin acceso: %', v_j;
    end if;
    if public.get_effective_company_plan_code(v_co) is not null then
      raise exception 'M1 autoprueba: sin acceso no debe existir plan efectivo.';
    end if;
    execute 'set local role authenticated';
    select count(*) into v_n from public.customers where company_id = v_co;
    execute 'reset role';
    if v_n <> 0 then
      raise exception 'M1 autoprueba: RLS debía ocultar los datos tras el vencimiento (filas=%).', v_n;
    end if;
    begin
      execute 'set local role authenticated';
      insert into public.customers (company_id, name) values (v_co, 'No debe entrar');
      execute 'reset role';
      raise exception 'M1 autoprueba: la inserción debía bloquearse por RLS.';
    exception when insufficient_privilege then
      null; -- esperado
    end;

    -- 5.3 Plan gratuito habilitado: la empresa conserva acceso con el plan free
    update public.billing_policy set value = 'true'::jsonb where key = 'free_tier_enabled';
    v_j := public.shinka_get_company_subscription_status(v_co);
    if not (v_j->>'has_access')::boolean or v_j->>'access_level' <> 'free' or v_j->>'effective_plan_code' <> 'free' then
      raise exception 'M1 autoprueba: con free_tier_enabled debe quedar en plan free: %', v_j;
    end if;
    execute 'set local role authenticated';
    select count(*) into v_n from public.customers where company_id = v_co;
    execute 'reset role';
    if v_n <> 1 then
      raise exception 'M1 autoprueba: con plan gratuito el propietario debe ver sus datos (filas=%).', v_n;
    end if;
    update public.billing_policy set value = 'false'::jsonb where key = 'free_tier_enabled';

    -- 5.4 Gracia tras cobro fallido
    update public.billing_policy set value = '5'::jsonb where key = 'grace_days';
    update public.subscriptions
       set status = 'past_due', provider = 'paypal', provider_environment = 'sandbox',
           provider_subscription_id = 'I-SELFTEST',
           current_period_start = now() - interval '32 days', current_period_end = now() - interval '2 days'
     where company_id = v_co;
    v_j := public.shinka_get_company_subscription_status(v_co);
    if not (v_j->>'has_access')::boolean or v_j->>'access_level' <> 'grace' or v_j->>'effective_plan_code' <> 'core' then
      raise exception 'M1 autoprueba: past_due dentro de la gracia debe conservar acceso: %', v_j;
    end if;
    update public.subscriptions set current_period_end = now() - interval '6 days',
           current_period_start = now() - interval '36 days' where company_id = v_co;
    v_j := public.shinka_get_company_subscription_status(v_co);
    if (v_j->>'has_access')::boolean or v_j->>'access_level' <> 'none' then
      raise exception 'M1 autoprueba: past_due fuera de la gracia no debe tener acceso: %', v_j;
    end if;
    update public.billing_policy set value = '0'::jsonb where key = 'grace_days';
    update public.subscriptions set current_period_end = now() - interval '2 days',
           current_period_start = now() - interval '32 days' where company_id = v_co;
    v_j := public.shinka_get_company_subscription_status(v_co);
    if (v_j->>'has_access')::boolean then
      raise exception 'M1 autoprueba: con grace_days=0 past_due no debe tener acceso: %', v_j;
    end if;

    -- 5.5 Suscripción activa vigente / vencida
    update public.subscriptions
       set status = 'active', current_period_start = now() - interval '20 days', current_period_end = now() + interval '10 days'
     where company_id = v_co;
    v_j := public.shinka_get_company_subscription_status(v_co);
    if not (v_j->>'has_access')::boolean or v_j->>'access_level' <> 'paid' or v_j->>'status' <> 'active' then
      raise exception 'M1 autoprueba: suscripción activa vigente debe ser paid: %', v_j;
    end if;
    update public.subscriptions
       set current_period_start = now() - interval '40 days', current_period_end = now() - interval '1 day'
     where company_id = v_co;
    v_j := public.shinka_get_company_subscription_status(v_co);
    if (v_j->>'has_access')::boolean then
      raise exception 'M1 autoprueba: suscripción activa con periodo vencido no debe tener acceso: %', v_j;
    end if;

    -- 5.6 Empresa suspendida: sin acceso ni plan efectivo aunque haya suscripción
    update public.subscriptions
       set current_period_start = now() - interval '20 days', current_period_end = now() + interval '10 days'
     where company_id = v_co;
    update public.companies set status = 'suspended' where id = v_co;
    v_j := public.shinka_get_company_subscription_status(v_co);
    if (v_j->>'has_access')::boolean or public.get_effective_company_plan_code(v_co) is not null then
      raise exception 'M1 autoprueba: empresa suspendida no debe tener acceso: %', v_j;
    end if;
    update public.companies set status = 'active' where id = v_co;

    -- 5.7 Suscripción cancelada y sin plan heredado: sin acceso
    update public.subscriptions set status = 'canceled', canceled_at = now() where company_id = v_co;
    v_j := public.shinka_get_company_subscription_status(v_co);
    if (v_j->>'has_access')::boolean or v_j->>'access_level' <> 'none' or v_j->>'status' <> 'canceled' then
      raise exception 'M1 autoprueba: suscripción cancelada sin plan heredado no debe tener acceso: %', v_j;
    end if;

    -- 5.8 Un no miembro no consulta ni accede
    perform set_config('request.jwt.claims',
      jsonb_build_object('sub', v_other, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    if public.shinka_company_has_product_access(v_co) then
      raise exception 'M1 autoprueba: un no miembro no debe tener acceso a la empresa.';
    end if;
    begin
      perform public.shinka_get_company_subscription_status(v_co);
      raise exception 'M1 autoprueba: un no miembro no debe consultar el estado.';
    exception when others then
      if sqlerrm <> 'No perteneces a esta empresa.' then raise; end if;
    end;

    -- 5.9 La prueba lee la política (14 días FLOW; 0 días = sin prueba)
    perform set_config('request.jwt.claims',
      jsonb_build_object('sub', v_owner, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    update public.billing_policy set value = '14'::jsonb    where key = 'trial_days';
    update public.billing_policy set value = '"flow"'::jsonb where key = 'trial_plan_code';
    v_co2 := public.create_company('Autoprueba M1 b', 'USD');
    select count(*) into v_n from public.subscriptions
     where company_id = v_co2 and plan_code = 'flow' and status = 'trialing'
       and trial_ends_at - trial_starts_at = interval '14 days';
    if v_n <> 1 then
      raise exception 'M1 autoprueba: la prueba por política debería ser FLOW/14 días (filas=%).', v_n;
    end if;
    update public.billing_policy set value = '0'::jsonb where key = 'trial_days';
    v_co3 := public.create_company('Autoprueba M1 c', 'USD');
    select count(*) into v_n from public.subscriptions where company_id = v_co3;
    if v_n <> 0 then
      raise exception 'M1 autoprueba: con trial_days=0 no debe crearse suscripción (filas=%).', v_n;
    end if;
    v_j := public.shinka_get_company_subscription_status(v_co3);
    if (v_j->>'has_access')::boolean or v_j->>'status' <> 'missing' then
      raise exception 'M1 autoprueba: empresa sin suscripción ni plan heredado no debe tener acceso: %', v_j;
    end if;

    -- 5.9b Plan heredado (basic/pro/lifetime) sin filas de suscripción
    update public.companies set plan = 'lifetime' where id = v_co3;
    v_j := public.shinka_get_company_subscription_status(v_co3);
    if not (v_j->>'has_access')::boolean or v_j->>'status' <> 'legacy_active' or v_j->>'access_level' <> 'paid' then
      raise exception 'M1 autoprueba: plan heredado debe conservar acceso: %', v_j;
    end if;

    -- 5.10 Privilegios de ejecución
    if has_function_privilege('anon', 'public.shinka_company_billing_state(uuid)', 'execute')
       or has_function_privilege('authenticated', 'public.shinka_company_billing_state(uuid)', 'execute')
       or has_function_privilege('authenticated', 'public.shinka_policy_int(text,integer)', 'execute')
       or has_function_privilege('anon', 'public.shinka_policy_text(text)', 'execute') then
      raise exception 'M1 autoprueba: las funciones internas no deben ser ejecutables por clientes.';
    end if;
    if not has_function_privilege('anon', 'public.shinka_public_billing_policy()', 'execute')
       or jsonb_typeof(public.shinka_public_billing_policy()->'free_tier_enabled') <> 'boolean' then
      raise exception 'M1 autoprueba: la política pública debe ser legible por anon.';
    end if;

    raise exception 'SHINKA_SELFTEST_OK';
  exception when others then
    if sqlerrm <> 'SHINKA_SELFTEST_OK' then
      raise;
    end if;
  end;
end
$m1_selftest$;

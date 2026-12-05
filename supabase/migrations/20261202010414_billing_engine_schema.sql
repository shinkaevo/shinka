-- =====================================================================
-- SHINKA 2.0 · M3a · Motor de facturación: esquema, libro de pagos y eventos
-- ---------------------------------------------------------------------
-- Aditiva y reversible (rollback en _rollback/…_billing_engine_schema_down.sql).
-- No cambia el acceso de ninguna empresa ni el comportamiento actual de las
-- funciones desplegadas: solo añade columnas nulas/por defecto, amplía los
-- estados permitidos de `billing_events` y crea objetos nuevos.
--
--  1. billing_events: entorno, recurso, intentos, huella del cuerpo y nuevos
--     estados (processing, ignored, rejected).
--  2. subscriptions / company_ai_subscriptions: versión de catálogo, estado
--     del proveedor, próxima fecha de cobro, último pago, suspensión.
--  3. subscription_payments: libro de pagos (idempotente por ID de venta).
--  4. RPC solo-servicio: billing_event_begin / billing_event_fail.
-- Diseño completo en docs/spec/07-billing-engine.md
-- =====================================================================

-- 1) billing_events ----------------------------------------------------
alter table public.billing_events
  add column if not exists environment text,
  add column if not exists resource_type text,
  add column if not exists resource_id text,
  add column if not exists attempts integer not null default 0,
  add column if not exists last_attempt_at timestamptz,
  add column if not exists payload_sha256 text,
  add column if not exists signature_verified boolean not null default false;

alter table public.billing_events drop constraint if exists billing_events_processing_status_check;
alter table public.billing_events add constraint billing_events_processing_status_check
  check (processing_status in ('received', 'processing', 'processed', 'ignored', 'rejected', 'failed'));
alter table public.billing_events add constraint billing_events_environment_check
  check (environment is null or environment in ('sandbox', 'live'));

create index if not exists billing_events_status_received_idx
  on public.billing_events (processing_status, received_at desc);
create index if not exists billing_events_resource_idx
  on public.billing_events (environment, resource_id);

-- 2) Suscripciones: estado verificado del proveedor ----------------------
alter table public.subscriptions
  add column if not exists plan_version_id uuid references public.billing_plan_versions (id),
  add column if not exists pending_plan_version_id uuid references public.billing_plan_versions (id),
  add column if not exists provider_plan_id text,
  add column if not exists provider_status text,
  add column if not exists provider_status_synced_at timestamptz,
  add column if not exists provider_updated_at timestamptz,
  add column if not exists next_billing_time timestamptz,
  add column if not exists last_payment_at timestamptz,
  add column if not exists last_payment_amount_cents integer,
  add column if not exists last_payment_currency text,
  add column if not exists suspended_at timestamptz;

alter table public.company_ai_subscriptions
  add column if not exists plan_version_id uuid references public.billing_plan_versions (id),
  add column if not exists pending_plan_version_id uuid references public.billing_plan_versions (id),
  add column if not exists provider_plan_id text,
  add column if not exists provider_status text,
  add column if not exists provider_status_synced_at timestamptz,
  add column if not exists provider_updated_at timestamptz,
  add column if not exists next_billing_time timestamptz,
  add column if not exists last_payment_at timestamptz,
  add column if not exists last_payment_amount_cents integer,
  add column if not exists last_payment_currency text,
  add column if not exists suspended_at timestamptz;

alter table public.subscriptions add constraint subscriptions_provider_status_check
  check (provider_status is null or provider_status ~ '^[A-Z_]{3,30}$');
alter table public.company_ai_subscriptions add constraint company_ai_subscriptions_provider_status_check
  check (provider_status is null or provider_status ~ '^[A-Z_]{3,30}$');

-- Un ID de suscripción de PayPal pertenece a una sola fila de IA y entorno
create unique index if not exists company_ai_subscriptions_provider_sub_unique
  on public.company_ai_subscriptions (provider, provider_environment, provider_subscription_id)
  where provider is not null and provider_subscription_id is not null;

-- 3) Libro de pagos ------------------------------------------------------
create table if not exists public.subscription_payments (
  id                       uuid primary key default gen_random_uuid(),
  company_id               uuid not null references public.companies (id) on delete restrict,
  subscription_kind        text not null check (subscription_kind in ('core', 'ai')),
  subscription_ref         uuid,
  provider                 text not null default 'paypal' check (provider = 'paypal'),
  environment              text not null check (environment in ('sandbox', 'live')),
  provider_subscription_id text not null,
  provider_payment_id      text not null,
  plan_version_id          uuid references public.billing_plan_versions (id),
  plan_code                text,
  status                   text not null check (status in
    ('pending', 'completed', 'denied', 'refunded', 'partially_refunded', 'reversed', 'mismatch')),
  gross_amount_cents       integer check (gross_amount_cents is null or gross_amount_cents >= 0),
  refunded_amount_cents    integer check (refunded_amount_cents is null or refunded_amount_cents >= 0),
  fee_amount_cents         integer check (fee_amount_cents is null or fee_amount_cents >= 0),
  currency                 text not null check (currency ~ '^[A-Z]{3}$'),
  paid_at                  timestamptz,
  billing_event_id         uuid references public.billing_events (id) on delete set null,
  note                     text,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  constraint subscription_payments_provider_payment_unique
    unique (provider, environment, provider_payment_id)
);
create index if not exists subscription_payments_company_paid_idx
  on public.subscription_payments (company_id, paid_at desc);
create index if not exists subscription_payments_subscription_idx
  on public.subscription_payments (environment, provider_subscription_id);

alter table public.subscription_payments enable row level security;
revoke all on table public.subscription_payments from anon, authenticated;
grant select on table public.subscription_payments to authenticated;

create policy subscription_payments_select_admin on public.subscription_payments
  for select to authenticated using (public.is_company_admin(company_id));
create policy shinka_aal2_for_privileged on public.subscription_payments
  as restrictive for all to authenticated
  using (public.shinka_company_mfa_access_allowed(company_id))
  with check (public.shinka_company_mfa_access_allowed(company_id));

-- 4) Eventos: alta idempotente y registro de fallos ------------------------
create or replace function public.billing_event_begin(
  p_environment text, p_event_id text, p_event_type text,
  p_resource_type text, p_resource_id text, p_payload jsonb, p_payload_sha256 text)
returns jsonb
language plpgsql security definer set search_path = ''
as $fn$
declare
  v_row  public.billing_events%rowtype;
  v_body jsonb;
begin
  if p_environment is null or p_environment not in ('sandbox', 'live') then
    raise exception 'invalid_input' using hint = 'Entorno no válido.';
  end if;
  if coalesce(p_event_id, '') = '' or length(p_event_id) > 200 then
    raise exception 'invalid_input' using hint = 'Identificador de evento no válido.';
  end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'invalid_input' using hint = 'Cuerpo de evento no válido.';
  end if;

  -- Minimización de datos personales: no se guarda quién paga, solo el hecho
  v_body := (p_payload #- '{resource,subscriber}') #- '{resource,payer}';

  insert into public.billing_events
    (provider, provider_event_id, event_type, processing_status, event_payload,
     environment, resource_type, resource_id, attempts, last_attempt_at,
     payload_sha256, signature_verified)
  values
    ('paypal', p_event_id, left(coalesce(nullif(p_event_type, ''), 'unknown'), 120), 'processing', v_body,
     p_environment, left(p_resource_type, 80), left(p_resource_id, 200), 1, now(),
     left(p_payload_sha256, 128), true)
  on conflict (provider, provider_event_id) do nothing
  returning * into v_row;

  if found then
    return jsonb_build_object('state', 'new', 'event_row_id', v_row.id,
                              'attempts', 1, 'processing_status', 'processing');
  end if;

  select * into v_row from public.billing_events
   where provider = 'paypal' and provider_event_id = p_event_id for update;

  if v_row.processing_status in ('processed', 'ignored', 'rejected') then
    return jsonb_build_object('state', 'duplicate', 'event_row_id', v_row.id,
                              'attempts', v_row.attempts, 'processing_status', v_row.processing_status);
  end if;
  if v_row.processing_status = 'processing' and v_row.last_attempt_at > now() - interval '2 minutes' then
    return jsonb_build_object('state', 'in_progress', 'event_row_id', v_row.id,
                              'attempts', v_row.attempts, 'processing_status', v_row.processing_status);
  end if;

  update public.billing_events
     set processing_status = 'processing',
         attempts = attempts + 1,
         last_attempt_at = now(),
         error_message = null,
         environment = coalesce(environment, p_environment),
         signature_verified = true
   where id = v_row.id
  returning * into v_row;
  return jsonb_build_object('state', 'retry', 'event_row_id', v_row.id,
                            'attempts', v_row.attempts, 'processing_status', 'processing');
end
$fn$;

create or replace function public.billing_event_fail(p_event_row_id uuid, p_error text)
returns void
language sql security definer set search_path = ''
as $fn$
  update public.billing_events
     set processing_status = 'failed',
         error_message = left(coalesce(nullif(p_error, ''), 'error'), 500),
         processed_at = null
   where id = p_event_row_id
     and processing_status in ('received', 'processing', 'failed');
$fn$;

revoke all on function public.billing_event_begin(text, text, text, text, text, jsonb, text) from public, anon, authenticated;
revoke all on function public.billing_event_fail(uuid, text) from public, anon, authenticated;
grant execute on function public.billing_event_begin(text, text, text, text, text, jsonb, text) to service_role;
grant execute on function public.billing_event_fail(uuid, text) to service_role;

-- 5) Autoprueba: se revierte siempre; si algo falla se cancela toda la migración
do $m3a_selftest$
declare
  v_j  jsonb;
  v_id uuid;
  v_body constant jsonb := '{"id":"WH-X","resource":{"id":"I-SELFTEST","plan_id":"P-1","subscriber":{"email_address":"x@y.z"},"payer":{"a":1}}}'::jsonb;
begin
  begin
    v_j := public.billing_event_begin('sandbox', 'WH-SELFTEST-1', 'BILLING.SUBSCRIPTION.ACTIVATED', 'subscription', 'I-SELFTEST', v_body, 'abc');
    if v_j->>'state' <> 'new' then raise exception 'M3a autoprueba: alta nueva esperada: %', v_j; end if;
    v_id := (v_j->>'event_row_id')::uuid;
    if exists (select 1 from public.billing_events
                where id = v_id and (event_payload #> '{resource,subscriber}') is not null) then
      raise exception 'M3a autoprueba: los datos del pagador no deben guardarse.';
    end if;
    if not exists (select 1 from public.billing_events
                    where id = v_id and event_payload #>> '{resource,plan_id}' = 'P-1') then
      raise exception 'M3a autoprueba: el resto del cuerpo debe conservarse.';
    end if;

    v_j := public.billing_event_begin('sandbox', 'WH-SELFTEST-1', 'BILLING.SUBSCRIPTION.ACTIVATED', 'subscription', 'I-SELFTEST', v_body, 'abc');
    if v_j->>'state' <> 'in_progress' then raise exception 'M3a autoprueba: se esperaba in_progress: %', v_j; end if;

    perform public.billing_event_fail(v_id, 'fallo simulado');
    if (select processing_status from public.billing_events where id = v_id) <> 'failed' then
      raise exception 'M3a autoprueba: el evento debía quedar failed.';
    end if;

    v_j := public.billing_event_begin('sandbox', 'WH-SELFTEST-1', 'BILLING.SUBSCRIPTION.ACTIVATED', 'subscription', 'I-SELFTEST', v_body, 'abc');
    if v_j->>'state' <> 'retry' or (v_j->>'attempts')::int <> 2 then
      raise exception 'M3a autoprueba: se esperaba retry con 2 intentos: %', v_j;
    end if;

    update public.billing_events set processing_status = 'processed', processed_at = now() where id = v_id;
    v_j := public.billing_event_begin('sandbox', 'WH-SELFTEST-1', 'BILLING.SUBSCRIPTION.ACTIVATED', 'subscription', 'I-SELFTEST', v_body, 'abc');
    if v_j->>'state' <> 'duplicate' then raise exception 'M3a autoprueba: se esperaba duplicate: %', v_j; end if;

    perform public.billing_event_fail(v_id, 'no debe degradar');
    if (select processing_status from public.billing_events where id = v_id) <> 'processed' then
      raise exception 'M3a autoprueba: un evento procesado no puede volver a failed.';
    end if;

    begin
      perform public.billing_event_begin('prod', 'WH-SELFTEST-2', 'X', 'x', 'x', v_body, 'abc');
      raise exception 'M3a autoprueba: un entorno inválido debía rechazarse.';
    exception when others then
      if sqlerrm <> 'invalid_input' then raise; end if;
    end;

    if has_function_privilege('anon', 'public.billing_event_begin(text,text,text,text,text,jsonb,text)', 'execute')
       or has_function_privilege('authenticated', 'public.billing_event_begin(text,text,text,text,text,jsonb,text)', 'execute')
       or not has_function_privilege('service_role', 'public.billing_event_begin(text,text,text,text,text,jsonb,text)', 'execute') then
      raise exception 'M3a autoprueba: billing_event_begin solo puede ejecutarlo service_role.';
    end if;
    if not (select relrowsecurity from pg_class where oid = 'public.subscription_payments'::regclass) then
      raise exception 'M3a autoprueba: subscription_payments debe tener RLS.';
    end if;
    begin
      execute 'set local role anon';
      perform 1 from public.subscription_payments limit 1;
      execute 'reset role';
      raise exception 'M3a autoprueba: anon no debe leer el libro de pagos.';
    exception when insufficient_privilege then null; end;

    raise exception 'SHINKA_SELFTEST_OK';
  exception when others then
    if sqlerrm <> 'SHINKA_SELFTEST_OK' then raise; end if;
  end;
end
$m3a_selftest$;

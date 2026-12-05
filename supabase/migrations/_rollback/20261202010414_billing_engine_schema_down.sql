-- Rollback de M3a (billing_engine_schema). Ejecutar solo en emergencia.
-- · No elimina el libro de pagos si contiene registros financieros.
-- · Las columnas añadidas contienen metadatos derivados de PayPal (se pueden
--   reconstruir con una sincronización); se eliminan al revertir.
do $rb$
begin
  if to_regclass('public.subscription_payments') is not null
     and exists (select 1 from public.subscription_payments) then
    raise exception 'subscription_payments contiene registros financieros: no se elimina. Exporta y revisa antes de revertir.';
  end if;
end
$rb$;

drop function if exists public.billing_event_fail(uuid, text);
drop function if exists public.billing_event_begin(text, text, text, text, text, jsonb, text);
drop table if exists public.subscription_payments;
drop index if exists public.company_ai_subscriptions_provider_sub_unique;

alter table public.subscriptions drop constraint if exists subscriptions_provider_status_check;
alter table public.company_ai_subscriptions drop constraint if exists company_ai_subscriptions_provider_status_check;

alter table public.subscriptions
  drop column if exists plan_version_id, drop column if exists pending_plan_version_id,
  drop column if exists provider_plan_id, drop column if exists provider_status,
  drop column if exists provider_status_synced_at, drop column if exists provider_updated_at,
  drop column if exists next_billing_time, drop column if exists last_payment_at,
  drop column if exists last_payment_amount_cents, drop column if exists last_payment_currency,
  drop column if exists suspended_at;
alter table public.company_ai_subscriptions
  drop column if exists plan_version_id, drop column if exists pending_plan_version_id,
  drop column if exists provider_plan_id, drop column if exists provider_status,
  drop column if exists provider_status_synced_at, drop column if exists provider_updated_at,
  drop column if exists next_billing_time, drop column if exists last_payment_at,
  drop column if exists last_payment_amount_cents, drop column if exists last_payment_currency,
  drop column if exists suspended_at;

-- billing_events: devolver los estados nuevos a los originales (la fila y su motivo se conservan)
update public.billing_events set processing_status = case processing_status
    when 'processing' then 'received' when 'ignored' then 'processed' when 'rejected' then 'failed'
    else processing_status end
 where processing_status in ('processing', 'ignored', 'rejected');
alter table public.billing_events drop constraint if exists billing_events_processing_status_check;
alter table public.billing_events add constraint billing_events_processing_status_check
  check (processing_status in ('received', 'processed', 'failed'));
alter table public.billing_events drop constraint if exists billing_events_environment_check;
drop index if exists public.billing_events_status_received_idx;
drop index if exists public.billing_events_resource_idx;
alter table public.billing_events
  drop column if exists environment, drop column if exists resource_type, drop column if exists resource_id,
  drop column if exists attempts, drop column if exists last_attempt_at,
  drop column if exists payload_sha256, drop column if exists signature_verified;

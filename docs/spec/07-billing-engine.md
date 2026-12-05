# SHINKA 2.0 · Motor de facturación (PayPal Subscriptions)

Diseño: **la lógica comercial vive en SQL transaccional** (probada con autopruebas
y transacciones de prueba); las funciones Edge solo (1) autentican, (2) hablan
con PayPal y (3) llaman a estos RPC con hechos verificados. Todos los RPC de
este documento son **solo `service_role`** (no ejecutables por `anon`/`authenticated`).

## 1. Principios
1. El acceso de pago solo cambia a partir de estado **leído de PayPal** (GET de la suscripción) tras un evento firmado o una sincronización pedida por un admin. Nunca por el cliente.
2. Un evento no se marca `processed` si su procesamiento comercial falló: el RPC actualiza la fila de evento **en la misma transacción** que el cambio de estado.
3. Idempotencia: `billing_events` es único por `(provider, provider_event_id)`; los pagos por `(provider, environment, provider_payment_id)`. Reintentos de PayPal, reproceso manual y eventos desordenados convergen al mismo estado porque siempre se aplica la **instantánea actual** de la suscripción.
4. Un pago no activa nada si no se puede **asociar a una suscripción local** (por `provider_subscription_id` + `environment`) y si `custom_id` (`SHINKA|<core|ai>|<company_id>|<plan_code>`) no coincide con la empresa/tipo de esa fila, y si **importe y moneda** no coinciden con el precio esperado del plan.
5. Un pago anterior al `start_time` (adelanto observado en Sandbox: `next_billing_time` < `start_time`) **sí activa**.
6. Nada se borra: cancelar en PayPal ≠ borrar filas; los identificadores se conservan.

## 2. Esquema añadido por M3
```
billing_events (existente) + environment text(sandbox|live), resource_type text, resource_id text,
  attempts int default 0, last_attempt_at timestamptz, payload_sha256 text, signature_verified bool default false
  processing_status ∈ received | processing | processed | ignored | rejected | failed
subscriptions (existente) + plan_version_id uuid, pending_plan_version_id uuid, provider_plan_id text,
  provider_status text, provider_status_synced_at timestamptz, next_billing_time timestamptz,
  last_payment_at timestamptz, last_payment_amount_cents int, last_payment_currency text, suspended_at timestamptz
company_ai_subscriptions (existente) + las mismas columnas (excepto pending_plan_version_id)
subscription_payments (nueva): id, company_id, subscription_kind('core'|'ai'), subscription_ref uuid null,
  provider, environment, provider_subscription_id, provider_payment_id, plan_version_id,
  status ∈ completed|pending|denied|refunded|partially_refunded|reversed|mismatch,
  gross_amount_cents, fee_amount_cents null, currency, paid_at, billing_event_id, raw jsonb, created_at, updated_at
  UNIQUE (provider, environment, provider_payment_id). RLS: SELECT owner/admin de la empresa (+AAL2); sin escritura cliente.
```

## 3. Firmas de los RPC (todos `security definer`, `search_path=''`)

### `billing_event_begin(p_environment text, p_event_id text, p_event_type text, p_resource_type text, p_resource_id text, p_payload jsonb, p_payload_sha256 text) → jsonb`
Llamar **después** de verificar la firma. Inserta o recupera la fila de evento.
`{ state: 'new'|'retry'|'duplicate'|'in_progress', event_row_id: uuid, attempts: int, processing_status: text }`
* `duplicate`: ya `processed|ignored|rejected` → responder 200 sin hacer nada.
* `in_progress`: otro intento procesa (`processing` con < 2 min) → responder 409/503 para que PayPal reintente.
* `new|retry`: continuar. La fila queda en `processing`, `attempts+1`.

### `billing_event_fail(p_event_row_id uuid, p_error text) → void`
Marca `failed` con el mensaje (máx. 500 caracteres; sin secretos ni PII) para que PayPal reintente y el centro de administración lo vea.

### `billing_apply_provider_state(p_environment text, p_event_row_id uuid, p_event_type text, p_snapshot jsonb, p_payment jsonb) → jsonb`
* `p_snapshot`: recurso de suscripción **tal cual** lo devuelve `GET /v1/billing/subscriptions/{id}` (id, plan_id, status, custom_id, billing_info{last_payment, next_billing_time, failed_payments_count, outstanding_balance}, …).
* `p_payment`: `null` o el `resource` del evento `PAYMENT.SALE.*` tal cual (sale; en REFUNDED/REVERSED el `sale_id` identifica la venta original).
* `p_event_row_id` puede ser `null` (sincronización manual sin evento).
* Resultado: `{ result: 'applied'|'ignored'|'rejected'|'not_found', reason: text|null, kind: 'core'|'ai'|null, company_id: uuid|null, local_status: text|null, provider_status: text|null }`
  * `applied` / `ignored` / `rejected`: la fila de evento (si existe) queda `processed` / `ignored` / `rejected` con `company_id`. → HTTP 200.
  * `not_found`: no hay suscripción local con ese id (puede ser carrera con el alta; PayPal reintenta). El evento queda `failed` (`subscription_not_found`). → HTTP 500. Tras 10 intentos y > 24 h pasa a `ignored` (`orphan_subscription`) conservando `company_id` si `custom_id` lo indica, para revisión.
  * `rejected` razones: `custom_id_mismatch`, `unknown_plan`, `kind_mismatch`, `plan_mismatch`, `amount_mismatch`, `currency_mismatch`, `invalid_snapshot`.

### `billing_resolve_checkout(p_user_id uuid, p_aal text, p_company_id uuid, p_kind text, p_plan_code text, p_interval text, p_environment text) → jsonb`
Autoriza y resuelve. `p_user_id` y `p_aal` salen del JWT ya verificado por la función Edge.
Éxito:
```
{ plan_version_id, provider_plan_id, provider_product_id, kind, plan_code, display_name, interval, amount_cents, currency,
  custom_id, start_time: ISO|null, mode: 'create'|'reuse_pending'|'revise',
  current: { status, plan_code, provider_subscription_id, provider_status, approval_url, pending_plan_version_id } }
```
Errores: `raise exception` con `message` = código (`forbidden_role`, `mfa_required`, `environment_forbidden`, `company_inactive`, `no_access`, `invalid_plan`, `invalid_interval`, `plan_not_available`, `already_subscribed`) y `hint` = texto en español.
Reglas: solo `owner`; `sandbox` solo `platform_developers` activos y acepta versiones `draft|active`; `live` solo versiones `active` y (`live_checkout_mode='public'` o operador de producción activo); `kind='ai'` exige acceso de producto; `core` se permite aunque el acceso esté vencido (para poder pagar); `start_time` = fin de la prueba interna si faltan > 1 h, si no `null`.

### `billing_record_checkout(p_user_id uuid, p_company_id uuid, p_kind text, p_plan_version_id uuid, p_environment text, p_mode text, p_provider_subscription_id text, p_approval_url text, p_snapshot jsonb) → jsonb`
Tras crear/revisar en PayPal: guarda `provider='paypal'`, entorno, id de suscripción, URL de aprobación, plan **pendiente** (`paypal_pending_plan_code`, `pending_plan_version_id`) y `provider_status`. No cambia el estado de acceso (la prueba sigue). Registra la acción en `activity_logs`. Devuelve `{ ok: true }`.

### `billing_clear_pending(p_user_id uuid, p_company_id uuid, p_kind text, p_environment text) → jsonb`
Limpia el intento pendiente (tras comprobar en PayPal que ya no está `APPROVAL_PENDING`). `{ cleared: bool }`.

### `billing_register_provider_plan(p_actor uuid, p_plan_version_id uuid, p_environment text, p_product_id text, p_plan_id text, p_provider_status text, p_amount_cents integer, p_currency text) → jsonb`
Registra un plan de PayPal **ya verificado por GET** contra la versión (importe y moneda deben coincidir). Idempotente si es el mismo id; error `plan_already_registered` si la versión ya tiene otro id en ese entorno. `live` exige operador de producción activo. `{ ok: true, id }`.

### `billing_catalog_for_provider(p_catalog_version text) → jsonb`
`[{ plan_version_id, kind, plan_code, display_name, interval, amount_cents, currency, definition_hash, registered:{ sandbox:{product_id,plan_id,verified_at}|null, live:{…}|null } }]`

## 4. Mapeo estado de PayPal → estado local
| `snapshot.status` | Condición | Efecto local |
|---|---|---|
| `APPROVAL_PENDING`/`APPROVED` | — | solo `provider_status`; el acceso no cambia |
| `ACTIVE` | hay pago válido (evento `PAYMENT.SALE.COMPLETED` válido **o** `last_payment` válido) | `status='active'`, plan = plan resuelto desde `plan_id`, periodo = [hora del pago, `next_billing_time`], precio/intervalo del plan, limpia pendientes |
| `ACTIVE` | sin pago aún (primer cobro programado) | solo `provider_status`/`next_billing_time`; la prueba interna sigue |
| `ACTIVE` | `failed_payments_count>0` y saldo pendiente>0 | `past_due` (gracia según política) |
| `SUSPENDED` | `failed_payments_count>0` | `past_due`; si no, `paused`; `suspended_at` |
| `CANCELLED` | estaba `active` con periodo vigente | sigue `active` hasta `current_period_end`; `cancel_at_period_end=true`, `canceled_at` |
| `CANCELLED` | `past_due` | `canceled` |
| `CANCELLED` | nunca pagó (prueba) | la prueba sigue; se limpian los pendientes; `provider_status='CANCELLED'` |
| `EXPIRED` | — | `expired` |

Pagos (`p_payment`): `COMPLETED`→`completed` (valida importe/moneda), `PENDING`→`pending`, `DENIED`→`denied`, `REFUNDED`→`refunded` (no revoca acceso por sí solo), `REVERSED`→`reversed` y la suscripción pasa a `paused` para revisión humana. El estado de un pago nunca retrocede (completed → refunded → reversed).

## 5. Webhook (`billing-webhook?env=…`)
1. `env` ∈ sandbox|live (si no, 400). Leer el cuerpo **sin modificarlo** y las cabeceras `paypal-transmission-id|time|sig`, `paypal-cert-url`, `paypal-auth-algo`.
2. Verificar con `POST /v1/notifications/verify-webhook-signature` usando el `webhook_id` **de ese entorno** (`paypal_environment_configs`) y las credenciales de ese entorno. Si no es `SUCCESS` → 400 (no se guarda nada).
3. `billing_event_begin` (`duplicate` → 200; `in_progress` → 503).
4. Eventos relevantes: `BILLING.SUBSCRIPTION.{CREATED,ACTIVATED,UPDATED,RE-ACTIVATED,SUSPENDED,CANCELLED,EXPIRED,PAYMENT.FAILED}` y `PAYMENT.SALE.{COMPLETED,PENDING,DENIED,REFUNDED,REVERSED}`. Resto: `ignored`.
5. Obtener `subscription_id` (`resource.id` en eventos de suscripción; `resource.billing_agreement_id` en ventas; en REFUNDED/REVERSED consultar la venta/ledger). `GET /v1/billing/subscriptions/{id}`; si PayPal responde 404/5xx → `billing_event_fail` y 500.
6. `billing_apply_provider_state`; mapear `result` a HTTP como arriba. Excepción SQL → `billing_event_fail` + 500.
7. Nunca registrar secretos, tokens ni el cuerpo completo del correo del pagador en logs.

## 6. Reglas de entorno y operadores
* Sandbox: `platform_developers.is_active` (desarrollador, menor de edad) puede crear catálogo y suscripciones de **prueba** en Sandbox.
* Live: `paypal_production_operators.is_active` (titular adulto). El desarrollador **no** crea suscripciones Live, ni planes Live, ni cancela/reembolsa en Live. Cualquier ruta de código que pudiera mutar Live debe exigir operador + confirmación explícita + bandera de política, y está apagada por defecto.

## 7. RPC adicionales (solo `service_role`)
* `billing_authorize_manage(p_user_id uuid, p_aal text, p_company_id uuid, p_kind text, p_action text) → jsonb` — `p_action` ∈ `sync|cancel`. `sync`: owner o admin; `cancel`: solo owner; mismas reglas de MFA y de entorno (en Live mientras `live_checkout_mode='operators_only'` solo operador adulto). Devuelve `{ provider_subscription_id, environment, status, provider_status, role }`. Errores (`message` = código): `forbidden_role`, `mfa_required`, `environment_forbidden`, `company_inactive`, `invalid_input`, `no_subscription`.
* `billing_find_subscription_for_payment(p_environment text, p_sale_id text) → text` — `provider_subscription_id` de una venta ya registrada (para REFUNDED/REVERSED) o `null`.
* `billing_event_get(p_event_row_id uuid) → jsonb` y `billing_event_reopen(p_actor uuid, p_event_row_id uuid) → jsonb` — el segundo exige desarrollador de plataforma (sandbox) u operador de producción (live), solo desde `failed|rejected|ignored`; deja el evento en `processing` (+1 intento) y devuelve `{ event_row_id, environment, event_type, event_payload }`.
* `shinka_admin_overview()`, `shinka_admin_list_billing_events(p_status text, p_limit int)` (M4, ejecutables por `authenticated` con comprobación `is_platform_developer()` dentro).
* Resultado de `billing_apply_provider_state` incluye `retry boolean` (true ⇒ responder 5xx para que PayPal reintente) y `event_status`. Razones de rechazo vigentes: `custom_id_mismatch`, `unknown_plan`, `kind_mismatch`, `amount_mismatch`, `currency_mismatch`, `subscription_mismatch`, `invalid_snapshot`, `invalid_payment_event` (se elimina `plan_mismatch`: el plan vigente es el que PayPal factura).
* Planes antiguos (creados antes de 2.0) quedan registrados como versión histórica `2026-11` (retirada) para que sus suscripciones existentes se reconozcan con su precio real.

# SHINKA 2.0 · Contrato de backend (Supabase + PayPal)

> Fuente de verdad para quien construya frontend o funciones. Todo lo marcado
> **[APLICADO]** ya existe en producción (proyecto `yzictaahfeiiyuulqlui`).
> Lo marcado **[M3]** / **[M4]** se implementa en migraciones posteriores con
> exactamente estas firmas; el código nuevo puede apoyarse en ellas y probarse
> con dobles (fakes) hasta que se apliquen.

## 0. Reglas que no se negocian
1. El navegador solo usa la clave publicable (`sb_publishable_…`) y el JWT del usuario. Nunca `service_role`, secretos de PayPal ni tokens OAuth de PayPal.
2. Precios, planes, roles y entorno **nunca** se aceptan del frontend como verdad: se resuelven en el servidor desde la base de datos.
3. Sandbox y Live están separados en todo (tablas por `environment`, URLs de API, webhooks, credenciales).
4. El acceso de pago solo cambia por eventos/estados verificados del proveedor (webhook con firma o consulta directa a la API de PayPal), nunca por el cliente.
5. Ninguna operación financiera Live (crear suscripciones, aprobar, cobrar, crear/modificar planes o productos, cancelar, reembolsar, retirar fondos) se ejecuta sin autorización expresa del titular adulto. El desarrollador es menor de edad.
6. Errores: nunca devolver trazas ni secretos; mensajes en español claros; códigos estables (ver §5).

## 1. Cliente (navegador)
```js
const SUPABASE_URL = 'https://yzictaahfeiiyuulqlui.supabase.co';
const SUPABASE_PUBLISHABLE_KEY = 'sb_publishable_uvaaGQNtJRrCpvEvcNgM4Q_Vr0iWRED'; // pública por diseño
// <script src="https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4/dist/umd/supabase.min.js">
```
* Autenticación por correo y contraseña; MFA TOTP opcional (si hay factor verificado, owners/admins deben estar en AAL2: la base lo exige).
* `emailRedirectTo` debe ser la **raíz del sitio** (`new URL('../', location.href).href` desde `/app/`). La landing reenvía a `./app/` cualquier URL con `#access_token`, `?code` o `type=` conservando hash y query.
* Funciones Edge: `supabase.functions.invoke(name, { body })` (envía el JWT automáticamente).

## 2. Modelo de datos usado por la app [APLICADO]
Roles de empresa (`company_members.role`): `owner` > `admin` > `manager` > `staff` > `viewer`.

| Tabla | Columnas relevantes | Lectura | Escritura |
|---|---|---|---|
| `companies` | id, name, slug, logo_url, primary_color, accent_color, secondary_color, currency, timezone, plan(legacy), status(active/suspended/closed), appearance jsonb(<4KB) | miembros | UPDATE: owner/admin (RLS). Crear con RPC `create_company`. Renombrar con RPC `update_company_name` |
| `company_members` | company_id, user_id, role | miembros | solo por RPC (ver §3) |
| `profiles` | id, full_name, avatar_url | el propio | UPDATE propio |
| `customers` | id, company_id, name, email, phone, notes | miembros | INSERT/UPDATE/DELETE: owner/admin/manager |
| `leads` | id, company_id, name, email, phone, source, status(`new`…), notes | miembros | owner/admin/manager |
| `services` | id, company_id, name, description, price, currency, active | miembros | owner/admin/manager |
| `orders` | id, company_id, customer_id, service_id, title, description, status(`pending`…), quantity, unit_price, total_amount, currency, due_date | miembros | owner/admin/manager |
| `payments` | id, company_id, order_id, amount, currency, method, status(`completed`…), reference, paid_at | owner/admin/manager/viewer (**staff no ve pagos**) | INSERT/UPDATE: owner/admin/manager; DELETE: owner/admin |
| `activity_logs` | id, company_id, user_id, action, entity_type, entity_id, details jsonb, created_at | miembros | solo backend |
| `subscriptions` | ver §4 | owner/admin | solo backend |
| `company_ai_subscriptions`, `ai_usage`, `ai_conversations`, `ai_messages` | ver §6 | según RLS | ver §6 |
| `plan_catalog`, `plan_entitlements`, `ai_addon_catalog` | catálogo | público (solo activos) | solo backend |

Reglas transversales (RLS restrictiva, ya activa):
* Sin acceso de producto vigente (prueba, suscripción, plan gratuito si está habilitado) **la base devuelve 0 filas y rechaza escrituras** (`42501`). La UI debe tratarlo con pantalla de «plan requerido», no como error genérico.
* Owners/admins con MFA verificado y sesión en AAL1 reciben 0 filas / `42501`: la UI debe pedir el segundo factor (`supabase.auth.mfa.challengeAndVerify`).
* Límites de plan por triggers: al insertar en `customers|leads|services|orders` o `company_members` se lanza `check_violation` (`23514`) con mensaje en español («Tu plan FREE permite hasta 15 clientes.»). La UI debe mostrar el mensaje y ofrecer mejorar de plan.

## 3. RPC de empresa y equipo [APLICADO]
| RPC | Quién | Resultado |
|---|---|---|
| `create_company(p_name, p_currency)` | autenticado | uuid de la empresa; el creador es `owner`; se inicia la prueba según política |
| `update_company_name(p_company_id, p_name)` | owner/admin | text |
| `get_company_members(p_company_id)` | miembro | `{member_user_id, member_role, member_name, member_email}[]` |
| `add_company_member_by_email(p_company_id, p_email, p_role)` | owner/admin | uuid; el correo debe tener cuenta **confirmada** |
| `set_company_member_role(p_company_id, p_member_user_id, p_role)` | owner/admin | boolean (admin no toca admin/owner) |
| `remove_company_member(p_company_id, p_member_user_id)` | owner/admin | boolean (no se quita al owner) |
| `get_company_entitlements(p_company_id)` | miembro | `{plan_code, entitlement_key, entitlement_value}[]` (plan efectivo) |
| `get_effective_company_plan_code(p_company_id)` | miembro | text o null |
| `is_platform_developer()` | autenticado | boolean (centro de administración) |
| `shinka_requires_admin_mfa()` | autenticado | boolean |

`entitlement_value`: número, `"unlimited"`, booleano o `null` (= sin límite).
Claves vigentes: `max_users`, `customers_limit`, `leads_limit`, `services_limit`, `orders_limit`, `storage_bytes`, `csv_import`, `advanced_reports` (más claves heredadas no vendidas: `automation_*`, `basic_bookings`, `custom_domain`, `deposit_collection`, `link_branding`, `public_service_page`, `max_locations`, `autopilot`, `benchmark`, `radar_advanced`, `advanced_customer_segments`: **no mostrar como beneficio**; no están implementadas).

## 4. Estado de suscripción [APLICADO]
`rpc('shinka_get_company_subscription_status', { p_company_id })` → jsonb:
```
has_access bool · status text(trialing|active|past_due|paused|canceled|expired|incomplete|missing|legacy_active|developer)
access_level text(paid|trial|grace|free|none|developer) · effective_plan_code · effective_plan_name
plan_code · plan_name · trial_starts_at · trial_ends_at · days_remaining int · current_period_end
grace_ends_at · free_tier_enabled bool · billing_interval(month|year) · unit_amount_cents · currency
cancel_at_period_end bool · provider('paypal'|'shinka_free_trial'|null) · provider_environment('sandbox'|'live'|null)
pending_plan_code · viewer_role · company_status
```
Catálogo público (sin sesión): `rpc('shinka_public_plans')` →
```
{ plans:[{plan_code,display_name,description,display_order,currency,monthly_price_cents,
          prices:{month?:{amount_cents,currency,catalog_version}, year?:{…}}, entitlements:{…}}],
  ai_addons:[{plan_code,display_name,description,display_order,monthly_credits,currency,monthly_price_cents,prices:{month?:{…}}}],
  policy:{policy_version,trial_days,trial_plan_code,free_tier_enabled,grace_days,annual_discount_months} }
```
`prices` está vacío para versiones no activas: en ese caso usar `monthly_price_cents`.
`rpc('shinka_public_billing_policy')` devuelve solo `policy`.

## 5. Funciones Edge nuevas **[M3 + código]** (JSON in/out, español, `verify_jwt=true` salvo el webhook)
Todas responden `{ ok: true, … }` o `{ ok: false, code, error }` con HTTP 4xx/5xx. Códigos: `unauthenticated` 401, `forbidden_role` 403, `mfa_required` 403, `environment_forbidden` 403, `company_inactive` 403, `no_access` 403, `invalid_input` 400, `invalid_plan` 400, `plan_not_available` 409 (no existe plan verificado en ese entorno), `already_subscribed` 409, `pending_approval` 409, `provider_error` 502 (incluye `debug_id` de PayPal), `internal` 500.

### `billing-checkout` (POST)
`{ company_id, kind:'core'|'ai', plan_code, interval:'month'|'year', environment?:'live'|'sandbox' }`
* Solo el **owner** de la empresa. El servidor resuelve versión de catálogo, plan de PayPal y precio; el cliente solo envía códigos.
* `environment` por defecto `live`; `sandbox` solo para desarrolladores de plataforma. En Live, mientras `billing_policy.live_checkout_mode = 'operators_only'`, solo operadores de producción adultos registrados.
* Responde `{ ok, mode:'create'|'reuse_pending'|'revise', approval_url, provider_subscription_id, environment, plan_code, interval, first_charge_at|null }`. El cliente navega a `approval_url` (misma pestaña). Nunca llamar a PayPal desde el navegador.

### `billing-manage` (POST)
`{ company_id, kind:'core'|'ai', action:'sync'|'cancel', reason? }`
* `sync`: consulta el estado real en PayPal y lo aplica (cualquier miembro admin/owner).
* `cancel`: solo owner; cancela en PayPal (el acceso de pago continúa hasta `current_period_end`; `cancel_at_period_end=true`). Nunca borra registros locales.
* Responde `{ ok, status, cancel_at_period_end, current_period_end }`.

### `billing-webhook` (POST desde PayPal, `verify_jwt=false`)
`/functions/v1/billing-webhook?env=sandbox|live` — verifica la firma con el `webhook_id` de ese entorno, registra el evento (idempotente), consulta la suscripción a PayPal y aplica el estado en una transacción. 200 solo si el evento quedó `processed|ignored|rejected|duplicate`; 5xx si debe reintentarse.

### `billing-catalog-admin` (POST, solo desarrolladores de plataforma)
`{ action:'payload'|'create'|'verify', catalog_version:'2026-12', environment:'sandbox'|'live' }`
* `payload`: devuelve los JSON exactos de producto/plan que se enviarían a PayPal (sin llamar a PayPal). Válido en ambos entornos.
* `create` en **sandbox**: crea productos y planes en Sandbox, los verifica con GET y los registra.
* `create` en **live**: **desactivado** salvo que (a) `billing_policy.live_catalog_creation_enabled=true`, (b) quien llama es operador de producción adulto y (c) el cuerpo lleva `confirm:"CREAR PLANES LIVE"`. Ninguna de las tres condiciones se cumple por defecto.
* `verify`: lee planes registrados desde PayPal y compara precio/moneda/estado.

### `billing-admin` (POST, solo desarrolladores de plataforma; Live requiere operador adulto)
`{ action:'overview'|'list_events'|'reprocess_event', status?, limit?, event_row_id? }`

### Funciones existentes que se siguen usando
* `shinka-ai-chat` (v16): `functions.invoke('shinka-ai-chat', { body: { company_id, conversation_id, message } })` → `{ reply…, remaining_credits }` o `{ error }`. Las conversaciones se crean antes con `from('ai_conversations').insert({ company_id, title })`; los mensajes se leen de `ai_messages` (solo el autor).
* `shinka-serials`: canje de serial de licencia por el owner (la interfaz puede omitirlo en la v2.0 inicial).
* `paypal-*` antiguas: **no usar desde la app 2.0**; siguen desplegadas para `legacy/`.

## 6. IA (SHINKA IA) [APLICADO]
* Complemento de pago independiente del plan (`ai_addon_catalog`: launch 1.000, pro 5.000, business 15.000 créditos/mes). 1 crédito ≈ 1.000 tokens. Reserva/finalización de créditos en el servidor; sin créditos no hay respuesta; **no hay uso ilimitado**.
* `company_ai_subscriptions` (una fila por empresa): `addon_plan_code`, `status`, `current_period_start/end`, `cancel_at_period_end`. La interfaz muestra créditos usados/restantes del periodo vigente a partir de `ai_usage` y del catálogo; si no hay suscripción IA activa, mostrar la oferta de contratación (vía `billing-checkout` con `kind:'ai'`).

## 7. Migraciones previstas
* **[M3] Motor de facturación**: columnas de saneamiento en `billing_events`/`subscriptions`/`company_ai_subscriptions`, tabla `subscription_payments` (libro de pagos, RLS: owner/admin leen; nadie escribe desde el cliente) y RPC solo-servicio: `billing_event_begin`, `billing_event_fail`, `billing_apply_provider_state`, `billing_resolve_checkout`, `billing_record_checkout`, `billing_register_provider_plan`, `billing_clear_pending` (firmas en `docs/spec/07-billing-engine.md`).
* **[M4] Equipo y administración**: `company_invitations` + RPC `create_company_invitation(p_company_id,p_email,p_role)→{id,token,expires_at}`, `revoke_company_invitation(p_invitation_id)→bool`, `accept_company_invitation(p_token)→{company_id,role}`, `get_invitation_preview(p_token)→{company_name,role,email_hint,expires_at}|null` (anon+authenticated); registro automático de actividad (sin datos personales) en `activity_logs`; RPC de administración para desarrolladores: `shinka_admin_overview()`, `shinka_admin_list_companies(p_limit,p_offset)`, `shinka_admin_list_billing_events(p_status,p_limit)`.

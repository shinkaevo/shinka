# SHINKA 2.0 · Especificación de la app (`/app/`)

Todas las pantallas: estado de carga (skeleton), vacío (invita a actuar), error (qué pasó y cómo seguir), formularios con
validación en línea, botón en `aria-busy` mientras guarda, avisos con `ctx.toast`, teclado completo, móvil primero.
Texto en español neutro (tuteo). Importes de negocio en unidades; facturación en centavos. Leer también 00, 02, 03, 07.
Funciones del producto anterior a conservar: ver `legacy/index.html` (clientes, prospectos, servicios, pedidos, cobros, equipo, marca, IA, plan, centro de desarrollador).

## Estructura visual del shell (B)
- Escritorio (≥ 64rem): barra lateral de tinta (`--ink-900`, también en tema claro) con la marca en blanco, selector de empresa, grupos «principal» y «cuenta», y un marcador ámbar de 3 px en el elemento activo. Contenido sobre papel (`--bg`) con `ui.page`.
- Móvil: barra superior con botón de menú que abre un panel lateral (focus trap, `Esc` cierra) y barra inferior opcional de 4 accesos (Inicio, Clientes, Pedidos, Más).
- Banner global bajo la cabecera cuando corresponda: prueba (días restantes), pago pendiente (`past_due`), cancelación programada, entorno Sandbox (solo desarrolladores).
- Pantallas de bloqueo (gates): `plan_required` (muestra planes y lleva a Facturación; solo el owner paga), `mfa_required` (reto TOTP), `company_suspended`, `sin empresa` (→ `/empresa/nueva`).

## Rutas y contenido
### B · núcleo
- `/login`, `/registro`, `/recuperar`, `/nueva-clave`, `/invitacion/:token` (auth.js). Registro: nombre, correo, clave ≥ 10 caracteres con indicador de fortaleza, aceptación de términos (enlaces a `../legal/…`). `emailRedirectTo` = raíz del sitio. Tras registrarse sin sesión inmediata: «Revisa tu correo para confirmar la cuenta». Recuperación: `resetPasswordForEmail` y evento `PASSWORD_RECOVERY` → formulario de nueva clave. Invitaciones (M4): si el RPC no existe (`PGRST202`) mostrar «Las invitaciones por enlace aún no están disponibles».
- `/empresa/nueva` (onboarding.js): nombre + moneda → `create_company`; texto de prueba con `trial_days` reales de `shinka_public_billing_policy`.
- `/inicio` (inicio.js): **solo datos reales**: contadores (clientes, prospectos abiertos, pedidos activos), cobros completados del mes, pedidos por estado, pedidos que vencen en 7 días, actividad reciente (`activity_logs`), medidores de uso del plan vs `entitlements`, lista «Primeros pasos» calculada con datos reales (primer cliente, servicio, pedido, cobro, miembro). Sin gráficos de librerías: barras CSS o SVG propio. Sin datos → estados vacíos con acción.
### C1 · negocio
- `/clientes`, `/clientes/:id`: búsqueda, paginación (25), crear/editar en diálogo (nombre obligatorio, correo, teléfono, notas), detalle con pedidos y totales facturado/cobrado, eliminar con confirmación, importar/exportar CSV (importar solo si `entitlements.csv_import`; si no, invitación a mejorar plan), medidor «X de Y clientes», mensajes de límite (`23514`) con enlace a Facturación.
- `/prospectos`: lista y vista por estado (columnas), cambio de estado, convertir en cliente (crea cliente y marca el prospecto), origen, notas.
- `/servicios`: lista, crear/editar (nombre, descripción, precio, moneda, activo).
- `/pedidos`, `/pedidos/:id`: filtros por estado y búsqueda; crear/editar (cliente, servicio que rellena el precio, título, cantidad, precio unitario, total calculado, vencimiento, estado); detalle con panel de cobros (solo roles con `payments.read`) y registrar cobro.
- `/cobros`: lista con filtros (fechas, estado, método), totales del periodo calculados de los datos, registrar y eliminar (owner/admin), exportar CSV. El rol `staff` ve un aviso de que no tiene acceso a cobros.
### C2 · cuenta
- `/equipo`: miembros con rol editable (reglas: admin no toca admin/owner; el owner no se quita), añadir por correo (`add_company_member_by_email`), invitaciones (M4, protegido), medidor de puestos `max_users`.
- `/empresa`: nombre (`update_company_name`), logotipo (URL https validada), color de marca (validar hex y contraste, con vista previa), moneda y zona horaria, slug de solo lectura.
- `/facturacion`: ver sección propia abajo.
- `/ia`: SHINKA IA: conversaciones, chat con `shinka-ai-chat`, medidor de créditos del periodo, estado del complemento, oferta si no hay suscripción IA; sin promesas de uso ilimitado; manejo de `{error}`.
- `/cuenta`: perfil (nombre, avatar URL), cambio de clave, TOTP (`auth.mfa.enroll/challenge/verify/unenroll`, mostrar QR y secreto), tema (claro/oscuro/sistema), cerrar sesión.
- `/admin` (solo `ctx.isDeveloper`): resumen, empresas (RPC M4, protegido), eventos de facturación (filtro por estado, reprocesar con `billing-admin`), catálogo (acciones `payload`/`create` Sandbox/`verify` con `billing-catalog-admin`; botones Live deshabilitados con explicación). Nunca ejecuta operaciones Live.

## Facturación (`/facturacion`, C2)
1. **Plan actual**: nombre, estado (insignia: prueba, activo, pago pendiente, pausado, cancelación programada, expirado, gratis), intervalo y precio, próxima renovación o fin de prueba (con `fmt.date`), aviso `cancel_at_period_end`.
2. **Uso**: medidores de clientes, prospectos, servicios, pedidos y puestos frente a los límites reales (`entitlements`).
3. **Elegir plan**: tarjetas desde `shinka_public_plans`; interruptor mensual/anual con el ahorro real (`annual_discount_months`); precios y límites nunca escritos a mano. Botón → `billing-checkout` (solo owner; los demás ven «Solo el propietario puede cambiar el plan»). Respuesta `approval_url` → `location.assign`. Estados: `reuse_pending` («Tienes un pago a medio completar: continuar en PayPal»), `revise` (cambio de plan, aclarar que PayPal pedirá aprobación), errores con texto por `code`.
4. **Retorno** (`?retorno=ok|cancelado&kind=`): llamar `billing-manage {action:'sync'}`, mostrar el estado verificado (no «pagado» hasta que el servidor lo confirme; si aún no hay pago: «PayPal aprobó tu suscripción; el primer cobro es el …»).
5. **Historial de pagos**: tabla desde `subscription_payments` (fecha, importe, estado, entorno solo para desarrolladores); owner/admin.
6. **Cancelar**: owner, diálogo que explica que conserva el acceso hasta `current_period_end`; llama `billing-manage {action:'cancel'}`; jamás borra nada local.
7. **SHINKA IA**: tarjeta propia con los tres complementos (`ai_addons`), créditos mensuales y la nota de que no hay uso ilimitado ni acumulación.
8. **Condiciones** visibles junto al botón de pago: se renueva solo, cómo cancelar, impuestos no incluidos, procesado por PayPal.
9. Si `isDeveloper`: selector de entorno (Sandbox/Live) con insignia visible; por defecto Live no se ofrece a desarrolladores.

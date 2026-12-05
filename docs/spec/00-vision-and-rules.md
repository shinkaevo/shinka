# SHINKA 2.0 · Visión y reglas

## Qué es
SHINKA (進化, «evolución») es una aplicación web para que negocios pequeños de servicios
—estudios, freelancers, agencias, oficios— lleven en un solo lugar **clientes, prospectos,
servicios, pedidos y cobros**, con equipo y roles reales, y un asistente opcional (SHINKA IA).
Cada empresa pone su marca (logo y color). Se paga por suscripción mensual o anual con PayPal.

**Para quién:** dueños y pequeños equipos que hoy usan hojas de cálculo y chats. Mercado
hispanohablante, con clientes de cualquier país (precios en USD).

**Qué problema resuelve:** la información del negocio está repartida (WhatsApp, Excel, cuadernos)
y se pierde quién debe qué, qué pedido sigue abierto y qué prospecto no recibió respuesta.

**Qué la distingue (solo lo verificable):** prueba de 14 días sin tarjeta · plan Gratis permanente ·
precios claros desde 4 USD · permisos por rol aplicados en la base de datos (no solo en pantalla) ·
verificación en dos pasos (TOTP) para quien administra · asistente con créditos visibles y sin uso ilimitado.

## Lo que nunca se hace en copy ni en datos
- No se inventan clientes, testimonios, logos, cifras de uso, premios, certificaciones ni «reseñas».
- No se promete lo que no existe: ver `data/plans.json → not_available_yet`.
- Capturas de pantalla: solo de datos de ejemplo, rotuladas «Datos de ejemplo».
- Ningún panel muestra métricas inventadas: todo sale de las tablas del usuario o dice «Aún no hay datos».
- Precios, planes y límites se leen del catálogo (`shinka_public_plans`) o de `data/plans.json`; no se escriben a mano en varios sitios.

## Tono (español neutro, tuteo)
Frases cortas, verbos claros, minúscula tras dos puntos, sin signos de exclamación en errores. Un botón dice
lo que hace («Guardar cambios», «Crear pedido»); el aviso posterior usa el mismo verbo («Pedido creado»).
Los errores dicen qué pasó y cómo seguir; no piden disculpas ni muestran trazas. Un estado vacío invita a actuar.

## Reglas técnicas no negociables (resumen; ver 03 y 07)
1. Solo clave publicable y JWT en el navegador. Nunca `service_role`, secretos o tokens de PayPal.
2. Precios, planes, roles y entorno se resuelven en el servidor. El frontend solo envía códigos.
3. Sandbox y Live separados. Ninguna operación financiera Live sin el titular adulto (el desarrollador es menor de edad).
4. El acceso de pago cambia solo por estado verificado de PayPal. Nada se borra para «simular» una cancelación.
5. Sin `innerHTML` con datos de usuario (usar `textContent`/nodos). Escapar siempre. Validar en cliente y servidor.
6. Accesibilidad: foco visible, etiquetas en todos los campos, contraste ≥ 4.5:1, teclado completo, `prefers-reduced-motion`.
7. Sin dependencias de build: HTML/CSS/JS de módulos ES servido tal cual por GitHub Pages. Cero scripts de terceros salvo supabase-js (CDN fijada) y fuentes.
8. Publicidad: no hay anuncios en la app, ni cerca de formularios de pago o datos sensibles; los planes de pago nunca ven anuncios. AdSense queda **no activado** (ver `docs/adsense-evaluation.md`).

## Definición de terminado (para cada pieza)
Código + prueba que lo demuestra + estado explícito: *escrito*, *probado local*, *probado integración*, *probado Sandbox*, *Live pendiente*. Nunca «arreglado» si solo está escrito.

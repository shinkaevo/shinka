# SHINKA 2.0 · Especificación del sitio público

Páginas estáticas en español (`lang="es"`), base `https://shinkaevo.github.io/shinka/`. Cada página enlaza `assets/css/{tokens,base,components,site}.css`
con rutas relativas a su profundidad (funciona en cualquier subruta de GitHub Pages) y fuentes de Google (`display=swap`, `preconnect`).
Leer 00 (reglas de copy) y 04 (diseño). Datos de planes: `data/plans.json` (respaldo estático) + `shinka_public_plans` / `shinka_public_billing_policy` (verdad vigente).

## Principios
- Honestidad: nada de clientes, testimonios, cifras de uso ni certificaciones inventados. Capturas reales de la app con datos de ejemplo rotulados.
- **Un solo gesto memorable**: el trazo de pincel de la marca (`assets/img/shinka-mark.svg`, máscara CSS `.brandmark__mark`) en ámbar, grande, detrás del producto en la cabecera. Todo lo demás es sobrio.
- Titulares con carácter (Bricolage Grotesque) y texto Hanken Grotesk; sin etiquetas en mayúsculas sobre cada título, sin resaltar una sola palabra de cada titular, sin tarjetas idénticas en cuadrícula infinita, sin degradados decorativos.
- Movimiento: una sola entrada orquestada (el trazo se revela una vez al cargar); respeta `prefers-reduced-motion`.

## `/` (index.html)
1. Cabecera: marca, enlaces (Funciones, Precios, Seguridad, Preguntas), «Entrar» (`app/#/login`) y «Empezar gratis» (`app/#/registro`, botón ámbar). Menú móvil accesible.
2. Hero: titular que diga qué es y para quién («Clientes, pedidos y cobros de tu negocio, en un solo lugar» o mejor), una frase de apoyo, dos botones («Empezar gratis», «Ver precios»), y a la derecha la **captura real** del panel (`assets/img/shots/inicio-claro.png`, con marco de ventana sobrio) sobre el trazo ámbar. Debajo, una línea de hechos verificables: «14 días de prueba sin tarjeta · Plan Gratis permanente · Cancela cuando quieras» (leer valores de la política con respaldo estático).
3. El problema (3 frases concretas, sin dramatismo): la información repartida entre chats, hojas y cuadernos.
4. Qué es y qué hace: Clientes, Prospectos, Pedidos y cobros, Equipo y permisos, Tu marca, SHINKA IA — cada bloque con una captura o ilustración propia distinta (alternar disposición; no cuadrícula repetida).
5. Para quién (estudios y freelancers, negocios de oficios, equipos pequeños) con una situación típica de cada uno, sin personas inventadas.
6. Cómo empezar: tres pasos reales (crea tu cuenta → registra tu primer cliente → invita a tu equipo). Aquí sí hay secuencia.
7. Precios resumidos (4 planes + nota de SHINKA IA) con enlace a `/precios/`.
8. Seguridad y privacidad (qué es cierto: permisos por rol en la base de datos, verificación en dos pasos, pagos procesados por PayPal —SHINKA nunca ve tu tarjeta—, datos en servidores de Supabase, conexión cifrada). Enlace a `/seguridad/`.
9. Preguntas frecuentes (8–10, `<details>`): prueba, plan Gratis, qué pasa al terminar la prueba, cancelar, PayPal, equipo, SHINKA IA y créditos, tus datos, impuestos, soporte.
10. Llamada final y pie (enlaces legales, estado «versión 2.0»). Contacto solo si `assets/js/site/config.js` define `CONTACT_EMAIL`; si está vacío, no se muestra.
Reenvío: script en `<head>` que, si la URL trae `#access_token`, `?code=`, `type=`, `token_hash` o `?paypal=`, redirige a `./app/` conservando query y hash.

## `/precios/`
Selector mensual/anual (anual = `annual_discount_months` meses gratis, leer de la política); 4 planes (Gratis, CORE, FLOW, NEXUS) con límites reales y qué incluye cada uno; tabla comparativa accesible; bloque SHINKA IA aparte (créditos mensuales, no ilimitado, no acumulable); condiciones de cobro (renovación automática, cancelación, impuestos no incluidos, procesado por PayPal, política de reembolso en el enlace legal); sección «No incluido todavía» solo si ayuda a no prometer de más (`not_available_yet`). Los precios se pintan desde `shinka_public_plans` con respaldo a `data/plans.json`; si ambos difieren, manda la base. Botones llevan al registro (`?plan=<code>` lo conserva el app en memoria; no confiar en él para precios).

## `/seguridad/`
Explicación clara y verificable de: separación por empresa y por rol (RLS), MFA TOTP, contraseñas (gestionadas por Supabase Auth), pagos (PayPal), qué datos guardamos, cómo se hacen copias de seguridad (dejar «pendiente de confirmar por el titular» si no consta), cómo reportar una vulnerabilidad (usar `CONTACT_EMAIL` si existe).

## `/legal/{terminos,privacidad,cookies,reembolsos}/`
**Borradores** con aviso visible «Borrador — requiere revisión de un profesional legal en República Dominicana antes de publicarse», `noindex`, y campos `[TITULAR / RAZÓN SOCIAL]`, `[DIRECCIÓN]`, `[CORREO DE CONTACTO]`, `[FECHA]`. No inventar datos legales. Contenido: términos del servicio (cuenta, uso aceptable, planes, prueba, renovación, cancelación, suspensión, propiedad de los datos, limitación de responsabilidad, ley aplicable y jurisdicción a definir), privacidad (qué datos, para qué, proveedores: Supabase y PayPal, derechos, retención, menores, contacto; mencionar que podrían aplicar la Ley 172-13 y la Ley 358-05 «a validar por un profesional»), cookies (solo almacenamiento esencial: sesión y preferencia de tema; sin publicidad ni analítica), reembolsos (política a definir por el titular; texto marcado como pendiente).

## Técnicas
SEO: `<title>` y `description` únicos, canonical, Open Graph y Twitter con imagen `assets/img/og.png` (1200×630, generada con la marca), JSON-LD `SoftwareApplication` sin calificaciones, `robots.txt`, `sitemap.xml`, `404.html` útil. Rendimiento: imágenes con `width/height`, `loading="lazy"` salvo el hero, sin librerías, JS del sitio < 10 KB, CLS ≈ 0. Accesibilidad: enlace «Saltar al contenido», landmarks, un solo `h1`, foco visible, contraste, navegación por teclado, `details` nativos, textos alternativos reales. `manifest.webmanifest` con los iconos de `assets/img`.

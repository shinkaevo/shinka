# SHINKA 2.0 · Arquitectura y contrato de módulos

Sitio estático en GitHub Pages (`https://shinkaevo.github.io/shinka/`), sin paso de compilación:
HTML + CSS en capas + JavaScript de módulos ES. Backend: Supabase (Postgres + RLS + Edge Functions) y PayPal.

## 1. Mapa del sitio
| Zona | Ruta | Archivo | Dueño |
|---|---|---|---|
| Público | `/` | `index.html` | A |
| Público | `/precios/`, `/seguridad/`, `/legal/{terminos,privacidad,cookies,reembolsos}/`, `/404.html` | `…/index.html` | A |
| App (SPA con hash) | `/app/#/…` | `app/index.html` | B |
| Retorno de PayPal | `/app/billing-return.html?kind=core\|ai` | PayPal añade `subscription_id`, `ba_token`, `token`; la página redirige a `#/facturacion?retorno=ok\|cancelado&kind=…` | B |
| Respaldo del producto anterior | `/legacy/index.html` | copia exacta del `index.html` anterior | lead |

La raíz `/` reenvía a `./app/` (conservando hash y query) cualquier URL con `#access_token`, `?code=`, `type=`, `token_hash` o `?paypal=` (correos de Supabase y retornos antiguos de PayPal).

## 2. Archivos y propiedad (nadie edita lo ajeno)
```
assets/css/tokens.css base.css components.css   lead (solo lectura para agentes; pedir cambios en el informe)
assets/css/site.css                              A
assets/css/app-core.css | app-business.css | app-account.css     B | C1 | C2
assets/js/site/*.js                              A
assets/js/app/{main,router,ctx,store,supabase,h,ui,icons,fmt,errors,guard,theme,brand}.js   B
assets/js/app/routes/index.js                    lead (lista fija, abajo)
assets/js/app/routes/{auth,onboarding,inicio}.js B
assets/js/app/routes/{clientes,prospectos,servicios,pedidos,cobros}.js   C1
assets/js/app/routes/{equipo,empresa,facturacion,ia,cuenta,admin}.js     C2
supabase/functions/**                            D
tests/site/** | tests/app-core/** | tests/business/** | tests/account/** | supabase/functions/**/test   A | B | C1 | C2 | D
```
Las rutas del app usan `import … from '../ui.js'` etc. con extensión `.js` y rutas relativas.

## 3. Contrato de módulo de ruta
```js
// assets/js/app/routes/<archivo>.js
export const routes = [{
  path: '/clientes',              // admite '/clientes/:id'
  title: 'Clientes',
  area: 'app',                    // 'auth' (sin sesión) | 'app' (sesión + empresa) | 'admin' (desarrollador de plataforma)
  access: 'product',              // 'product': exige acceso de producto (si no, pantalla «plan requerido»)
                                  // 'company': solo pertenecer a la empresa (facturación, equipo, cuenta)
                                  // 'public' : sin sesión
  nav: { label: 'Clientes', icon: 'users', group: 'principal', order: 20 } /* o null */,
  async render(ctx) { return node; }   // devuelve un Node; puede registrar ctx.onCleanup(fn)
}];
```
`routes/index.js` (fijo) define `ROUTE_FILES = ['auth','onboarding','inicio','clientes','prospectos','servicios','pedidos','cobros','equipo','empresa','facturacion','ia','cuenta','admin']` y los importa con `import()` perezoso; si un archivo falta, el router muestra «Este módulo no está disponible».
Grupos de navegación: `principal` (inicio, clientes, prospectos, servicios, pedidos, cobros), `cuenta` (equipo, empresa, facturacion, ia, cuenta), `admin`.

## 4. `ctx` (lo construye B; C1 y C2 solo lo consumen)
```
sb            cliente supabase-js (clave publicable)           user, profile    {id,email} / {full_name,avatar_url}
company       {id,name,slug,logo_url,primary_color,accent_color,currency,timezone,status}|null     companies   lista para el selector
role          'owner'|'admin'|'manager'|'staff'|'viewer'|null  billing  JSON de shinka_get_company_subscription_status (03 §4)
entitlements  {max_users,customers_limit,…} números | "unlimited" | null     isDeveloper  boolean
params, query objetos de la ruta                                go(path,{replace})   navegar (hash)
toast(msg, kind='ok'|'error'|'info')                            confirm({title,body,confirmLabel,danger}) → Promise<boolean>
dialog({title, content:Node, actions:[{label,kind,onClick}]}) → {close()}
h, icon, fmt  (ver §5)        can(action)  (ver §6)             onCleanup(fn)
refreshBilling() refreshCompany() reloadRoute()
withErrors(promise) → [data, error]   normaliza errores de Supabase/Edge a español y muestra toast
```

## 5. Utilidades compartidas (B)
- `h(tag, props?, ...children)`: crea nodos. `props`: `class`, `id`, `attrs:{}`, `on:{click:fn}`, `dataset:{}`, `style:{}`, `aria` como `attrs`. Los hijos de tipo texto/número van como **nodos de texto** (nunca HTML). `h.frag(...children)`.
- `icon(name, {size=20, label})` → `<svg>` (trazo 1.75, `currentColor`; con `label` → `role="img" aria-label`, si no `aria-hidden`). Nombres: `home users user target briefcase package wallet receipt team settings credit-card sparkles shield key logout plus search filter download upload edit trash check x alert info chevron-right chevron-down chevron-left menu building mail phone calendar clock external copy refresh lock eye eye-off moon sun help bolt`.
- `fmt.money(valor, moneda)` (valor en **unidades**; para centavos de facturación usar `fmt.cents(c, moneda)`), `fmt.date(iso,{time})`, `fmt.relative(iso)`, `fmt.number(n)`, `fmt.bytes(n)`, `fmt.percent(n)`. Siempre `Intl` con `es` y la zona de la empresa.
- `ui`: `ui.page({title, subtitle, actions, body})`, `ui.table({columns,rows,empty,onRow})`, `ui.field({label,name,type,value,hint,error,required,options})`, `ui.form({fields,submitLabel,onSubmit})`, `ui.empty({icon,title,body,action})`, `ui.badge(text,kind)`, `ui.skeleton(n)`, `ui.pagination({page,pageSize,total,onPage})`, `ui.tabs`, `ui.meter({value,max,label})`. Usan las clases de `components.css`.

## 6. Permisos de interfaz (`ctx.can`) — la base los hace cumplir; la interfaz solo oculta
| Acción | Roles |
|---|---|
| `data.read` | todos (staff no ve `payments`) |
| `data.write` (clientes, prospectos, servicios, pedidos) | owner, admin, manager |
| `payments.read` | owner, admin, manager, viewer |
| `payments.write` | owner, admin, manager · `payments.delete`: owner, admin |
| `team.manage`, `company.edit`, `billing.view` | owner, admin |
| `billing.manage` (pagar, cambiar plan, cancelar) | owner |
| `admin.center` | `ctx.isDeveloper` |

## 7. Datos y errores
- Tablas de negocio con importes **numéricos en unidades** (precio, total, importe); la facturación usa **centavos** (`unit_amount_cents`).
- Paginación con `range()`; búsqueda con `ilike` sobre campos de texto; nunca cargar tablas completas en la pantalla.
- Errores: `42501` → si `billing.has_access` es falso, pantalla «plan requerido»; si no, «No tienes permiso para esto». `23514` → mostrar el mensaje de la base (límite de plan) con enlace a Facturación. `23505` → «Ya existe un registro igual». Códigos de funciones Edge (03 §5) mapeados a texto claro. Nunca mostrar `error.message` crudo de red/SQL sin traducir.
- Almacenamiento local permitido: `shinka:theme`, `shinka:company`, `shinka:sidebar` (envolver en try/catch). Nada sensible.

## 8. Tema y marca
`data-theme` en `<html>` (`light|dark|system`). `brand.js` valida `primary_color` (`#rrggbb`), calcula el color de texto con mayor contraste (≥ 4.5:1) y fija `--brand` / `--brand-contrast`; si no hay contraste suficiente usa el valor por defecto. El acento ámbar de SHINKA no se sobrescribe.

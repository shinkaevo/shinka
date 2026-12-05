# SHINKA 2.0 · Sistema de diseño «Tinta y ámbar»

Fuente: `assets/css/tokens.css` (variables), `base.css` (reset y tipografía), `components.css` (componentes). Vista: `docs/design-system/index.html`.

## Idea
SHINKA (進化) nace de un trazo de pincel: la marca es tinta sobre papel. El ámbar aparece solo donde algo avanza o pide acción
(botón principal, progreso, plan actual, marcador de navegación). Todo lo demás es tinta fría y papel frío para que se vea el trabajo.

## Reglas
- Usa variables (`var(--…)`), nunca colores sueltos. Tema claro/oscuro por `data-theme` y `prefers-color-scheme`; probar ambos.
- Capas CSS: `reset < tokens < base < components < pages`. Tu CSS va en `@layer pages` y en tu propio archivo; no edites los tres archivos base.
- Tipografía: títulos `--font-display`, texto `--font-body`, cifras con `.num` (tabulares). Escala `--fs-xs…--fs-4xl`. Ancho de lectura ≤ 66ch.
- Espaciado `--sp-1…--sp-9`; radios por jerarquía (`--r-xs` insignias, `--r-sm` controles, `--r-md` paneles, `--r-lg` diálogos).
- Componentes: `.btn` (`--primary`, `--accent`, `--ghost`, `--danger`, `--sm`, `--lg`, `--block`; `aria-busy` para carga), `.field/.input/.select/.textarea/.check/.switch`, `.panel`, `.badge`, `.alert`, `.table-wrap/.table`, `.tabs/.tab`, `.dialog`, `.toasts/.toast`, `.empty`, `.skeleton`, `.spinner`, `.meter`, `.brandmark` (+ `.brandmark__mark`), `.dl`, utilidades `.wrap`, `.wrap-narrow`, `.stack`, `.cluster`, `.sr-only`, `.skip-link`.
- Marca de empresa: solo `--brand` / `--brand-contrast` (validados); el ámbar de SHINKA no cambia.
- Estados: nunca solo color; usa texto o icono además. Foco visible siempre (`:focus-visible` ya definido).
- Movimiento: transiciones de 120–420 ms con `--ease`; nada se anima sin acción del usuario salvo la entrada única del sitio público; respetar `prefers-reduced-motion`.
- No añadir: degradados decorativos, sombras idénticas en todo, mayúsculas sostenidas en etiquetas, numeración que no sea una secuencia real, iconos sin función.
- Si falta un componente: créalo en tu archivo de página con el mismo lenguaje (tokens, radios, foco) y descríbelo en tu informe para que se promueva a `components.css`.

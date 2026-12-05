// Lista fija de módulos de ruta (docs/spec/02-architecture.md §3).
// Cada archivo exporta `routes` (arreglo de definiciones). Si un archivo no existe, el router
// muestra «Este módulo no está disponible» en lugar de romper toda la app.
export const ROUTE_FILES = [
  'auth', 'onboarding', 'inicio',
  'clientes', 'prospectos', 'servicios', 'pedidos', 'cobros',
  'equipo', 'empresa', 'facturacion', 'ia', 'cuenta', 'admin',
];

/** Carga perezosa de un módulo de ruta. Devuelve el arreglo `routes` o null si no se pudo cargar. */
export async function loadRouteModule(name) {
  if (!ROUTE_FILES.includes(name)) return null;
  try {
    const mod = await import(`./${name}.js`);
    return Array.isArray(mod.routes) ? mod.routes : [];
  } catch (err) {
    console.warn('[shinka] módulo de ruta no disponible:', name, err);
    return null;
  }
}

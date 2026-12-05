import { SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, CONTACT_EMAIL } from './config.js';

const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));

/* Menú móvil */
const header = document.querySelector('.site-header');
const menuBtn = document.querySelector('.menu-btn');
function setMenu(open) {
  if (!header || !menuBtn) return;
  header.dataset.open = String(open);
  menuBtn.setAttribute('aria-expanded', String(open));
}
menuBtn?.addEventListener('click', () => setMenu(header.dataset.open !== 'true'));
document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape' && header?.dataset.open === 'true') { setMenu(false); menuBtn?.focus(); }
});
$$('.site-nav a').forEach((a) => a.addEventListener('click', () => setMenu(false)));

/* Año y contacto (solo si el titular lo configuró) */
$$('[data-year]').forEach((n) => { n.textContent = String(new Date().getFullYear()); });
if (CONTACT_EMAIL) {
  $$('[data-contact]').forEach((n) => {
    n.hidden = false;
    const a = n.querySelector('a');
    if (a) { a.href = `mailto:${CONTACT_EMAIL}`; a.textContent = CONTACT_EMAIL; }
  });
}

/* Catálogo vigente: la base manda; si falla, se quedan los valores estáticos */
const money = (cents) => {
  const v = cents / 100;
  return 'US$ ' + (Number.isInteger(v) ? String(v) : v.toFixed(2).replace('.', ','));
};
const limitText = (v) => (v === null || v === undefined || v === 'unlimited' ? 'Sin tope' : new Intl.NumberFormat('es').format(v));

async function loadCatalog() {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/shinka_public_plans`, {
    method: 'POST',
    headers: { apikey: SUPABASE_PUBLISHABLE_KEY, Authorization: `Bearer ${SUPABASE_PUBLISHABLE_KEY}`, 'Content-Type': 'application/json' },
    body: '{}',
  });
  if (!r.ok) throw new Error(String(r.status));
  return r.json();
}

function applyCatalog(cat) {
  const policy = cat.policy || {};
  const plans = Array.isArray(cat.plans) ? cat.plans : [];
  const days = Number(policy.trial_days);
  $$('[data-trial-days]').forEach((n) => { if (days > 0) n.textContent = String(days); });
  $$('[data-needs-trial]').forEach((n) => { n.hidden = !(days > 0); });
  $$('[data-needs-free]').forEach((n) => { n.hidden = policy.free_tier_enabled !== true; });
  $$('[data-no-free]').forEach((n) => { n.hidden = policy.free_tier_enabled === true; });
  for (const p of plans) {
    const cents = p.prices?.month?.amount_cents ?? p.monthly_price_cents;
    if (Number.isFinite(cents)) $$(`[data-price="${p.plan_code}"]`).forEach((n) => { n.textContent = cents === 0 ? 'US$ 0' : money(cents); });
    const ent = p.entitlements || {};
    $$(`[data-limit^="${p.plan_code}."]`).forEach((n) => {
      const key = n.dataset.limit.split('.')[1];
      if (key in ent) n.textContent = limitText(ent[key]);
    });
  }
  const have = new Set(plans.map((p) => p.plan_code));
  $$('[data-plan]').forEach((n) => { if (plans.length && !have.has(n.dataset.plan)) n.hidden = true; });
}

loadCatalog().then(applyCatalog).catch(() => { /* se conservan los valores estáticos */ });

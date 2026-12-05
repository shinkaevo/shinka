import { SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY } from './config.js';

const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));
const money = (cents) => {
  const v = cents / 100;
  return 'US$ ' + (Number.isInteger(v) ? String(v) : v.toFixed(2).replace('.', ','));
};
const limitText = (v) => (v === null || v === undefined || v === 'unlimited' ? 'Sin tope' : new Intl.NumberFormat('es').format(v));

let interval = 'month';
const seg = document.querySelector('.seg');

function render() {
  $$('[data-price]').forEach((n) => {
    const cents = Number(n.dataset[interval === 'year' ? 'priceYear' : 'priceMonth']);
    if (Number.isFinite(cents)) n.textContent = cents === 0 ? 'US$ 0' : money(cents);
  });
  $$('[data-per]').forEach((n) => { n.textContent = interval === 'year' ? '/año' : '/mes'; });
  $$('.seg button').forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.interval === interval)));
}
seg?.addEventListener('click', (e) => {
  const b = e.target.closest('button[data-interval]');
  if (!b) return;
  interval = b.dataset.interval;
  render();
});

async function load() {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/shinka_public_plans`, {
    method: 'POST',
    headers: { apikey: SUPABASE_PUBLISHABLE_KEY, Authorization: `Bearer ${SUPABASE_PUBLISHABLE_KEY}`, 'Content-Type': 'application/json' },
    body: '{}',
  });
  if (!r.ok) throw new Error(String(r.status));
  return r.json();
}

function apply(cat) {
  const policy = cat.policy || {};
  const plans = Array.isArray(cat.plans) ? cat.plans : [];
  const days = Number(policy.trial_days);
  $$('[data-trial-days]').forEach((n) => { if (days > 0) n.textContent = String(days); });
  $$('[data-needs-trial]').forEach((n) => { n.hidden = !(days > 0); });
  $$('[data-needs-free]').forEach((n) => { n.hidden = policy.free_tier_enabled !== true; });
  $$('[data-no-free]').forEach((n) => { n.hidden = policy.free_tier_enabled === true; });
  let anyYear = false;
  for (const p of plans) {
    const m = p.prices?.month?.amount_cents ?? p.monthly_price_cents;
    const y = p.prices?.year?.amount_cents;
    if (y) anyYear = true;
    $$(`[data-plan="${p.plan_code}"] [data-price]`).forEach((n) => {
      if (Number.isFinite(m)) n.dataset.priceMonth = String(m);
      if (Number.isFinite(y)) n.dataset.priceYear = String(y);
    });
    const ent = p.entitlements || {};
    $$(`[data-limit^="${p.plan_code}."]`).forEach((n) => {
      const key = n.dataset.limit.split('.')[1];
      if (key in ent) n.textContent = key === 'storage_bytes' ? (ent[key] >= 1073741824 ? `${Math.round(ent[key] / 1073741824)} GB` : `${Math.round(ent[key] / 1048576)} MB`) : limitText(ent[key]);
    });
  }
  const have = new Set(plans.map((p) => p.plan_code));
  $$('[data-plan]').forEach((n) => { if (plans.length && !have.has(n.dataset.plan)) n.hidden = true; });
  for (const a of cat.ai_addons || []) {
    $$(`[data-addon="${a.plan_code}"] [data-addon-price]`).forEach((n) => { n.textContent = money(a.prices?.month?.amount_cents ?? a.monthly_price_cents); });
    $$(`[data-addon="${a.plan_code}"] [data-addon-credits]`).forEach((n) => { n.textContent = new Intl.NumberFormat('es').format(a.monthly_credits); });
  }
  $$('[data-annual-months]').forEach((n) => { if (policy.annual_discount_months) n.textContent = String(policy.annual_discount_months); });
  if (!anyYear) {
    // Todavía no hay planes anuales vendibles: no se ofrece el interruptor
    document.querySelector('.toggle-row')?.setAttribute('hidden', '');
    interval = 'month';
  }
  render();
}

render();
load().then(apply).catch(() => { /* se conservan los valores estáticos */ });

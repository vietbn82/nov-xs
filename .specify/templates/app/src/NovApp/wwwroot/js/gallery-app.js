// Design Studio controller for theme-gallery.html: pick a layout archetype and a theme, preview them live.
// Layouts come from gallery-layouts.js; theme names and swatches are read from the theme files themselves.
import { LAYOUT_MARKUP } from './gallery-layouts.js';

export const LAYOUTS = Object.keys(LAYOUT_MARKUP).map((id) => ({ id, name: id.replace(/(^|-)(\w)/g, (_, s, c) => (s && ' ') + c.toUpperCase()) }));
export const THEMES = [
  'neo-dark', 'deep-space', 'universal-light', 'universal-dark', 'fantasy-arcane', 'forest-emerald', 'cyber-neon', 'nordic-frost',
  'sunset-amber', 'editorial-swiss', 'fintech-sapphire', 'retro-terminal', 'aurora-borealis', 'pastel-modern', 'tokyo-night',
  'luxury-monochrome', 'coffee-roast', 'crimson-forge', 'ocean-abyss', 'vapor-synth', 'solar-clean', 'dracula-vamp'
].map((id) => ({ id, name: id }));

const $ = (selector) => document.querySelector(selector);
const state = { layout: LAYOUTS[0].id, theme: THEMES[0].id };

// Bundled previews (theme-manager.ps1) inline the CSS as window.THEMES_CSS / window.LAYOUTS_CSS; apps fetch it.
async function loadCss(kind, id) {
  const bundled = kind === 'theme' ? window.THEMES_CSS?.[id] : window.LAYOUTS_CSS?.[id];
  if (bundled) return bundled;
  const res = await fetch(kind === 'theme' ? `themes/${id}.css` : `layouts/layout-${id}.css`);
  if (!res.ok) throw new Error(`${kind} ${id}: HTTP ${res.status}`);
  return res.text();
}
const token = (css, name) => css.match(new RegExp(`${name}:\\s*([^;]+);`))?.[1].trim() ?? '';

function markActive(container, id) {
  container.querySelectorAll('[data-id]').forEach((el) => el.setAttribute('aria-pressed', String(el.dataset.id === id)));
}

export async function applyTheme(id) {
  state.theme = id;
  $('#theme-tokens').textContent = await loadCss('theme', id);
  $('#active-theme-name').textContent = THEMES.find((t) => t.id === id)?.name ?? id;
  markActive($('#theme-picker'), id);
}

export async function applyLayout(id) {
  state.layout = id;
  const css = await loadCss('layout', id);
  $('#layout-styles').textContent = css;
  $('#active-layout-name').textContent = css.match(/Pattern:\s*(.+)/)?.[1] ?? id;
  $('#preview-stage').innerHTML = `<div class="app-shell app-shell--${id}">${LAYOUT_MARKUP[id]()}</div>`;
  markActive($('#layout-picker'), id);
}

function renderPickers() {
  $('#layout-picker').innerHTML = LAYOUTS.map((l) =>
    `<button type="button" class="layout-pill" data-id="${l.id}" aria-pressed="false">${l.name}</button>`).join('');
  $('#theme-picker').innerHTML = THEMES.map((t) =>
    `<button type="button" class="theme-card" data-id="${t.id}" aria-pressed="false">
       <span class="l-split"><strong data-role="name">${t.name}</strong>
         <span class="swatch-row" aria-hidden="true"><span class="swatch" data-role="bg"></span><span class="swatch" data-role="primary"></span></span></span>
     </button>`).join('');
  $('#layout-picker').addEventListener('click', (e) => { const b = e.target.closest('[data-id]'); if (b) applyLayout(b.dataset.id); });
  $('#theme-picker').addEventListener('click', (e) => { const b = e.target.closest('[data-id]'); if (b) applyTheme(b.dataset.id); });
}

// Fill names and swatches from each theme's own tokens (no duplicated colour table to drift).
async function hydrateThemeCards() {
  await Promise.all(THEMES.map(async (t) => {
    const css = await loadCss('theme', t.id).catch(() => '');
    t.name = css.match(/Nov-XS Theme:\s*(.+?)\s*\(/)?.[1] ?? t.id;
    const cardEl = $(`#theme-picker [data-id="${t.id}"]`);
    cardEl.querySelector('[data-role="name"]').textContent = t.name;
    cardEl.querySelector('[data-role="bg"]').style.background = token(css, '--color-bg-root');
    cardEl.querySelector('[data-role="primary"]').style.background = token(css, '--color-primary');
  }));
}

$('#copy-cmd-btn').addEventListener('click', async () => {
  const cmd = `./vibe.ps1 layout apply ${state.layout}; ./vibe.ps1 theme apply ${state.theme}`;
  await navigator.clipboard?.writeText(cmd).catch(() => {});
  window.AppToast?.show({ title: `Copied: ${cmd}`, variant: 'success' });
});

Object.assign(window, { LAYOUTS, THEMES, applyTheme, applyLayout });
renderPickers();
await Promise.all([applyTheme(state.theme), applyLayout(state.layout), hydrateThemeCards()]);
window.galleryReady = true;
window.dispatchEvent(new Event('gallery-ready'));

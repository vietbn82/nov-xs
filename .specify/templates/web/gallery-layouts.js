// Preview markup for every layout archetype in .specify/layouts (one entry per layout-<id>.css).
// Each preview uses that layout's own classes so the browser suite really exercises its CSS.

const actions = (primary, secondary) =>
  `<div class="l-cluster"><button type="button" class="btn">${primary}</button><button type="button" class="btn btn--ghost">${secondary}</button></div>`;
const card = (title, body, badge = 'Live') =>
  `<div class="card l-stack"><div class="card__header"><h3 class="card__title">${title}</h3><span class="badge">${badge}</span></div><p class="card__subtitle">${body}</p></div>`;
const assistant = (title = 'Assistant') =>
  `<div class="card l-stack"><div class="card__header"><h3 class="card__title">${title}</h3><span class="badge">AI SSE</span></div><app-ai-assistant></app-ai-assistant></div>`;
const rows = (...items) =>
  `<ul class="item-list">${items.map(([text, state]) => `<li class="item-row"><span>${text}</span><span class="badge">${state}</span></li>`).join('')}</ul>`;
const sampleRows = rows(['Quarterly planning notes', 'Done'], ['Customer interview synthesis', 'In progress'], ['Release checklist', 'Queued']);

export const LAYOUT_MARKUP = {
  'bento-grid': () => `
    <div class="bento-hero"><span class="bento-hero__tag">Operations deck</span>
      <h2 class="bento-hero__title">Bento command deck</h2>
      <p class="bento-hero__lede">Asymmetric tiles for live metrics, a task console and an assistant.</p>${actions('New task', 'Review')}</div>
    ${[['Open tasks', '12'], ['Cycle time', '3.4 d'], ['Throughput', '48 / wk']].map(([label, num]) =>
      `<div class="bento-tile bento-span-4"><span class="bento-tile__label">${label}</span><span class="bento-tile__num">${num}</span></div>`).join('')}
    <div class="bento-span-8 card l-stack"><div class="card__header"><h3 class="card__title">Task console</h3><span class="badge">SQLite WAL</span></div>
      <div class="bento-console">${['Spec drafted', 'Tests written', 'Slice shipped'].map((s, i) =>
        `<div class="bento-console__row"><span class="bento-console__step">[0${i + 1}]</span> ${s}</div>`).join('')}</div></div>
    <div class="bento-span-4">${assistant()}</div>`,

  'centered-hero': () => `
    <div class="hero-centered"><span class="hero-centered__badge">✨ Production ready</span>
      <h2 class="hero-centered__title">Ship focused features without the bloat.</h2>
      <p class="hero-centered__lede">Vertical slices, isolated components and a resilient AI fallback out of the box.</p>
      <div class="hero-centered__actions"><button type="button" class="btn">Get started</button><button type="button" class="btn btn--ghost">Read the docs</button></div></div>
    <div class="hero-stage"><div class="card__header"><h3 class="card__title">Workspace</h3><span class="badge">Stage 1</span></div>
      <div class="hero-stage__grid">${card('Library', '24 ready-to-use templates.')}${assistant()}</div></div>`,

  'split-masthead': () => `
    <div class="masthead-split"><div class="masthead-editorial"><span class="masthead-editorial__tag">Editorial masthead</span>
      <h2 class="masthead-editorial__title">Plans. Built for speed.</h2>
      <p class="masthead-editorial__sub">Bold typography with a compact controller beside it.</p>${actions('Launch', 'Specs')}</div>
      <div class="masthead-controller"><input class="input-field" type="text" value="Roadmap Q3" aria-label="Plan name" />${assistant('Controller')}</div></div>
    <div class="metadata-ribbon">${[['99.8%', 'Uptime'], ['120 ms', 'p95 latency'], ['48', 'Slices'], ['WAL', 'Storage']].map(([v, l]) =>
      `<div class="metadata-ribbon__item"><span class="metadata-ribbon__val">${v}</span><span class="metadata-ribbon__lbl">${l}</span></div>`).join('')}</div>`,

  'ledger-dossier': () => `
    <div class="ledger-header"><h2 class="ledger-header__title">Records ledger</h2><button type="button" class="btn">New entry</button></div>
    <div class="ledger-docket">
      <aside class="docket-sidebar"><strong>Filters</strong><input class="input-field" type="search" placeholder="Search records…" aria-label="Search records" />
        <button type="button" class="btn btn--ghost">All records</button><button type="button" class="btn btn--ghost">Open only</button></aside>
      <div class="docket-main"><div class="ledger-table-wrap">${sampleRows}</div>${assistant()}</div></div>`,

  'catalog-showcase': () => `
    <div class="catalog-ticker">New: offline AI fallback for every slice</div>
    <div class="catalog-nav-tier"><strong>Catalog</strong><div class="catalog-tabs">${['All', 'Templates', 'Components'].map((t, i) =>
      `<button type="button" class="catalog-tab${i ? '' : ' is-active'}">${t}</button>`).join('')}</div></div>
    <div class="catalog-featured"><div class="l-stack"><h2 class="card__title">Featured: Slice starter</h2><p class="card__subtitle">Spec, API, tests and UI in one command.</p></div><button type="button" class="btn">Install</button></div>
    <div class="catalog-grid">${card('Forms kit', 'Validated inputs.')}${card('Data table', 'Sortable rows.')}${assistant()}</div>`,

  'magazine-shelf': () => `
    <div class="shelf-header"><div class="shelf-header__meta"><span>Edition 12</span><span>Weekly</span></div>
      <h2 class="shelf-statement">Small apps, carefully made, shipped every week.</h2></div>
    <div class="shelf-plank">${['Design notes', 'Field reports', 'Changelog'].map((t) =>
      `<article class="plank-card"><strong>${t}</strong><p class="card__subtitle">Short read · 4 min</p><button type="button" class="btn btn--ghost">Open</button></article>`).join('')}</div>
    ${assistant()}`,

  'sidebar-deck': () => `
    <aside class="deck-sidebar"><strong>Mission control</strong><nav class="deck-sidebar__nav" aria-label="Deck">${['Overview', 'Tasks', 'Reports', 'Settings'].map((t, i) =>
      `<a href="#${t.toLowerCase()}" class="deck-nav-item${i ? '' : ' is-active'}">${t}</a>`).join('')}</nav></aside>
    <div class="deck-main"><div class="deck-hud-bar"><span class="deck-hud-badge">● Online</span><span class="deck-hud-badge">Latency 42 ms</span></div>
      <div class="l-grid">${card('Telemetry', 'All systems nominal.')}${assistant()}</div></div>`,

  'fluid-split': () => `
    <div class="fluid-toolbar"><h2 class="card__title">Projects</h2><div class="segmented-control" role="group" aria-label="View">${['List', 'Board', 'Timeline'].map((t, i) =>
      `<button type="button" class="segmented-btn${i ? '' : ' is-active'}" aria-pressed="${!i}">${t}</button>`).join('')}</div></div>
    <div class="fluid-panes"><div class="pane-master">${card('Active projects', 'Three projects in flight.')}<div class="card">${sampleRows}</div></div>
      <aside class="pane-inspector"><strong>Inspector</strong><app-ai-assistant></app-ai-assistant></aside></div>`,

  'arcane-codex': () => `
    <div class="codex-crest"><span class="codex-rune" aria-hidden="true">✦</span><h2 class="codex-title">The Codex</h2><p class="card__subtitle">Quests, lore and spells in one tome.</p></div>
    <div class="codex-tome"><p class="card__subtitle">Chapter I: Foundations</p><div class="codex-deck">${card('Quest log', 'Three quests active.')}${assistant('Oracle')}</div></div>`,

  'zen-masonry': () => `
    <div class="zen-banner"><h2 class="card__title">Calm workspace</h2><span class="zen-leaf-badge">🌿 Focus mode</span></div>
    <div class="zen-stream">${['Morning pages', 'Reading list', 'Garden plan'].map((t) =>
      `<article class="zen-card"><strong>${t}</strong><p class="card__subtitle">A gentle card that flows with the stream.</p></article>`).join('')}${assistant()}</div>`
};

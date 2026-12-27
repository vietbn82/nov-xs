// Browser tests for the Sample slice: `vibe check` runs every tests/e2e/*.e2e.mjs against the real app (Kestrel +
// SQLite + the offline AI agent) in headless Chrome, with real clicks and key presses. The database is shared by all
// tests of one run, so each test makes its own items and never expects an empty list.
// t: open(path) · click(sel) · type(sel, text) · press(key) · until(fn, ...args) · eval(fn, ...args) · text(sel)
//    · api(method, path, body) · assert(cond, msg). Full reference: .agents/skills/ui-dod-audit/scripts/e2e-runner.mjs
const slice = 'slice-sample';

const loaded = (s) => {
  const host = document.querySelector(s);
  return host && !host.querySelector('.skeleton') && host.querySelector('.empty-state, [data-role="title"]');
};

export default {
  'add, rename and delete an item with mouse and keyboard': async (t) => {
    await t.open('/');
    await t.until(loaded, slice);

    await t.type(`${slice} [data-role="input"]`, 'Sample e2e item');
    await t.press('Enter');
    const item = await t.until(async () => (await (await fetch('/api/sample')).json()).find((i) => i.title === 'Sample e2e item'));
    await t.until((s, id, title) => document.querySelector(`${s} [data-role="title"][data-id="${id}"]`)?.textContent === title, slice, item.id, 'Sample e2e item');
    const count = await t.text(`${slice} [data-role="count"]`);
    t.assert(Number(count) === (await t.api('GET', '/api/sample')).length, `count badge says ${count}`);

    await t.click(`${slice} button[data-action="edit"][data-id="${item.id}"]`);
    await t.until((s) => document.activeElement?.matches(`${s} [data-role="edit-input"]`), slice);
    await t.type(`${slice} [data-role="edit-input"]`, 'Sample e2e item renamed');
    await t.press('Enter');
    await t.until((s, id) => document.querySelector(`${s} [data-role="title"][data-id="${id}"]`)?.textContent === 'Sample e2e item renamed', slice, item.id);
    t.assert((await t.api('GET', `/api/sample/${item.id}`)).title === 'Sample e2e item renamed', 'the rename did not reach the server');

    await t.click(`${slice} button[data-action="delete"][data-id="${item.id}"]`);
    await t.until((s, id) => !document.querySelector(`${s} [data-role="title"][data-id="${id}"]`), slice, item.id);
  },

  'an item the assistant adds shows up after the user approves it': async (t) => {
    await t.open('/');
    await t.until(loaded, slice);
    await t.eval(() => window.TopLayer.openModal('app-ai-drawer'));

    await t.type('#app-ai-drawer app-ai-assistant input', 'add Sample via agent to sample');
    await t.press('Enter');
    await t.click('#app-ai-drawer .ai-approval .btn--ai'); // Approve
    await t.until(() => document.querySelector('#app-ai-drawer [role="log"]')?.getAttribute('aria-busy') === 'false' && !document.querySelector('#app-ai-drawer .ai-approval'));

    // The slice list refreshes itself: no reload, no extra click.
    await t.until((s) => [...document.querySelectorAll(`${s} [data-role="title"]`)].some((el) => el.textContent === 'Sample via agent'), slice);
  },
};

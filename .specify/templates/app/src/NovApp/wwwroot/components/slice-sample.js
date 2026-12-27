// Isolated Vertical Slice Web Component Template
// Enforces 4-state completeness (Loading, Empty, Populated, Error) and scoped this.querySelector() isolation.
// CRUD against /api/sample: create (form), inline edit (Edit -> Enter saves, Escape/blur cancels), delete.
// Reloads when another component changes data (the AI assistant dispatches 'app:data-changed' after an approved write).
import { escapeHtml, send, fieldInputs, readFields, fillFields, fieldSummary } from '/js/slice-kit.js';

// Typed fields beyond the title, mirroring SaveSampleRequest in SampleModels.cs (types: js/slice-kit.js).
const FIELDS = [];

class SliceSample extends HTMLElement {
  fields = FIELDS; // read by tests and the browser suite
  items = new Map();
  editingId = null;
  loadCtrl = null;

  onDataChanged = () => this.loadItems();

  connectedCallback() {
    document.addEventListener('app:data-changed', this.onDataChanged);
    if (!this.hasAttribute('rendered')) {
      this.setAttribute('rendered', 'true');
      this.classList.add('slice-host'); // custom elements are display:inline by default
      this.apiBase = '/api/sample';
      this.renderShell();
      this.bindEvents();
    }
    this.loadItems();
  }

  disconnectedCallback() {
    document.removeEventListener('app:data-changed', this.onDataChanged);
    this.loadCtrl?.abort();
  }

  renderShell() {
    this.innerHTML = `
      <section class="card l-stack" aria-labelledby="heading-sample">
        <div class="card__header">
          <h2 id="heading-sample" class="card__title">Sample</h2>
          <span class="badge" data-role="count">0</span>
        </div>
        <p class="card__subtitle">Sample vertical slice</p>
        <form data-role="form" class="input-group">
          <input data-role="input" class="input-field" type="text" placeholder="Add new sample item..." required maxlength="200" aria-label="New Sample title" />
          <button type="submit" data-role="submit" class="btn">Add</button>
          ${FIELDS.length ? `<div class="field-grid">${fieldInputs(FIELDS)}</div>` : ''}
        </form>
        <ul data-role="list" class="item-list">
          <li class="skeleton" aria-hidden="true"></li>
        </ul>
      </section>
    `;
  }

  bindEvents() {
    const form = this.querySelector('[data-role="form"]');
    const input = this.querySelector('[data-role="input"]');
    const submitBtn = this.querySelector('[data-role="submit"]');
    const listEl = this.querySelector('[data-role="list"]');

    form.addEventListener('submit', async (e) => {
      e.preventDefault();
      const title = input.value.trim();
      if (!title) return;
      submitBtn.disabled = true;
      try {
        await send('POST', this.apiBase, { title, ...readFields(form, FIELDS) });
        form.reset();
        window.AppToast?.show({ title: 'Saved to Sample', variant: 'success' });
        await this.loadItems();
      } catch (err) {
        await this.onWriteError(err, 'Unable to save item.');
      } finally {
        submitBtn.disabled = false;
      }
    });

    listEl.addEventListener('click', (e) => {
      const btn = e.target.closest('button[data-action]');
      if (!btn || btn.disabled) return;
      if (btn.dataset.action === 'retry') this.loadItems();
      if (btn.dataset.action === 'edit') this.startEdit(btn.dataset.id);
      if (btn.dataset.action === 'delete') this.deleteItem(btn);
    });

    // Inline edit form: submit saves, Escape or leaving the field cancels.
    listEl.addEventListener('submit', (e) => {
      if (e.target.matches('[data-role="edit-form"]')) {
        e.preventDefault();
        this.saveEdit(e.target);
      }
    });
    listEl.addEventListener('keydown', (e) => {
      if (e.key === 'Escape' && this.editingId) {
        e.preventDefault();
        this.cancelEdit(true);
      }
    });
    // Focus left the edit form for whatever the user clicked: restore the row in place (no re-render, so that click lands).
    listEl.addEventListener('focusout', (e) => {
      const form = e.target.closest('[data-role="edit-form"]');
      if (form && !form.contains(e.relatedTarget) && !e.target.disabled) this.cancelEdit();
    });
  }

  // Optimistic concurrency: writes send the version we rendered; 412 means someone else saved first.
  etagOf(id) {
    const version = this.items.get(id)?.version;
    return version ? `"${version}"` : undefined;
  }

  async onWriteError(err, fallback) {
    if (err.status === 412 || err.status === 404) {
      const title = err.status === 404 ? 'Deleted elsewhere; showing the latest items.' : 'Changed elsewhere; showing the latest version.';
      window.AppToast?.show({ title, variant: 'info' });
      await this.loadItems();
      return;
    }
    window.AppToast?.show({ title: err.message ? `${fallback} ${err.message}` : fallback, variant: 'danger' });
  }

  startEdit(id) {
    const item = this.items.get(id);
    if (!item) return;
    if (this.editingId) this.cancelEdit();
    const titleEl = this.querySelector(`[data-role="title"][data-id="${CSS.escape(id)}"]`);
    if (!titleEl) return;
    this.editingId = id;
    const form = Object.assign(document.createElement('form'), { className: 'edit-form' });
    form.dataset.role = 'edit-form';
    form.innerHTML = `<input data-role="edit-input" class="input-field" type="text" required maxlength="200" aria-label="Edit title of ${escapeHtml(item.title)}" />` +
      (FIELDS.length ? `<div class="field-grid">${fieldInputs(FIELDS, item)}</div><button type="submit" class="btn">Save</button>` : '');
    titleEl.replaceWith(form);
    form.parentElement.querySelector('.item-meta')?.setAttribute('hidden', '');
    const input = form.querySelector('input');
    input.value = item.title;
    input.focus();
    input.select();
  }

  async saveEdit(form) {
    const id = this.editingId;
    const input = form.querySelector('[data-role="edit-input"]');
    const title = input.value.trim();
    if (!id || !title) return;
    // PUT replaces the item: send the cached item back with the edits, so fields this UI doesn't show survive.
    const body = { ...this.items.get(id), title, ...readFields(form, FIELDS) };
    const controls = [...form.elements];
    controls.forEach((el) => (el.disabled = true));
    try {
      await send('PUT', `${this.apiBase}/${encodeURIComponent(id)}`, body, this.etagOf(id));
      if (this.editingId === id) this.editingId = null; // the user may already be editing another row
      window.AppToast?.show({ title: 'Item updated', variant: 'success' });
      await this.loadItems();
      if (this.focusLost()) this.focusAction('edit', id);
    } catch (err) {
      if (err.status === 412 || err.status === 404) {
        if (this.editingId === id) this.editingId = null;
      } else {
        controls.forEach((el) => (el.disabled = false));
        input.focus();
      }
      await this.onWriteError(err, 'Unable to update item.');
    }
  }

  // Puts the title back in place of the edit form; only this row changes, so other rows' buttons stay clickable.
  cancelEdit(focus = false) {
    const id = this.editingId;
    if (!id) return;
    this.editingId = null;
    const form = this.querySelector('[data-role="edit-form"]');
    const item = this.items.get(id);
    if (form && item) {
      const titleEl = document.createElement('span');
      Object.assign(titleEl.dataset, { role: 'title', id });
      titleEl.textContent = item.title;
      form.replaceWith(titleEl);
      titleEl.parentElement.querySelector('.item-meta')?.removeAttribute('hidden');
    }
    if (focus) this.focusAction('edit', id);
  }

  async deleteItem(btn) {
    const id = btn.dataset.id;
    const index = [...this.items.keys()].indexOf(id);
    btn.disabled = true;
    try {
      await send('DELETE', `${this.apiBase}/${encodeURIComponent(id)}`, null, this.etagOf(id));
      window.AppToast?.show({ title: 'Item removed', variant: 'info' });
      await this.loadItems();
      // The focused button is gone: keyboard users continue at the next row (or the add field), not at <body>.
      const next = [...this.items.keys()][Math.min(index, this.items.size - 1)];
      if (this.focusLost()) next ? this.focusAction('delete', next) : this.querySelector('[data-role="input"]').focus();
    } catch (err) {
      btn.disabled = false;
      await this.onWriteError(err, 'Unable to delete item.');
    }
  }

  focusLost() {
    return !document.activeElement || document.activeElement === document.body;
  }

  focusAction(action, id) {
    this.querySelector(`button[data-action="${action}"][data-id="${CSS.escape(id)}"]`)?.focus();
  }

  async loadItems() {
    // A newer load (or disconnect) aborts the previous one, so a slow stale response never wins.
    this.loadCtrl?.abort();
    const ctrl = (this.loadCtrl = new AbortController());
    const listEl = this.querySelector('[data-role="list"]');
    try {
      const res = await fetch(this.apiBase, { signal: ctrl.signal });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const items = await res.json();
      this.items = new Map(items.map((item) => [item.id, item]));
      // Keep an open edit (and what was typed) across a background reload, unless the item is gone.
      const form = this.editingId && this.items.has(this.editingId) && this.querySelector('[data-role="edit-form"]');
      const draft = form && form.querySelector('[data-role="edit-input"]:not(:disabled)');
      const keep = draft && { id: this.editingId, value: draft.value, start: draft.selectionStart, end: draft.selectionEnd,
        fields: readFields(form, FIELDS), focus: document.activeElement?.dataset.field };
      this.editingId = null; // before replacing the list: removing a focused edit field fires focusout
      this.renderItems();
      if (keep) {
        this.startEdit(keep.id);
        const edit = this.querySelector('[data-role="edit-form"]');
        const input = edit.querySelector('[data-role="edit-input"]');
        input.value = keep.value;
        input.setSelectionRange(keep.start, keep.end);
        fillFields(edit, FIELDS, keep.fields);
        if (keep.focus) edit.querySelector(`[data-field="${keep.focus}"]`)?.focus();
      }
    } catch {
      if (ctrl.signal.aborted) return;
      this.editingId = null;
      this.querySelector('[data-role="count"]').textContent = '–';
      listEl.innerHTML =
        '<li class="empty-state">Offline or unable to load items. ' +
        '<button type="button" class="btn btn--ghost" data-action="retry">Retry</button></li>';
    }
  }

  renderItems() {
    const listEl = this.querySelector('[data-role="list"]');
    // ponytail: the badge counts the loaded page (API default limit 50); add a total when lists outgrow it.
    this.querySelector('[data-role="count"]').textContent = String(this.items.size);
    if (this.items.size === 0) {
      listEl.innerHTML = '<li class="empty-state">No items yet. Add your first one above.</li>';
      return;
    }
    listEl.innerHTML = [...this.items.values()]
      .map((item) => {
        const id = escapeHtml(item.id);
        const title = escapeHtml(item.title);
        return (
          `<li class="item-row"><div class="item-main"><span data-role="title" data-id="${id}">${title}</span>${fieldSummary(item, FIELDS)}</div>` +
          `<div class="l-cluster">` +
          `<button type="button" class="btn btn--ghost" data-action="edit" data-id="${id}" aria-label="Edit ${title}">✎</button>` +
          `<button type="button" class="btn btn--ghost" data-action="delete" data-id="${id}" aria-label="Delete ${title}">✕</button>` +
          `</div></li>`
        );
      })
      .join('');
  }
}

if (!customElements.get('slice-sample')) {
  customElements.define('slice-sample', SliceSample);
}

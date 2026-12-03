// Isolated Vertical Slice Web Component Template
// Enforces 4-state completeness (Loading, Empty, Populated, Error) and scoped this.querySelector() isolation.
// CRUD against /api/sample: create (form), inline edit (Edit -> Enter saves, Escape/blur cancels), delete.

class SliceSample extends HTMLElement {
  items = new Map();
  editingId = null;
  loadCtrl = null;

  connectedCallback() {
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
        </form>
        <ul data-role="list" class="item-list" aria-live="polite">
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
        await this.send('POST', this.apiBase, { title });
        input.value = '';
        window.AppToast?.show({ title: 'Saved to Sample', variant: 'success' });
        await this.loadItems();
      } catch {
        window.AppToast?.show({ title: 'Unable to save item.', variant: 'danger' });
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
        this.cancelEdit();
      }
    });
    listEl.addEventListener('focusout', (e) => {
      if (e.target.matches('[data-role="edit-input"]') && !e.target.disabled) this.cancelEdit();
    });
  }

  async send(method, url, body) {
    const res = await fetch(url, {
      method,
      headers: body ? { 'Content-Type': 'application/json' } : undefined,
      body: body ? JSON.stringify(body) : undefined
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res;
  }

  startEdit(id) {
    const item = this.items.get(id);
    const titleEl = this.querySelector(`[data-role="title"][data-id="${CSS.escape(id)}"]`);
    if (!item || !titleEl) return;
    if (this.editingId) this.cancelEdit();
    this.editingId = id;
    const form = document.createElement('form');
    form.dataset.role = 'edit-form';
    form.innerHTML = `<input data-role="edit-input" class="input-field" type="text" required maxlength="200" aria-label="Edit title of ${this.escapeHtml(item.title)}" />`;
    titleEl.replaceWith(form);
    const input = form.querySelector('input');
    input.value = item.title;
    input.focus();
    input.select();
  }

  async saveEdit(form) {
    const id = this.editingId;
    const input = form.querySelector('input');
    const title = input.value.trim();
    if (!id || !title) return;
    input.disabled = true;
    try {
      // PUT replaces the item, so send the cached notes back unchanged.
      await this.send('PUT', `${this.apiBase}/${encodeURIComponent(id)}`, { title, notes: this.items.get(id)?.notes ?? null });
      this.editingId = null;
      window.AppToast?.show({ title: 'Item updated', variant: 'success' });
      await this.loadItems();
      this.focusAction('edit', id);
    } catch {
      input.disabled = false;
      input.focus();
      window.AppToast?.show({ title: 'Unable to update item.', variant: 'danger' });
    }
  }

  cancelEdit() {
    const id = this.editingId;
    if (!id) return;
    this.editingId = null;
    this.renderItems();
    this.focusAction('edit', id);
  }

  async deleteItem(btn) {
    btn.disabled = true;
    try {
      await this.send('DELETE', `${this.apiBase}/${encodeURIComponent(btn.dataset.id)}`);
      window.AppToast?.show({ title: 'Item removed', variant: 'info' });
      await this.loadItems();
    } catch {
      btn.disabled = false;
      window.AppToast?.show({ title: 'Unable to delete item.', variant: 'danger' });
    }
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
      this.editingId = null;
      this.renderItems();
    } catch {
      if (ctrl.signal.aborted) return;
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
        const id = this.escapeHtml(item.id);
        const title = this.escapeHtml(item.title);
        return (
          `<li class="item-row"><span data-role="title" data-id="${id}">${title}</span>` +
          `<div class="l-cluster">` +
          `<button type="button" class="btn btn--ghost" data-action="edit" data-id="${id}" aria-label="Edit ${title}">✎</button>` +
          `<button type="button" class="btn btn--ghost" data-action="delete" data-id="${id}" aria-label="Delete ${title}">✕</button>` +
          `</div></li>`
        );
      })
      .join('');
  }

  escapeHtml(value) {
    return String(value).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
  }
}

if (!customElements.get('slice-sample')) {
  customElements.define('slice-sample', SliceSample);
}

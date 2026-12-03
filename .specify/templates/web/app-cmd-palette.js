// Command palette (<app-cmd-palette>): Ctrl/⌘+K opens it, Ctrl/⌘+J opens the AI drawer.
// ARIA combobox pattern: focus stays in the input, arrows move aria-activedescendant, Enter runs the highlighted command.

const mod = /mac|iphone|ipad/i.test(navigator.userAgentData?.platform ?? navigator.platform) ? '⌘' : 'Ctrl ';

const COMMANDS = [
  { id: 'open-ai', label: 'Open AI assistant', hint: `${mod}J`, run: (t) => window.TopLayer?.openModal('app-ai-drawer', t) },
  { id: 'open-inspector', label: 'Open inspector drawer', hint: 'Drawer', run: (t) => window.TopLayer?.openModal('app-inspector-drawer', t) },
  {
    id: 'audit-ui',
    label: 'Run live UI geometry audit',
    hint: 'Audit',
    run: () => {
      const report = window.UiHealthProbe?.runAudit();
      window.AppToast?.show(report?.passed
        ? { title: `UI audit passed (${report.interactiveCount} controls at ${report.viewport})`, variant: 'success' }
        : { title: `UI audit found ${report?.issues?.length ?? 1} issue(s); see console`, variant: 'danger' });
      if (!report?.passed) console.table(report?.issues ?? []);
    }
  },
  { id: 'open-scalar', label: 'Open Scalar API reference', hint: 'API', run: () => window.open('/scalar/v1', '_blank', 'noopener') }
];

class AppCmdPalette extends HTMLElement {
  #onKeyDown = (e) => {
    if (!(e.ctrlKey || e.metaKey)) return;
    const key = e.key.toLowerCase();
    if (key === 'k') { e.preventDefault(); this.open(); }
    if (key === 'j') { e.preventDefault(); window.TopLayer?.openModal('app-ai-drawer'); }
  };

  connectedCallback() {
    window.addEventListener('keydown', this.#onKeyDown);
    if (this.dialogEl) return;

    this.innerHTML = `
      <dialog id="app-cmd-dialog" class="cmd-dialog" aria-label="Command palette" closedby="any">
        <div class="app-dialog__panel l-stack">
          <input class="input-field" type="text" role="combobox" aria-expanded="true" aria-controls="app-cmd-list"
                 aria-autocomplete="list" aria-label="Search commands" placeholder="Type a command…" autocomplete="off" />
          <ul id="app-cmd-list" class="item-list" role="listbox" aria-label="Commands"></ul>
        </div>
      </dialog>`;
    this.dialogEl = this.querySelector('dialog');
    this.inputEl = this.querySelector('input');
    this.listEl = this.querySelector('ul');

    this.inputEl.addEventListener('input', () => this.render());
    this.inputEl.addEventListener('keydown', (e) => this.onInputKey(e));
    this.listEl.addEventListener('click', (e) => {
      const option = e.target.closest('[role="option"]');
      if (option) this.run(option.dataset.cmd);
    });
    this.listEl.addEventListener('pointermove', (e) => {
      const option = e.target.closest('[role="option"]');
      if (option) this.highlight(this.options().indexOf(option));
    });
    // Light-dismiss fallback for engines without closedby (the panel fills the dialog box).
    if (!('closedBy' in HTMLDialogElement.prototype)) {
      this.dialogEl.addEventListener('click', (e) => e.target === this.dialogEl && window.TopLayer?.closeModal(this.dialogEl.id));
    }
    this.render();
  }

  disconnectedCallback() {
    window.removeEventListener('keydown', this.#onKeyDown);
  }

  open(trigger = document.activeElement) {
    window.TopLayer?.openModal('app-cmd-dialog', trigger);
    this.inputEl.value = '';
    this.render();
    this.inputEl.focus();
  }

  options() {
    return [...this.listEl.querySelectorAll('[role="option"]')];
  }

  render() {
    const query = this.inputEl.value.trim().toLowerCase();
    this.matches = COMMANDS.filter((c) => c.label.toLowerCase().includes(query));
    this.listEl.innerHTML = this.matches.length
      ? this.matches.map((c) => `
          <li id="app-cmd-${c.id}" role="option" class="cmd-item" data-cmd="${c.id}" aria-selected="false">
            <span>${c.label}</span><kbd class="kbd">${c.hint}</kbd>
          </li>`).join('')
      : '<li class="empty-state" role="presentation">No matching commands.</li>';
    this.highlight(0);
  }

  highlight(index) {
    const options = this.options();
    this.active = options.length ? (index + options.length) % options.length : -1;
    options.forEach((o, i) => o.setAttribute('aria-selected', String(i === this.active)));
    const current = options[this.active];
    if (current) {
      this.inputEl.setAttribute('aria-activedescendant', current.id);
      current.scrollIntoView({ block: 'nearest' });
    } else {
      this.inputEl.removeAttribute('aria-activedescendant');
    }
  }

  onInputKey(e) {
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      this.highlight(this.active + (e.key === 'ArrowDown' ? 1 : -1));
    } else if (e.key === 'Enter' && this.active >= 0) {
      e.preventDefault();
      this.run(this.matches[this.active].id);
    }
  }

  run(id) {
    const trigger = this.dialogEl._returnFocusEl;
    window.TopLayer?.closeModal(this.dialogEl.id);
    COMMANDS.find((c) => c.id === id)?.run(trigger);
  }
}

if (!customElements.get('app-cmd-palette')) customElements.define('app-cmd-palette', AppCmdPalette);

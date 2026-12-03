// Modal dialog (<app-dialog dialog-id="x" heading="Title">content</app-dialog>) on native <dialog> + window.TopLayer.
// <app-drawer> extends this class (see app-drawer.js).

export const escapeHtml = (value) => String(value).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

export class AppDialog extends HTMLElement {
  static kind = 'dialog';
  static lightDismiss = false; // modal forms keep Esc-only dismissal so a stray click can't discard input

  connectedCallback() {
    if (this.hasAttribute('rendered')) return;
    this.setAttribute('rendered', '');

    const { kind, lightDismiss } = this.constructor;
    const id = (this.getAttribute(`${kind}-id`) || `app-${kind}`).replace(/[^\w-]/g, '');
    const heading = escapeHtml(this.getAttribute('heading') ?? this.getAttribute('title') ?? 'Details');
    this.removeAttribute('title'); // a host title attribute would show as a tooltip over the whole dialog
    const content = [...this.childNodes];

    this.innerHTML = `
      <dialog id="${id}" class="app-${kind}" aria-labelledby="${id}-title" ${lightDismiss ? 'closedby="any"' : ''}>
        <div class="app-dialog__panel">
          <div class="l-split app-dialog__header">
            <h2 id="${id}-title" class="app-dialog__title">${heading}</h2>
            <button type="button" class="btn btn--ghost" data-close aria-label="Close">✕</button>
          </div>
          <div class="l-stack app-dialog__body"></div>
        </div>
      </dialog>`;

    this.querySelector('.app-dialog__body').append(...content);
    this.querySelector('[data-close]').addEventListener('click', () => window.TopLayer?.closeModal(id));

    // closedby="any" is native light dismiss; older engines get the backdrop-click fallback.
    // The panel fills the dialog box, so only clicks on the ::backdrop target <dialog> itself.
    const dialog = this.querySelector('dialog');
    if (lightDismiss && !('closedBy' in HTMLDialogElement.prototype)) {
      dialog.addEventListener('click', (e) => e.target === dialog && window.TopLayer?.closeModal(id));
    }
  }
}

if (!customElements.get('app-dialog')) customElements.define('app-dialog', AppDialog);

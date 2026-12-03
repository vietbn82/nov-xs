// Toast stack (<app-toast>) rendered in the top layer via popover="manual", so it stays above open <dialog>s.
// Danger toasts are role="alert"; hover/focus pauses auto-dismiss; every toast has a close button.

class AppToast extends HTMLElement {
  connectedCallback() {
    if (this.stackEl) return;
    this.innerHTML = '<section class="app-toast-stack" popover="manual" aria-label="Notifications" aria-live="polite"></section>';
    this.stackEl = this.firstElementChild;
  }

  show({ title, variant = 'info', durationMs = 4000 }) {
    if (!this.stackEl) return;
    // Re-enter the top layer so the stack sits above any dialog opened since the last toast.
    if (this.stackEl.matches(':popover-open')) this.stackEl.hidePopover();
    this.stackEl.showPopover();

    const toast = document.createElement('div');
    toast.className = `app-toast app-toast--${variant}`;
    toast.setAttribute('role', variant === 'danger' ? 'alert' : 'status');
    toast.innerHTML = '<span></span><button type="button" class="btn btn--ghost" aria-label="Dismiss notification">✕</button>';
    toast.firstElementChild.textContent = title;

    let remaining = durationMs;
    let startedAt = 0;
    let timer = 0;
    const dismiss = () => {
      clearTimeout(timer);
      toast.remove();
      if (!this.stackEl.children.length) this.stackEl.hidePopover();
    };
    const resume = () => {
      if (timer || toast.matches(':hover, :focus-within')) return;
      startedAt = Date.now();
      timer = setTimeout(dismiss, remaining);
    };
    const pause = () => {
      if (!timer) return;
      clearTimeout(timer);
      timer = 0;
      remaining -= Date.now() - startedAt;
    };
    toast.addEventListener('pointerenter', pause);
    toast.addEventListener('focusin', pause);
    toast.addEventListener('pointerleave', () => setTimeout(resume));
    toast.addEventListener('focusout', () => setTimeout(resume));
    toast.lastElementChild.addEventListener('click', dismiss);

    this.stackEl.append(toast);
    resume();
  }
}

if (!customElements.get('app-toast')) customElements.define('app-toast', AppToast);

window.AppToast = {
  show(options) {
    document.querySelector('app-toast')?.show(typeof options === 'string' ? { title: options } : options);
  }
};

// Toast stack (<app-toast>) rendered in the top layer via popover="manual", so it stays above open <dialog>s.
// A modal <dialog> makes the rest of the page inert (no clicks, hidden from screen readers) even where a popover is
// drawn above it, so while one is open the stack lives inside it and moves back when it closes.
// Danger toasts are role="alert"; hover/focus pauses auto-dismiss; every toast has a close button.

class AppToast extends HTMLElement {
  connectedCallback() {
    if (this.stackEl) return;
    this.innerHTML = '<section class="app-toast-stack" popover="manual" aria-label="Notifications" aria-live="polite"></section>';
    this.stackEl = this.firstElementChild;
  }

  // Moves the stack into the topmost open modal (or back home) and re-enters the top layer above everything open.
  place() {
    const modal = [...document.querySelectorAll('dialog[open]')].filter((d) => d.matches(':modal')).at(-1);
    const home = modal ?? this;
    if (this.stackEl.parentElement !== home) {
      home.append(this.stackEl); // moving an open popover closes it
      modal?.addEventListener('close', () => this.place(), { once: true });
    }
    if (this.stackEl.matches(':popover-open')) this.stackEl.hidePopover();
    if (this.stackEl.children.length) this.stackEl.showPopover();
  }

  show({ title, variant = 'info', durationMs = 4000 }) {
    if (!this.stackEl) return;
    this.place();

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
    if (!this.stackEl.matches(':popover-open')) this.stackEl.showPopover();
    resume();
  }
}

if (!customElements.get('app-toast')) customElements.define('app-toast', AppToast);

window.AppToast = {
  show(options) {
    document.querySelector('app-toast')?.show(typeof options === 'string' ? { title: options } : options);
  }
};

// App header (<app-header brand="Name" active="home">): brand, primary nav and overlay launchers.
// Labels collapse to icons in narrow containers (see .app-header__label in styles.css).
import { escapeHtml } from './app-dialog.js';

const isMac = /mac|iphone|ipad/i.test(navigator.userAgentData?.platform ?? navigator.platform);

class AppHeader extends HTMLElement {
  connectedCallback() {
    if (this.hasAttribute('rendered')) return;
    this.setAttribute('rendered', '');

    const brand = escapeHtml(this.getAttribute('brand') || 'App');
    const home = (this.getAttribute('active') || 'home') === 'home';

    this.innerHTML = `
      <header class="app-header">
        <div class="app-header__inner">
          <a href="/" class="app-header__brand" aria-label="${brand} home">
            <span class="app-header__accent" aria-hidden="true">◆</span>
            <span>${brand}</span>
          </a>
          <nav class="app-header__nav" aria-label="Primary">
            <a href="/" class="app-header__link app-header__label ${home ? 'is-active' : ''}" ${home ? 'aria-current="page"' : ''}>Workspace</a>
            <button type="button" class="btn btn--ai" data-open="app-ai-drawer" aria-label="Open AI assistant" aria-keyshortcuts="${isMac ? 'Meta+J' : 'Control+J'}">
              <span aria-hidden="true">✨</span><span class="app-header__label">AI</span>
            </button>
            <button type="button" class="btn btn--ghost" data-open="cmd" aria-label="Open command palette" aria-keyshortcuts="${isMac ? 'Meta+K' : 'Control+K'}">
              <span aria-hidden="true">⌕</span><span class="app-header__label">Command</span>
              <kbd class="kbd app-header__label">${isMac ? '⌘K' : 'Ctrl K'}</kbd>
            </button>
            <button type="button" class="btn btn--ghost" data-open="app-inspector-drawer" aria-label="Open inspector">
              <span aria-hidden="true">ⓘ</span><span class="app-header__label">Inspector</span>
            </button>
          </nav>
        </div>
      </header>`;

    this.querySelector('nav').addEventListener('click', (e) => {
      const target = e.target.closest('[data-open]')?.dataset.open;
      if (target === 'cmd') document.querySelector('app-cmd-palette')?.open(e.target.closest('button'));
      else if (target) window.TopLayer?.openModal(target, e.target.closest('button'));
    });
  }
}

if (!customElements.get('app-header')) customElements.define('app-header', AppHeader);

// Runtime UI Geometry & Anti-Breakage Health Probe (Nov-XS)
// Detects horizontal overflow, off-screen clipping, overlapping controls, <44px touch targets, and overlay collisions.

const describe = (el) =>
  `<${el.tagName.toLowerCase()}${el.id ? `#${el.id}` : ''}${el.classList[0] ? `.${el.classList[0]}` : ''}> "${(el.getAttribute('aria-label') || el.textContent || '').trim().slice(0, 24)}"`;

export const UiHealthProbe = {
  runAudit() {
    const issues = [];

    // 1. Check horizontal viewport overflow
    const docWidth = document.documentElement.scrollWidth;
    const winWidth = document.documentElement.clientWidth;
    if (docWidth > winWidth + 1) {
      issues.push({
        type: 'HORIZONTAL_OVERFLOW',
        detail: `Document scrollWidth (${docWidth}px) exceeds viewport (${winWidth}px).`
      });
    }

    // 2. Check visible interactive elements for off-screen bounds, <44px touch target & bounding-box collisions
    const controls = Array.from(
      document.querySelectorAll('button, a[href], input, select, textarea, [role="button"]')
    ).filter((el) => {
      const style = window.getComputedStyle(el);
      const rect = el.getBoundingClientRect();
      return style.display !== 'none' && style.visibility !== 'hidden' && rect.width > 0 && rect.height > 0;
    });

    // Use the visible part of each control: content scrolled out of an overflow container can't collide.
    const visibleRect = (el) => {
      let { left, top, right, bottom } = el.getBoundingClientRect();
      for (let p = el.parentElement; p && p !== document.documentElement; p = p.parentElement) {
        const s = window.getComputedStyle(p);
        if (s.overflowX === 'visible' && s.overflowY === 'visible') continue;
        const c = p.getBoundingClientRect();
        left = Math.max(left, c.left); top = Math.max(top, c.top); right = Math.min(right, c.right); bottom = Math.min(bottom, c.bottom);
      }
      return { left, top, right, bottom, width: right - left, height: bottom - top };
    };
    // A checkbox or radio inside a <label> is clicked through the whole label: that is its target (WCAG 2.5.8).
    const target = (el) => (el.matches('input[type="checkbox"], input[type="radio"]') && el.closest('label')) || el;
    const rects = controls
      .map((el) => ({ el, rect: target(el).getBoundingClientRect(), visible: visibleRect(target(el)) }))
      .filter(({ visible }) => visible.width > 0 && visible.height > 0);

    for (let i = 0; i < rects.length; i++) {
      const { el, rect } = rects[i];
      if (rect.right > winWidth + 1 || rect.left < -1) {
        issues.push({
          type: 'HORIZONTAL_OVERFLOW',
          detail: `${describe(el)} extends outside horizontal viewport (${Math.round(rect.left)}px..${Math.round(rect.right)}px vs ${winWidth}px).`
        });
      }

      if (rect.height < 44 || rect.width < 44) {
        issues.push({
          type: 'SMALL_TOUCH_TARGET',
          detail: `${describe(el)} (${Math.round(rect.width)}x${Math.round(rect.height)}px) is below 44px target.`
        });
      }

      for (let j = i + 1; j < rects.length; j++) {
        const other = rects[j];
        if (el.contains(other.el) || other.el.contains(el)) continue;
        const dialogA = el.closest('dialog[open]');
        const dialogB = other.el.closest('dialog[open]');
        if (dialogA !== dialogB) continue;

        const a = rects[i].visible;
        const b = other.visible;
        const overlapX = Math.max(0, Math.min(a.right, b.right) - Math.max(a.left, b.left));
        const overlapY = Math.max(0, Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top));
        if (overlapX > 4 && overlapY > 4) {
          issues.push({
            type: 'ELEMENT_OVERLAP',
            detail: `${describe(el)} and ${describe(other.el)} overlap by ${Math.round(overlapX)}x${Math.round(overlapY)}px.`
          });
        }
      }
    }

    // 3. Check Top-Layer exclusivity (at most 1 open dialog)
    const openDialogs = document.querySelectorAll('dialog[open]');
    if (openDialogs.length > 1) {
      issues.push({
        type: 'TOP_LAYER_COLLISION',
        detail: `${openDialogs.length} <dialog> elements are open simultaneously.`
      });
    }

    return {
      passed: issues.length === 0,
      viewport: `${winWidth}x${document.documentElement.clientHeight}`,
      interactiveCount: controls.length,
      issues
    };
  }
};

window.UiHealthProbe = UiHealthProbe;

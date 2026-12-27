---
name: ui-dod-audit
description: >-
  Audits frontend UI, Slice Component Isolation, Anti-Monolith file ceilings, CSS tokens,
  Top-Layer overlay mutual exclusivity, bounding-box overlaps (UiHealthProbe), and backend
  test health against the 4-Point Definition of Done (DoD) Gate. Use before marking any
  feature or UI work complete.
---

# UI & Definition of Done (DoD) Audit

Run this verification gate before claiming any feature slice or UI change is complete. Reference [docs/UI_ANTI_BREAKAGE_SYSTEM.md](../../../docs/UI_ANTI_BREAKAGE_SYSTEM.md) for the 5 Iron Laws of Unbreakable UI.

## Step 1: Run Automated Static, Anti-Monolith, Isolation & Test Auditor

Execute [audit-dod.ps1](./scripts/audit-dod.ps1):

```powershell
pwsh -NoProfile -File .agents/skills/ui-dod-audit/scripts/audit-dod.ps1
```

This script (static, no browser) enforces, for `src/*/wwwroot` excluding `bin`/`obj`:
1. **Anti-Monolith Ceilings**: `index.html <= 150 lines`, all `wwwroot/**/*.{js,css} <= 300 lines`.
2. **Slice Isolation**: Zero `document.getElementById` / `document.querySelector` inside `components/slice-*.js` (use scoped `this.querySelector`).
3. **Token & Animation Purity**: no hex colours in CSS declarations, quoted `style`/`fill`/`stroke` attributes or JS colour assignments; no px `font`/`font-size` outside `clamp()`/`var()`; no numeric `z-index` (use `var(--z-*)`); no `max-height` transitions. Comments are ignored.
4. **Theme Contract**: `tokens.css` and every `themes/*.css` define all custom properties of `.specify/themes/neo-dark.css`, with `--color-*` in `oklch()`.
5. **Secret Hygiene & Tests**: no Google/OpenAI/Anthropic/GitHub-style keys in source, config, `.env` or scripts; `dotnet test` exits `0`; warnings are errors via `TreatWarningsAsErrors` (skip with `-SkipTests`; `./vibe.ps1 check -Quick` is that, in seconds).

`-Hook` is the Claude Code PostToolUse mode the app's `.claude/settings.json` uses: it reads the hook JSON on stdin, audits only after an edit to a `wwwroot` `.css`/`.html`/`.js` file, and exits 2 with the violations on stderr, which Claude Code hands back to the agent.

It does **not** check overlays or geometry; that is Step 2.

## Step 2: Run Live DOM Bounding-Box & Viewport Probe (`375px` & `1440px`)

`./vibe.ps1 check` always runs this and fails when Node.js or Chrome/Edge is missing (`-SkipBrowser` opts out explicitly; never use it to get a green gate):

```powershell
node .agents/skills/ui-dod-audit/scripts/browser-audit.mjs --web-root src/<App>/wwwroot --app-dll src/<App>/bin/Debug/net10.0/<App>.dll   # exit 1 on any failure; artifacts in .ui-audit/
```

It covers every layout and theme at 375px and 1440px (geometry probe + WCAG contrast for text, muted text and button text), the app shell with each overlay open (geometry + accessible name for every interactive control from Chrome's accessibility tree), and behaviour (combobox keyboard flow, backdrop light-dismiss, toast roles, slice create/edit/delete, stale-edit 412 recovery, AI streaming over AG-UI, multi-turn thread, no retry after a 429). Pages are served under the app's production CSP (read from `Program.cs`), so CSP violations fail the run. With `--app-dll` (what `vibe check` passes) it then starts the **real app** on a temp database and repeats the CRUD flow, the AI tool loop and the Approve flow against it (`real-*` checks), so drift between the components and the actual API fails too. Last, it runs the app's own browser tests, `tests/e2e/*.e2e.mjs` (`e2e` checks; runner and the `t` API in [e2e-runner.mjs](./scripts/e2e-runner.mjs)). `vibe slice` adds one per slice; add more for flows the generic checks don't cover. A click on an element another one covers fails the test. The real app's log is saved to `.ui-audit/app.log`. For manual checks in a browser or DevTools MCP:
1. Inspect the page at **Mobile (`375x812`)** and **Desktop (`1440x900`)**.
2. Execute `window.UiHealthProbe.runAudit()` in the browser console (from [ui-health-probe.js](../../../.specify/templates/app/src/NovApp/wwwroot/js/ui-health-probe.js)) and confirm `passed: true`:
   - Zero horizontal overflow (`scrollWidth <= clientWidth`).
   - Zero overlapping interactive controls (`ELEMENT_OVERLAP` bounding-box check).
   - All buttons/inputs meet minimum hit target bounds (`>= 44px`).
   - At most 1 `<dialog>` open at a time.
3. Confirm the browser DevTools console emits **zero** uncaught errors and **zero** failed network requests (`4xx`/`5xx`).

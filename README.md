# Nov-XS: AI-Native Vibe Coding Scaffold (XS / Small Projects)

> **Zero Project Bias · Unbreakable Slice-Isolated UI · Vertical Slice .NET 10 · State-of-the-Art AI (`Microsoft.Extensions.AI` 11 · AG-UI agent · MCP tools)**

`Nov-XS` is a clean, clone-and-go engineering ruleset, executable scaffolding engine, and spec-driven toolkit for building small-to-medium fullstack applications with AI coding agents (Antigravity, Gemini CLI, Claude Code, Cursor, Copilot).

---

## 🛡️ How Nov-XS Permanently Prevents UI Breakage & Regression

See [docs/UI_ANTI_BREAKAGE_SYSTEM.md](docs/UI_ANTI_BREAKAGE_SYSTEM.md) for full details:
1. **Zero Shared DOM/JS State (`<slice-*>` Web Components)**: `index.html` is a thin (`<= 150 line`) App Shell. Every vertical slice generates its own isolated `wwwroot/components/slice-<name>.js` using scoped `this.querySelector()`. Fixing Slice B can **never** break Slice A.
2. **Hard Anti-Monolith Ceilings (Enforced by `audit-dod.ps1`)**: `./vibe.ps1 check` fails if `index.html > 150 lines` or any `wwwroot` `.js`/`.css` file exceeds `300 lines`.
3. **Studio-Grade Dark Craft Out of the Box**: Pre-configured 4-tier `oklch()` surface hierarchy, `1px` specular borders, radial ambient glow, `@container` responsive cards, `.empty-state`, and zero-jank CSS Grid `0fr/1fr` accordions.
4. **Live Bounding-Box Collision Probe (`ui-health-probe.js`)**: `window.UiHealthProbe.runAudit()` verifies zero overlapping buttons/inputs, zero horizontal overflow, and valid touch targets. `./vibe.ps1 check` runs it headlessly at 375px and 1440px for every layout and theme, plus real WCAG contrast and overlay behaviour checks ([`browser-audit.mjs`](.agents/skills/ui-dod-audit/scripts/browser-audit.mjs)).

---

## 🚀 How to Use (Zero Friction)

> **Prerequisites**: [.NET 10 SDK](https://dotnet.microsoft.com/download) and [PowerShell 7+](https://aka.ms/powershell) (`pwsh`). No Docker or database server required. Node.js 22+ and Chrome/Edge run the headless browser checks in `vibe check` (it fails without them; `-SkipBrowser` skips them explicitly) and `theme preview`.

### Option A: Pure AI Chat (0 Commands to Remember)
Just open your AI assistant in this folder and type what you want in plain English:
> **"Build me a habit tracker app"**

The AI automatically infers the project name, scaffolds the `.NET 10` + SQLite `WAL` backend and `<slice-*>` UI, writes the tests, and verifies everything passes.

### Option B: 1-Word Terminal CLI (`./vibe.ps1`)
If you prefer running commands yourself, use [`vibe.ps1`](vibe.ps1):

| What you want | Command |
| :--- | :--- |
| **Start app in new `../MyApp` folder + fresh Git (default)** | `./vibe.ps1 new MyApp` |
| **Start app right here in current folder** | `./vibe.ps1 new MyApp -Here` |
| **Seed the constitution with a mission** | `./vibe.ps1 new MyApp -Mission "Track daily habits"` |
| **Preview / apply themes and layouts** | `./vibe.ps1 theme preview` · `./vibe.ps1 theme apply solar-clean` · `./vibe.ps1 layout apply sidebar-deck` |
| **Add a new feature slice** | `./vibe.ps1 slice Bookmarks` |
| **…with typed fields** (API validation, AI/MCP tool schema, form, list and tests follow) | `./vibe.ps1 slice Books -Fields "Author!, Year:int(1450-2100), Read:bool, Genre:enum(fiction\|science)"` |
| **Remove a slice** (unwires it; platform tests move to another slice) | `./vibe.ps1 slice Books -Remove` |
| **Check this machine** (SDK, Node, Chrome, AI key), with a fix per problem | `./vibe.ps1 doctor` |
| **Run the web app** | `./vibe.ps1 run` |
| **Inner loop**: hot reload + UI audit on every save | `./vibe.ps1 dev` |
| **Run tests + UI health check** | `./vibe.ps1 check` (also runs the app's `tests/e2e` browser tests against the real app) · `-Quick`: static UI audit only, in seconds |
| **Self-test the toolkit (maintainers)** | `./vibe.ps1 selftest` (the CI steps locally) |

Apps ship a Claude Code hook (`.claude/settings.json`): after every edit to a web file the static UI audit runs, and any violation goes straight back to Claude (exit 2) so it fixes it before moving on.

---

## 🗂️ Scaffold Architecture Map

```text
Nov-xs/
├── AGENTS.md                              # Always-on AI agent rules (~4.6 KB); CLAUDE.md imports it
├── .editorconfig                          # Standardized C# 13+ & Web formatting rules
├── .gitignore                             # Clean .NET 10, SQLite WAL & temp-file ignores
├── .agents/                               # Native Antigravity Customizations
│   ├── hooks.json                         # SessionStart hook (lists skills, loads rules)
│   └── skills/
│       ├── vibe-init/                     # 1-command project bootstrapper (SKILL.md + scaffold-project.ps1)
│       ├── lean-slice/                    # Spec-to-TDD vertical slice builder (SKILL.md + new-slice.ps1)
│       ├── ai-slice/                      # Microsoft.Extensions.AI & SIMD vector search workflow
│       └── ui-dod-audit/                  # Anti-monolith, Isolation & DoD auditor (SKILL.md + audit-dod.ps1)
├── .specify/                              # Lean SpecKit Engine & Reference Templates
│   ├── memory/constitution.md             # Zero-bias Project Constitution & Anti-Drift Guardrail
│   ├── scripts/powershell/                # De-bloated SpecKit & Hook PowerShell scripts
│   └── templates/
│       ├── app/                           # Golden app: compilable NovApp + 'Sample' slice that `vibe new`/`vibe slice` copy and rename
│   ├── themes/                            # 22 OKLCH token themes (pure tokens; neo-dark is the reference contract)
│   ├── layouts/                           # 10 layout archetypes (opt in via <main class="app-shell app-shell--<id>">)
│       └── *.md                           # Lean Spec, Plan, Tasks, Checklist & Constitution templates
└── docs/                                  # Reference Engineering Blueprints
    ├── UI_ANTI_BREAKAGE_SYSTEM.md         # 5 Iron Laws of Unbreakable & High-Craft UI
    ├── LEAN_SPECKIT.md                    # Design Tokens, Web Components & Top-Layer rules
    ├── STANDARDIZED_BLUEPRINT.md          # .NET 10 Minimal APIs & SQLite WAL Hybrid Store
    └── AI_ENGINEERING_BLUEPRINT.md        # Microsoft.Extensions.AI, AG-UI agent, MCP, Structured Output & Vector SIMD
```

## License

[MIT](LICENSE). Apps scaffolded with `vibe new` carry the toolkit notice in `.specify/LICENSE`; your app's own license is your choice.

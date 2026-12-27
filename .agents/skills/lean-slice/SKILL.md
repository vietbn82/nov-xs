---
name: lean-slice
description: >-
  Executes the 4-Stage Lean SpecKit workflow (Spec -> Tokens & Web Components ->
  Vertical Slice TDD -> DoD Gate) for creating or updating a feature. Use when the
  user asks to specify, plan, or implement a new feature or vertical slice.
---

# Lean-Slice: Spec-to-TDD Vertical Slice Workflow

Follow these 4 stages in order whenever adding or modifying a feature.

## Stage 1: Scaffold Slice Spec & Skeleton

Run [new-slice.ps1](./scripts/new-slice.ps1) (or `./vibe.ps1 slice <SliceName>`) to create `specs/###-<slice>/` (`spec.md`, `plan.md`, `tasks.md`), the SQLite WAL Vertical Slice (`Models`, `Service`, `Endpoints`, `Tests`), and the isolated `wwwroot/components/slice-<slice>.js` Web Component:

```powershell
pwsh -NoProfile -File .agents/skills/lean-slice/scripts/new-slice.ps1 `
  -SliceName "<PascalCaseSliceName>" `
  -Description "<Concise feature description>"
```

**Typed fields up front** (preferred when the user names the data): `./vibe.ps1 slice Books -Fields "Author!, Year:int(1450-2100), Read:bool, Genre:enum(fiction|science)"`. Grammar `Name[!][:type]` (`!` = required): `text[(max)]`, `longtext[(max)]`, `int[(min-max)]`, `decimal[(min-max)]`, `bool`, `date`, `email`, `url`, `enum(a|b|c)`. Every item also has `Title` (required) and `Notes`. The C# record is the single source of truth: the generator writes the `<Slice>Item` / `Save<Slice>Request` properties with validation attributes and the `const FIELDS = [...]` list in the component, and everything else follows by itself:
- API validation (400 problem details), the AI/MCP `*_create` tool schema (one `request` object), the add/edit form, the list's summary line;
- the tests: `<Slice>TestData.Valid(title)` builds a valid request from the record by reflection, and `Api_TypedFields_RoundTrip_AndAreValidated` checks every field round-trips and every invalid value is a 400.
- To add a field later: a property on both records, a line in `Apply`, an entry in `FIELDS` (the remarks on `<Slice>Item` list them).

**Remove a slice**: `./vibe.ps1 slice <Name> -Remove` deletes its files and unwires `Program.cs` / `index.html`. If it is the slice the platform tests (`tests/<App>.Tests/Infrastructure`) are written against, they move to the first remaining slice. It refuses the last slice, and uncommitted changes unless `-Force`. The spec folder stays.

Then refine `specs/###-<slice>/spec.md` with:
- Prioritized P1 MVP user scenarios (`Given` / `When` / `Then`).
- Exact Minimal API route, Request/Response `record` DTOs, and AI/offline fallback contract.
- UI Layout Topology & **Mutual Exclusivity Matrix** (`<dialog>` vs `popover="auto"` via `window.TopLayer`).
- Visual & Accessibility Contracts (VAC).

## Stage 2: Design Tokens & Isolated `<slice-*>` Web Component

1. Check `wwwroot/css/tokens.css`. Add any new semantic tokens inside `@layer tokens` using `oklch()` colors and `clamp()` typography.
2. Customize the slice's isolated Native Web Component in `wwwroot/components/slice-<slice>.js` using scoped `this.querySelector()` (never `document.getElementById()`), rendering all 4 states (Loading, Empty, Populated, Error). Shared helpers live in `wwwroot/js/slice-kit.js` (`send` with ETags and problem details, `escapeHtml`, `fieldInputs` / `readFields` / `fillFields` / `fieldSummary` driven by `FIELDS`); use them instead of copying code between slices.

## Stage 3: Red-Green-Refactor Vertical Slice TDD

1. **Red**: Expand unit & API integration tests in `tests/<Project>.Tests/Features/<SliceName>Tests.cs` using `xUnit` and `AwesomeAssertions`.
   - API tests use the harness: `await using var app = new TestApp(environment, settings, services);` runs the real app in memory on its own temp SQLite file. `services:` swaps in fakes (an `IChatClient`, a broken store), `app.Logs` holds every log record.
   - Browser tests go in `tests/e2e/<slice>.e2e.mjs` (one per slice from `vibe slice`). `vibe check` runs them in headless Chrome against the real app with real clicks and keys: `t.open`, `t.click`, `t.type`, `t.press`, `t.until`, `t.api`. Each test makes its own data; the database is shared within a run.
2. **Green**:
   - Update `<Slice>Models.cs` (immutable `record` DTOs).
   - Update `<Slice>Service.cs` (primary constructor, `ISliceStore<T>` SQLite WAL persistence, `IChatClient` + deterministic fallback if AI-powered). Log writes with `[LoggerMessage]` methods by id, never titles, notes or other user content.
   - Tool arguments (AI and MCP) skip HTTP validation: call `RecordValidation.Validate(request)` before using them.
   - Update `<Slice>Endpoints.cs` (`MapGroup("/api/<slice>")` returning `TypedResults`) and confirm `app.Map<Slice>Endpoints()` is wired in `Program.cs`.
3. **Wire Frontend**: Connect `wwwroot/components/slice-<slice>.js` to `/api/<slice>` with `try/catch` error handling and `window.AppToast` feedback.

## Stage 4: Definition of Done (DoD) Gate

While working, `./vibe.ps1 dev` runs the app with hot reload and re-runs the static UI audit on every save; `./vibe.ps1 check -Quick` is that audit on demand (seconds). In Claude Code the app's `.claude/settings.json` hook runs it after every edit to a web file and hands violations straight back.

Before you call it done, run the full gate ([`ui-dod-audit`](../ui-dod-audit/SKILL.md)): dotnet tests, static token/isolation audit, the headless browser suite and the app's `tests/e2e` browser tests.
```powershell
pwsh -NoProfile -File ./vibe.ps1 check
```

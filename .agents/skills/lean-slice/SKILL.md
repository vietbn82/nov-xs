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

Then refine `specs/###-<slice>/spec.md` with:
- Prioritized P1 MVP user scenarios (`Given` / `When` / `Then`).
- Exact Minimal API route, Request/Response `record` DTOs, and AI/offline fallback contract.
- UI Layout Topology & **Mutual Exclusivity Matrix** (`<dialog>` vs `popover="auto"` via `window.TopLayer`).
- Visual & Accessibility Contracts (VAC).

## Stage 2: Design Tokens & Isolated `<slice-*>` Web Component

1. Check `wwwroot/css/tokens.css`. Add any new semantic tokens inside `@layer tokens` using `oklch()` colors and `clamp()` typography.
2. Customize the slice's isolated Native Web Component in `wwwroot/components/slice-<slice>.js` using scoped `this.querySelector()` (never `document.getElementById()`), rendering all 4 states (Loading, Empty, Populated, Error).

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

Run the full gate ([`ui-dod-audit`](../ui-dod-audit/SKILL.md)): dotnet tests, static token/isolation audit, the headless browser suite and the app's `tests/e2e` browser tests.
```powershell
pwsh -NoProfile -File ./vibe.ps1 check
```

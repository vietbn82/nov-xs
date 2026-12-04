---
description: "Lean Vertical-Slice TDD & DoD Task List"
---

# Tasks: [FEATURE NAME]

**Input**: `./spec.md` and `./plan.md` in `specs/[###-feature-name]/`  
**Format**: `- [ ] [TaskID] [P?] [Slice] Description with exact file path` (`[P]` = safe to run in parallel)

---

## Phase 1: Design Tokens & Contracts Setup

- [ ] T001 [P] [Tokens] Verify or add required CSS variables (`oklch()` colors, `clamp()` typography, layout bounds) in `src/[ProjectName]/wwwroot/css/tokens.css`
- [ ] T002 [P] [Contracts] Define immutable request/response `record` DTOs and domain models in `src/[ProjectName]/Features/[SliceName]/[Slice]Models.cs`

---

## Phase 2: Backend Vertical Slice (Red-Green-Refactor TDD)

> **Rule**: Write failing `xUnit` + `AwesomeAssertions` tests BEFORE implementing service or endpoint logic.

- [ ] T003 [US1] Write unit & integration tests (happy path, validation errors, offline/AI fallback) in `tests/[ProjectName].Tests/Features/[SliceName]Tests.cs`
- [ ] T004 [US1] Implement service logic (with atomic persistence and `IChatClient` + deterministic fallback if AI-enabled) in `src/[ProjectName]/Features/[SliceName]/[Slice]Service.cs`
- [ ] T005 [US1] Map Minimal API endpoints using `TypedResults` (or `TypedResults.ServerSentEvents`) in `src/[ProjectName]/Features/[SliceName]/[Slice]Endpoints.cs` and wire into `src/[ProjectName]/Program.cs`
- [ ] T006 [US1] Run `dotnet test` and confirm all Phase 2 tests pass (`Green`)

---

## Phase 3: Isolated `<slice-*>` Web Component & Top-Layer UI

- [ ] T007 [P] [US1] Build or update isolated Native Web Component (`customElements.define`) using scoped `this.querySelector()` in `src/[ProjectName]/wwwroot/components/slice-[slice].js`
- [ ] T008 [US1] Wire frontend API calls (`fetch`, or `fetch` + stream reader for SSE, with `try/catch` + `AppToast`) in `src/[ProjectName]/wwwroot/components/slice-[slice].js` and register `<slice-[slice]>` in `src/[ProjectName]/wwwroot/index.html`

---

## Phase 4: 4-Point Definition of Done (DoD) Gate

- [ ] T009 [DoD] **Gate**: `./vibe.ps1 check` exits `0`. It covers dotnet tests with warnings as errors, token/isolation audit, 375px/1440px geometry, WCAG contrast, overlay behaviour and console errors.
- [ ] T010 [DoD] **Manual pass**: Exercise the new slice in the browser (keyboard-only, `Escape` closes overlays) for anything the automated gate can't judge.

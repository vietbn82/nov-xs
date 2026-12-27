---
name: vibe-init
description: >-
  Bootstraps a new small-to-medium (XS/S) fullstack .NET 10 and Native Web Component
  project from the Nov-XS Vibe Coding Scaffold. Use when the user asks to initialize,
  scaffold, or start a new project in this repository.
---

# Vibe-Init: 60-Second Project Bootstrapper

Use this skill to transform the zero-bias `Nov-XS` rules template into a working, tested .NET 10 Vertical Slice + Native Web Components application tailored to the user's idea.

## Step 1: Auto-Infer Inputs (Zero-Interrogation Vibe Rule)

Do **NOT** interrogate the user for parameters if they already gave you an idea (e.g., *"build me a habit tracker"*). Automatically infer:
1. **ProjectName** (PascalCase, e.g., `HabitTracker`)
2. **FirstSlice** (PascalCase plural noun, e.g., `Habits`)
3. **Mission** (1-sentence outcome inferred from their prompt)

Only ask if the user literally said *"init"* with zero context about what they are building.

## Step 2: Run the 1-Word Bootstrapper

```powershell
pwsh -NoProfile -File ./vibe.ps1 new "<ProjectName>" "<FirstSlice>" -Mission "<Mission>" [-Fields "<Name[!][:type], ...>"]
```
*(Defaults to creating a brand-new sibling directory `../<ProjectName>` with a fresh Git repo without touching `Nov-xs`; use `-Here` to scaffold in the current folder.)*

This script automatically:
- Updates [`.specify/memory/constitution.md`](../../../.specify/memory/constitution.md) with the project name and mission.
- Copies the **golden app** [`.specify/templates/app/`](../../../.specify/templates/app/) (a real, compilable `NovApp` with one `Sample` slice) and renames `NovApp`/`Sample`/`sample` to your project, first slice and route: `<ProjectName>.slnx`, `src/<ProjectName>/` (Program.cs, Infrastructure, AI endpoints, wwwroot shell and components) and `tests/<ProjectName>.Tests/`.
- Copies the chosen theme as `tokens.css` and the chosen layout as `layout.css` (plus every theme/layout for the Design Studio gallery).
- Invokes `new-slice.ps1` to generate `specs/001-<first-slice>/` (`spec.md`, `plan.md`, `tasks.md`) and the complete `<FirstSlice>` vertical slice + `xUnit` tests.

## Step 3: Customize Domain Logic & Verify DoD Gate

1. Tailor `specs/001-<first-slice>/spec.md` and `src/<ProjectName>/Features/<FirstSlice>/` to the user's specific domain fields. Faster: infer them from the request and pass `-Fields` (grammar in the [lean-slice skill](../lean-slice/SKILL.md)); the record, validation, AI/MCP tool schema, form and tests are generated to match.
2. Run the DoD gate **inside the new app** (the template folder has no app, so running it there checks nothing):
   ```powershell
   Set-Location ../<ProjectName>
   pwsh -NoProfile -File ./vibe.ps1 check   # dotnet tests + static UI audit + headless browser suite
   ```

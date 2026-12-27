@AGENTS.md

## Claude Code notes

- Skills live in `.agents/skills/<name>/SKILL.md` (vibe-init, lean-slice, ai-slice, ui-dod-audit, ui-theme). Read the matching one before starting that kind of task.
- Done means `./vibe.ps1 check` exits 0 inside the app folder (dotnet tests + static UI audit + headless browser suite + `tests/e2e` browser tests).
- Toolkit maintainers: app code lives in the golden app `.specify/templates/app/` (a real `NovApp` project with one `Sample` slice). Edit it there and run `dotnet test --solution .specify/templates/app/NovApp.slnx`; `vibe new` / `vibe slice` copy it and rename `NovApp`/`Sample`/`sample` everywhere, even inside identifiers (`sampleRows` would break), so use those tokens only where they mean the app or the slice. Before a PR, run `./vibe.ps1 selftest` in the toolkit: the CI steps locally (golden tests, a fresh app with a second slice, its full gate, a strict upgrade).

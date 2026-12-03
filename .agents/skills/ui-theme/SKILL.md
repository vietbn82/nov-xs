---
name: ui-theme
description: >-
  Manages, previews, and applies studio-grade UI themes for Nov-XS applications.
  Supports 22+ hand-crafted OKLCH design archetypes (Deep Space, Universal Light/Dark,
  Fantasy Arcane, Forest Emerald, Cyber Neon, and more), interactive browser gallery
  preview, and 100% unbreakable token switching. Use when the user asks to change,
  preview, customize, or explore UI themes and styles.
---

# UI-Theme: Studio-Grade Theme Management & Preview Skill

Nov-XS treats UI themes as **first-class, zero-breakage CSS design contracts**. All themes live in `.specify/themes/` as pure `@layer tokens` files. Switching themes never touches HTML components, C# models, or backend endpoints.

## 1. Quick CLI Commands via `vibe.ps1`

| Command | Action |
| :--- | :--- |
| `./vibe.ps1 theme preview` | Opens the interactive visual preview gallery in your default browser |
| `./vibe.ps1 theme list` | Lists all 22+ available themes with archetype descriptions and status |
| `./vibe.ps1 theme apply <Name>` | Switches the active project theme to `<Name>` and verifies DoD compliance |
| `./vibe.ps1 new <App> -Theme <Name>` | Scaffolds a new project with the chosen theme (or `-Theme pick` for gallery) |

## 2. The 22 Studio-Grade Archetypes

1. **`neo-dark`** (reference token contract; new apps default to `deep-space`): Raycast / Linear dark mode (Obsidian, Electric Indigo, Magenta AI).
2. **`deep-space`**: Cosmic void, Starlight Cyan, Nebula Violet glow.
3. **`universal-light`**: Apple & Stripe clean high-contrast minimalist light mode.
4. **`universal-dark`**: Vercel & GitHub dark slate developer mode.
5. **`fantasy-arcane`**: Ancient gilding, Arcane Gold, Dragon Crimson, dark parchment.
6. **`forest-emerald`**: Deep moss, Lush Emerald, warm earth wood (Kombai hero-web-4 style).
7. **`cyber-neon`**: Cyberpunk 2077, Hot Magenta, Electric Teal (Kombai hero-web-73 style).
8. **`nordic-frost`**: Scandinavian Arctic minimalism, glacier blue, soft silver.
9. **`sunset-amber`**: Warm terracotta dusk, rich sunset amber (Kombai hero-web-18 style).
10. **`editorial-swiss`**: Bauhaus International Typographic Style, pure monochrome, signal red.
11. **`fintech-sapphire`**: Mercury & Stripe corporate trust, deep sapphire, mint (Kombai hero-web-23 style).
12. **`retro-terminal`**: 1980s Phosphor CRT Green matrix terminal on pitch black.
13. **`aurora-borealis`**: Iridescent emerald, violet & cyan atmospheric gradient mesh (Kombai hero-web-67 style).
14. **`pastel-modern`**: Playful Notion & Clay SaaS, soft cream oat, lavender, mint.
15. **`tokyo-night`**: Akihabara neon nightscape, midnight indigo, electric pink & cyan.
16. **`luxury-monochrome`**: High-fashion runway pitch black and liquid platinum.
17. **`coffee-roast`**: Artisanal espresso, warm caramel, cream, sepia leather.
18. **`crimson-forge`**: Industrial heavy basalt slate, molten lava orange & forge red.
19. **`ocean-abyss`**: Deep sea trench, bioluminescent aqua, dark marine (Kombai hero-web-128 style).
20. **`vapor-synth`**: 1984 Retrowave synthwave, neon sunset fuchsia, grid glow.
21. **`solar-clean`**: High-energy sunny daylight, radiant solar amber, crisp white.
22. **`dracula-vamp`**: Iconic developer Dracula dark mode (dark slate, radiant purple, toxic green).

## 3. Workflow for Agents

When a user asks to change, explore, or pick a UI theme:
1. If the user wants to see options visually, run `./vibe.ps1 theme preview` to launch the browser gallery.
2. If the user specifies a style (e.g. *"make it look like deep space"* or *"I want a clean light theme"*), recommend the exact archetype:
   - Deep Space $\rightarrow$ `deep-space`
   - Clean Light $\rightarrow$ `universal-light` or `nordic-frost`
   - Fantasy $\rightarrow$ `fantasy-arcane`
   - Forest $\rightarrow$ `forest-emerald`
   - Cyberpunk $\rightarrow$ `cyber-neon`
3. Apply the theme via `./vibe.ps1 theme apply <ThemeName>` and run `./vibe.ps1 check` to confirm 0 DoD violations.

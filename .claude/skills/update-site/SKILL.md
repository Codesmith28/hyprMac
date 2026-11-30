---
name: update-site
description: Update the hyprMac website to match the project's current state (version, features, install, CLI, shortcuts, logo). Use when the user asks to update the site or webpage.
disable-model-invocation: true
---

# Update the hyprMac site

The site is a static page: plain HTML and CSS, no build step.

- **Source:** `web/` (`index.html`, `style.css`, `animations.css`, icons). It lives on the `feat/web-preview` branch. If `web/` has since landed on `main`, use `main`.
- **Live copy:** the `gh-pages` branch, with the same files at its root. GitHub Pages serves it at https://codesmith28.github.io/hyprMac/. There is no CI for it.
- **Style rules:** `.agents/skills/update-showcase/SKILL.md` on `feat/web-preview` (`git show origin/feat/web-preview:.agents/skills/update-showcase/SKILL.md`). Follow them: monospace, flat dark palette, `<kbd class="kbd">` keycaps, vector SVG animations. Its verification script still checks the old `git clone ... make install` command, so update that check to the curl one-liner.

## Steps

1. **Get the source.** Run `git fetch origin`. Make a worktree so the current branch stays untouched: `git worktree add .worktrees/site origin/feat/web-preview`. Work there, on a new branch off `feat/web-preview`.
2. **Read the truth** from the release branch or `main`, whichever is newest:
   - `CHANGELOG.md`: version and what changed.
   - `README.md` and `docs/USAGE.md`: install, the `hyprmac` command, shortcuts, requirements.
   - `macos/Resources/Info.plist`: `CFBundleShortVersionString` is the version.
   - `config/init.lua.example`: the default config block.
   - `assets/`: the logo (`logo.svg`, `logo-light.svg`, `logo-dark.svg`).
3. **Sync `web/`.** Compare the page against the sources and fix only what is out of date:
   - Version, if the page shows one.
   - Install block: `curl -fsSL https://raw.githubusercontent.com/Codesmith28/hyprMac/main/install.sh | sh`, with source builds as `make install`. Keep the copy button working.
   - The `hyprmac` command: `--update`, `--uninstall`, `--reload`.
   - Shortcuts and the cheatsheet table, including `⌥⇧⌘F` for fullscreen.
   - The config block, requirements and make targets.
   - Logo and favicons: use `assets/logo*.svg` and regenerate `web/icon.svg` and the PNG icons from the logo if it changed.
   - Never invent features. If the code or docs don't say it, don't put it on the page.
4. **Keep the existing style.** Reuse the page's classes and layout. Add or remove rows and sections the same way the current ones are built. No new fonts, libraries or colors.
5. **Preview.** Run `python3 -m http.server 8000 -d web` and open http://localhost:8000. Check light and dark themes and a phone-width window. Then run the verification script from the update-showcase skill.
6. **Show the user** the diff and the preview. Stop and wait for their OK.

## Deploy (only after the user says yes)

1. Commit on the source branch and push it.
2. `git worktree add .worktrees/pages origin/gh-pages`, then `rsync -a --delete --exclude .git web/ .worktrees/pages/`. Keep `.nojekyll`.
3. Commit there as `deploy: <what changed>` and push to `gh-pages`. Pages rebuilds in about a minute.
4. Remove the temporary worktrees.

Never push, deploy or open a PR without the user's OK.

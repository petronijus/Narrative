# Narrative — instructions for coding agents

Narrative is a collaborative presentation editor (web, Pixi renderer, Yjs
documents over Hocuspocus) with an agentic layer: every user capability is a
command in `packages/commands`, which agents reach over MCP. This file is for
every coding agent (Claude Code, Cursor, Codex, …); humans start at
`README.md`.

Read before changing code: `docs/testing-strategy.md` (what the suites
cover), `docs/agents.md` (areas and their owners), `SETUP.md` (setup,
toolchain, troubleshooting). The agentic layer is planned in
`docs/plans/agentic-layer.md` (A0–A5 done, the plan complete; handoffs
in `docs/handoff/`). A5 (the deck builder, restyle and PDF export; built,
released in 0.12.0) is recorded in `docs/plans/a5-deck-builder.md`, A4
(style packs, released in 0.11.1) in `docs/plans/a4-style-packs.md`, each
final state in that file's "Where we stand". Folder
sharing (folder roles, linked component media) is planned in
`docs/plans/folder-sharing.md` (ADR 0013); faster test loops in
`docs/plans/dev-speed.md`; the render worker (phase A3: the agent sees
slides, PNG export, server thumbnails) in `docs/plans/a3-render-worker.md`;
the desktop app (Electron, offline work) in `docs/plans/desktop-app.md`
(ADR 0015, `docs/desktop.md`).

## Hard rules

- **State = Yjs only.** No parallel React state for object data. New
  mutations go in `packages/slide-model/src/mutations.ts`.
- **Every user capability is a command** (ADR 0010). A new mutation, route,
  control or object property also needs a command in `packages/commands`
  (zod input, model-quality description, runnable examples); agents reach
  Narrative only through that registry (MCP, ADR 0011). The parity guards
  fail the build otherwise; a capability deliberately not for agents goes in
  `packages/commands/src/parity/allowlist.ts` with a reason. The editor
  writes documents only through `useCommand()` (the one-door lint rule,
  `apps/web/eslint.one-door.js`; nothing pending since A2.13, 2026-09-30).
  Every shortcut, menu item and toolbar button names an action in
  `apps/web/src/actions/catalog.ts`: the commands that carry its effect,
  or why it is editor-only (`actions/catalog.test.ts`).
- **Object locks are editor-only.** `locked` stops canvas
  drag/resize/nudge/delete for a person; commands and agents ignore it.
- **Render = SceneGraph diff only.** No direct Pixi mutations outside
  `apps/web/src/renderer/`.
- **Animation = DSL only.** Compile through `packages/animation/`, never call
  GSAP from a component.
- **Custom upload metadata goes in the tus JSON body**, not headers (browser
  CORS strips custom `X-Narrative-*` headers).
- **Hocuspocus settings**: `unloadImmediately: false` + `debounce: 2000`
  (the lifecycle test enforces it).
- Documents are written on the server only through the sync server
  (`apps/server/src/services/liveDocs.ts`), never as rows under a loaded
  document; one-time document migrations go in
  `apps/server/src/services/dataMigrations.ts`. Anything that replaces a
  document's state instead of editing it (a restore, a rebuild) bumps its
  epoch (`hocuspocus/documentEpoch.ts`), and a restore of the database
  follows `docs/deploy.md` → Restoring the database, or browsers' local
  copies merge the old content back (ADR 0017).
- All code, comments, docs, logs, commit messages and UI strings are in
  English.
- Secrets: `.env` and `infra/.env.prod` are SOPS-encrypted in the private
  overlay (`scripts/secrets-decrypt.sh`, key in 1Password); never commit,
  print or log them.

## Commands

`just` is the only entry point; `just` alone lists every recipe. The recipes
wrap the package.json scripts (run by Bun) and add what the machine needs (the tsx loader for
ESLint on Ubuntu's Node, the system Chrome for Playwright on Ubuntu 26.04).

| Command                                          | What it does                                                                                                                                                                              |
| ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `just setup`                                     | install dependencies and git hooks, check the toolchain                                                                                                                                   |
| `just check`                                     | fast lane (~40 s): formatting, types, lint, docs check, every unit test (contract, parity, eval replays), the capability manifest                                                         |
| `just ci`                                        | full gate: `check` + `integration` + `e2e` + `perf-gate` (the counter budgets; needs `just dev`)                                                                                          |
| `just docs-review`                               | the docs agent corrects the docs for everything changed since its last review; before a commit that will be pushed (the pre-push hook refuses without it)                                 |
| `just fmt`                                       | format everything (`tools/dev/format.sh`: ESLint --fix + Prettier)                                                                                                                        |
| `just test [pkg…]`                               | unit tests, all or some workspace packages (`just test server web`)                                                                                                                       |
| `just services` / `just dev`                     | docker services / web :5173 + server :3001 (WebSocket :3002) + video and render workers                                                                                                   |
| `just e2e [args]`                                | Playwright against the dev stack (`just e2e -g "folder-tokens"`)                                                                                                                          |
| `just e2e-affected [--list]`                     | the e2e specs the current change needs (the table below, as `tools/dev/e2e-affected.py`)                                                                                                  |
| `just e2e-smoke`                                 | five specs (~10 s): the app boots, paints, presents and opens a share link                                                                                                                |
| `just perf-counters` / `just perf-accept <id…>`  | perf harness: coverage guard and counter budgets / accept a bench's latest result as its budget and baseline (`docs/plans/perf-harness.md`)                                               |
| `just perf [ids…] [--mode prod\|dev\|profiling]` | perf benches (`apps/web/e2e/perf`) vs this machine's baseline; `just perf-compare A B` interleaves two revisions, `just perf-profile <id>` adds a CPU profile (`packages/perf/README.md`) |
| `just desktop-tauri` / `just tauri <command>`    | the Tauri window against the dev stack / an agent acting in that same window (macOS; `just tauri help`, `apps/desktop-tauri/README.md`)                                                   |
| `just eval [args]`                               | agent eval, headless Claude Code — costs subscription usage                                                                                                                               |
| `just capabilities`                              | regenerate the capability manifest and the Claude Code plugin                                                                                                                             |
| `just bump X.Y.Z` / `just deploy vX.Y.Z`         | release versions / images, the tagged tree to the VM, deploy, verify (`docs/deploy.md`)                                                                                                   |

There is no hosted CI. `just ci` is the CI, run on the Linux desktop, the
MacBook or the Omarchy desktop; nothing gates a push but the pre-push hook
(the docs review, then `just check`). A change is done when `just check` is green plus the rows
below that match it.

## When to run what

| Files touched                                                                                                                         | Also run                                                                                                                                                                                                                                                              |
| ------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/commands/**`, or any new/changed user capability (control, shortcut, menu item, route, object property, slide-model export) | `just capabilities` (commit its output) and the `agent-parity` agent (plan §9, ADR 0010)                                                                                                                                                                              |
| `packages/commands/playbooks/**`, MCP prompts, command descriptions/schemas/examples                                                  | `just eval` (before a release too); `just eval --filter <id> --record` when a scenario or command behaviour changes on purpose (`tests/agent-eval/README.md`)                                                                                                         |
| Drizzle stores (`apps/server/src/**/*Store.ts`, `mcp/oauth/store.ts`, `agent/runStore.ts`), migrations                                | `just integration` (writes rows into the dev Postgres)                                                                                                                                                                                                                |
| `apps/web/src/renderer/**` or Pixi code                                                                                               | `just e2e -g "renderer-visual\|inspector-flows"`                                                                                                                                                                                                                      |
| `apps/web/src/ui/**`, `apps/web/src/components/**`                                                                                    | `just e2e -g "<feature>"`                                                                                                                                                                                                                                             |
| Keyboard shortcuts, focus scope, drag/drop                                                                                            | `just e2e -g "keyboard-shortcuts"`                                                                                                                                                                                                                                    |
| `apps/server/src/pptx/**`                                                                                                             | `just pptx-roundtrip <real deck>` — target 0 differences; **5 pre-existing on 2026-09-26** (0.9.26–0.9.29, not bisected): add none (`apps/server/src/pptx/README.md`)                                                                                                 |
| Auth, sharing, folders, cascade-delete                                                                                                | `just e2e -g "destructive-flows"`                                                                                                                                                                                                                                     |
| Yjs mutations, Hocuspocus, sync                                                                                                       | `just e2e -g "multi-client-collab"` (flaky 2026-09-26 → 2026-10-14: its clients were driven before the editor route had loaded; 40/40 under 6 workers since)                                                                                                          |
| `apps/desktop/**`, `apps/web/src/desktop/**`, `packages/shared/src/desktop.ts`                                                        | `just test desktop web`; packaging, protocol, update or fuse changes: `just desktop-dist` and the per-OS checks in `docs/desktop.md`                                                                                                                                  |
| Bundle entry points, dynamic imports, vendor chunks                                                                                   | `just size`: per-chunk budgets, then each route's first paint (`apps/web/scripts/routeSizes.mjs`; 2026-10-18: login 125, home 179, folder 259, editor 708, present 584 kB gz — L1/L2 took them from 604 / 604 / 604 / 912 / 823); budgets only go down, grow no route |
| Hot edit / awareness / doc-growth paths                                                                                               | `just load` (warns on > 20% drift from a local `baselines.json`, copied from `tests/load/baselines.example.json` after a clean run)                                                                                                                                   |
| Editor render path (FCP / LCP / TTI), drag/zoom/typing cost                                                                           | `just lighthouse`, `just perf <ids>` (prod), `just perf-compare main .`                                                                                                                                                                                               |
| `packages/slide-model/src/{mutations,slides}.ts` deep changes                                                                         | `just mutate` (~2 min; 49% on 2026-10-14: `mutations.ts` 65%, `slides.ts` 26%) — informational, never gating                                                                                                                                                          |

Run as few e2e specs as the change needs: `just e2e-affected` while
working (it runs the e2e part of this table for the working tree, `--base
REF` for a branch: the specs of every area a changed file belongs to; the
page shell, static files and styles get the smoke set), and the full
`just e2e` (~3 min) once — before a release, or when e2e-affected asks for
it. A shared package, the schema or a source file no area claims runs the
whole suite, and names the file — add a new file's area to `AREAS` in
`tools/dev/e2e-affected.py` rather than living with full runs.

If a command does not exist or fails to start (port collision, missing
service), say so explicitly — never skip it silently. Specs seed their own
folders, decks and components through the API and delete them afterwards;
none may depend on data in a developer's database. Specs take `test` from
`apps/web/e2e/fixtures/test.ts` (lint-enforced), which deletes every deck and
folder a worker's specs created through Playwright's contexts once the
worker is done; components, tokens and media are still the spec's to delete.

## What not to test

Deleted from the suite; do not re-introduce:

- DOM-presence component tests (`getByText('Fill')`,
  `toBeInTheDocument()`) — they break on every UI iteration and catch nothing.
- Pixi renderer unit tests asserting mock-call shapes — sampled-thumbnail
  e2e (`renderer-visual.spec.ts`, `inspector-flows.spec.ts`) replaced them.
- jsdom keyboard-shortcut tests — real keys belong in
  `keyboard-shortcuts.spec.ts`.
- CRDT byte-equality — `Y.encodeStateAsUpdate` is not canonical; compare
  `listSlides()` structurally.

One web test is `it.skip` (the "+ slideIn up" quick button, gone until the
add-preset menu gets direction variants again) and one server test (the
legacy 409 for a non-empty folder); each says why in its file. The other 26
web skips were triaged on 2026-10-16: fixed, rewritten for today's code, or
deleted where e2e covers them or they were DOM-presence tests. A new skip
says why in the file and updates this count.

## Layout

```
apps/web            React editor, Pixi renderer (src/renderer), e2e (e2e/)
apps/server         Fastify API, Hocuspocus, MCP server, services, drizzle/ migrations
apps/video-worker   ffmpeg transcoding (BullMQ)
apps/render-worker  headless Chromium on the render page: slide PNGs (BullMQ, A3)
apps/desktop        the Electron desktop app: a shell that loads the editor from a server (ADR 0015)
apps/desktop-tauri  Tauri prototype of the same shell (not released)
packages/shared     object types and zod schemas
packages/slide-model  Yjs document model and writers
packages/commands   command registry, parity guards, playbooks, capability manifest
packages/animation  animation DSL and GSAP compiler
packages/perf       performance harness: benches, stats, fingerprints, result store, coverage guard
perf/budgets/       committed counter budgets of the perf harness (layer C)
claude-plugin/      the generated `narrative` Claude Code plugin
tests/              agent eval (agent-eval/), load tests, fixtures
infra/              docker compose, deploy and build scripts
tools/dev/          formatter, docs check, docs review, git hook scripts, toolchain doctor
```

## Conventions

- Conventional Commits (`type(scope): summary`), enforced by the commit-msg
  hook; scopes name the area (`agentic`, `pptx`, `editor`, `renderer`,
  `server`, `infra`, `release`). `autosync(<branch>):` commits come from the
  ai-config project autosync and are left alone.
- **No pull requests — commit straight to `main`**; Petr is the only reviewer
  and reads the diff in the terminal. Never `--no-verify`, never force-push.
- **Commit only when Petr says so** ("commit", "push", "ship", "merge",
  "hotovo", "nasaď"); approval to build something is not approval to commit.
- Toolchain: Node ≥ 24.15 (the 24 LTS line the images run), Bun ≥ 1.4.5 (package manager and script runner; `packageManager`, install settings in `bunfig.toml`; `bun test` is not the test suite, `just test` is), Docker with
  compose, xmllint (PPTX schema tests), python3 ≥ 3.9 (hooks, docs check).
  `just doctor` checks them.
- Formatting is automatic (pre-commit hook): Prettier (`.prettierrc`) and
  `eslint --fix` for TypeScript.
- **Versions**: git tag = every package version = GHCR image tag =
  `/version.json` = the plugin's version. A release: `just bump X.Y.Z`, the
  CHANGELOG section, commit → verify the subject → tag → push in one chain,
  then `just gh-release vX.Y.Z` (the GitHub release, from that CHANGELOG
  section) and `just deploy vX.Y.Z`. Production is VM 103 (`docs/deploy.md`: layout,
  access, rollback, the agentic layer's prod config); connecting to a prod
  host needs Petr's consent per host.

Details, per-OS setup and troubleshooting: `SETUP.md`.

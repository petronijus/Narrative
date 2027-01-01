# Narrative task runner — https://just.systems. `just` lists the recipes.
# The fast lane (`just check`, ~40 s) is what the pre-push hook and the
# Claude Code Stop hook run; `just ci` is the full gate. There is no hosted
# CI: these recipes are the CI, run on the Linux desktop, the MacBook or the
# Omarchy desktop. The recipes only wrap the scripts in package.json (run by
# Bun, the package manager: `bun run`) and
# the per-package scripts, adding what each machine needs to run them (the
# tsx loader, the browser for Playwright), so there is one way to run each.

set shell := ["bash", "-euo", "pipefail", "-c"]
# Recipe arguments reach the commands as "$@", quoted as given
# (`just e2e -g "three clients converge"` stays one argument).
set positional-arguments

# Node builds without type stripping (Ubuntu 26.04's) load the TypeScript
# parity table in the ESLint config through tsx (SETUP.md → Troubleshooting).
# Only ESLint gets it: the loader breaks the one-door lint test under vitest.
node_ts := `node -p 'process.features.typescript ?? false' 2>/dev/null || echo false`
eslint_node_options := if node_ts == "false" { "--import=tsx" } else { "" }

# List the recipes
default:
    @just --list --unsorted

# ── setup ────────────────────────────────────────────────────────────────

# One-time setup of a clone on a new machine (idempotent)
setup:
    bun install --frozen-lockfile
    # husky (until 2026-09-30) pointed git at .husky/_; lefthook installs into .git/hooks.
    if [[ "$(git config --get core.hooksPath || true)" == .husky* ]]; then git config --unset core.hooksPath; fi
    lefthook install
    tools/dev/doctor.sh

# Check this machine against the pinned toolchain
doctor:
    tools/dev/doctor.sh

# ── fast lane (~40 s, no dev stack) ────────────────────────────────────

# Formatting, types, lint, the docs check, every unit test (contract, parity, eval replays) and the capability manifest;
# formatting first (seconds, the commonest failure), then the rest side by side (tools/dev/run-parallel.sh)
check: fmt-check
    tools/dev/run-parallel.sh typecheck lint lint-docs test capabilities-check

# Format every file in place (ESLint --fix + Prettier; tools/dev/format.sh)
fmt:
    tools/dev/format.sh --all

# Fail if any file is not formatted
fmt-check:
    tools/dev/format.sh --check --all

# TypeScript in every package; `just typecheck web` (workspace filters) for some
typecheck *filters:
    #!/usr/bin/env bash
    set -euo pipefail
    # Four packages at a time, none waits for another (they read each other's
    # sources, not builds): tools/dev/workspace-run.mjs, which also maps `web`
    # to @narrative/web.
    exec tools/dev/workspace-run.mjs typecheck "$@"

# ESLint in every package (incl. the one-door rule); `just lint web` (workspace filters) for some
lint *filters:
    #!/usr/bin/env bash
    set -euo pipefail
    export NODE_OPTIONS="{{ eslint_node_options }}"
    exec tools/dev/workspace-run.mjs lint "$@"

# The fast lane narrowed to what changed since the last content that passed (what the Claude Code Stop hook runs;
# tools/dev/check-affected.sh); pre-push still runs `just check`
check-affected:
    tools/dev/check-cache.sh run-affected

# Docs name only recipes, files, headings and imports that exist; the e2e map names only specs that exist
lint-docs:
    tools/dev/docs-check.py
    tools/dev/e2e-affected.py --check

# The docs agent goes through every change since its last review (the pre-push hook asks for it)
docs-review:
    tools/dev/docs-review.py run

# Unit tests; `just test server web` (workspace filters) for some packages
test *filters:
    #!/usr/bin/env bash
    set -euo pipefail
    # Worker budget: tools/dev/workspace-run.mjs runs up to four packages at
    # once and each vitest would start a worker per core, so the tests asked
    # for four times the machine; beside tsc and ESLint in `just check` that
    # timed out tests on the 12-thread MacBook (load 85, 2026-10-07). Each
    # vitest gets its share of the cores instead; an explicit
    # VITEST_MAX_WORKERS wins. (Not `bun run --parallel`: it starts every
    # package at once, and a share of the cores per package left the server's
    # tests one worker and three minutes, 2026-11-20.)
    concurrency="$(tools/dev/workspace-run.mjs --count test "$@")"
    cores=$(node -p 'require("os").availableParallelism()')
    export VITEST_MAX_WORKERS="${VITEST_MAX_WORKERS:-$((cores / concurrency > 1 ? cores / concurrency : 1))}"
    # The packages' tests read each other's sources, not builds, so none waits for another
    exec tools/dev/workspace-run.mjs test "$@"

# Fail if the capability manifest or the plugin is stale (fix: `just capabilities`)
capabilities-check:
    bun run --cwd packages/commands capabilities --check
    bun run --cwd packages/commands skill --check

# ── full gate ────────────────────────────────────────────────────────────

# Everything that needs no paid service: fast lane, stores against Postgres, e2e, the perf counter gate (needs `just dev`).
# `size`, `eval`, `load`, `lighthouse` run when a change calls for them (AGENTS.md → When to run what).
ci: check integration e2e perf-gate

# Drizzle stores and migrations against the dev Postgres (writes rows there)
integration: _services
    bun run --cwd apps/server test:integration

# Playwright against the running dev stack; args go to Playwright (`just e2e -g "folder-tokens"`)
e2e *args: _stack
    #!/usr/bin/env bash
    set -euo pipefail
    eval "$(tools/dev/playwright-env.sh)"
    exec bun run --cwd apps/web test:e2e "$@"

# The e2e specs in WebKit — Safari's and macOS WKWebView's engine, what a Tauri shell would draw with (`just e2e-webkit -g "x"`).
# macOS runs Playwright's WebKit natively (`bun run --cwd apps/web playwright install webkit` once); Linux runs it in Playwright's
# own image, whose Ubuntu has the libraries that WebKit build needs, against the dev stack on the host.
e2e-webkit *args: _stack
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ "$(uname)" == Darwin ]]; then
      PW_WEBKIT=1 exec bun run --cwd apps/web test:e2e --project=webkit "$@"
    fi
    version="$(node -p "require('./node_modules/@playwright/test/package.json').version")"
    exec docker run --rm --network host --ipc host --user "$(id -u):$(id -g)" \
      -e HOME=/tmp -e PW_WEBKIT=1 -e CI= -e PERF_RUN -e PERF_IDS -e PERF_MODE -e PERF_SIDES -e PERF_RUNS -e PERF_WARMUP -v "$PWD:$PWD" -w "$PWD/apps/web" \
      "mcr.microsoft.com/playwright:v$version-noble" \
      node ../../node_modules/@playwright/test/cli.js test --project=webkit "$@"

# The smoke set: does the app boot, paint and present at all (~10 s; tools/dev/e2e-affected.py SMOKE)
e2e-smoke *args:
    tools/dev/e2e-affected.py --smoke {{ args }}

# The e2e specs the current change needs (tools/dev/e2e-affected.py: `--base REF`, `--list`; other args go to Playwright)
e2e-affected *args:
    tools/dev/e2e-affected.py {{ args }}

# The dev `.env` sets NODE_ENV=development, which Vite would otherwise build
# with (React's development bundle, ~75 kB more first paint).
# Bundle budgets (size-limit) on a production build
size:
    NODE_ENV=production bun run size

# Agent eval: headless Claude Code against the dev stack — costs subscription usage (`--filter`, `--record`, `--keep`)
eval *args: _stack
    #!/usr/bin/env bash
    set -euo pipefail
    eval "$(tools/dev/playwright-env.sh)"
    exec bun run agent:eval "$@"

# Load tests; warns on drift from tests/load/baselines.json when that local file exists
load:
    bun run load:all

# What an agent command costs on the server, per phase, on a seeded deck in the dev Postgres
# (apps/server/perf/commands.ts: `--slides 100 --commands 200 --batches 10 --folder-live --json out.json`)
perf-commands *args: _services
    LOG_LEVEL="${LOG_LEVEL:-warn}" bun run --cwd apps/server perf:commands "$@"

# The same over real HTTP against the running dev server: the command API and MCP with a token made for the run,
# per phase (Server-Timing / the tool result's _meta), cold and warm, query.render's queue wait and worker time, on
# the 10- and 100-slide scenes; stored as layer S benches `command.*` (apps/server/perf/agentLatency.ts:
# `--sizes 10,100 --surfaces api,mcp --runs 15 --cold 8 --no-render --only <id part> --no-store --json out.json`)
perf-agent *args: _stack
    bun run --silent --cwd apps/server perf:agent "$@"

# Lighthouse (desktop) on a seeded deck's /deck/:id of a production build in front of the dev backend, 5 runs,
# compared with this machine's baseline: a regression fails (bench deck.open.lighthouse; nothing is uploaded)
lighthouse *args: _stack
    bun run --silent --cwd packages/perf perf lighthouse "$@"

# Performance harness, layer C (packages/perf, docs/plans/perf-harness.md): the coverage guard, the committed budgets
# against the benches, and each budget against this machine's latest measured counters
perf-counters:
    bun run --silent --cwd packages/perf perf counters

# Benches against this machine's baselines (packages/perf, docs/plans/perf-harness.md): `just perf [ids…] [--mode
# prod (default)|dev|profiling] [--layer I|C] [--runs N] [--browser webkit] [--swiftshader]`; prod and profiling build into
# apps/web/dist-perf-<mode> and serve it with `vite preview` in front of the dev backend
perf *args: _stack
    #!/usr/bin/env bash
    set -euo pipefail
    eval "$(tools/dev/playwright-env.sh)"
    exec bun run --silent --cwd packages/perf perf run "$@"

# Two revisions (`.` = the working tree) built in worktrees, run interleaved ABAB, verdicts with CIs and counter diffs
perf-compare revA revB *ids: _stack
    #!/usr/bin/env bash
    set -euo pipefail
    eval "$(tools/dev/playwright-env.sh)"
    exec bun run --silent --cwd packages/perf perf compare "$@"

# The first commit in good..bad whose bench regresses against good (perf-compare as the predicate; no git bisect here):
# `[--runs N] [--warmup N] [--metric m[,m…]]` — with --metric only those metrics' regressions or counter changes count
perf-bisect id good bad *args: _stack
    #!/usr/bin/env bash
    set -euo pipefail
    eval "$(tools/dev/playwright-env.sh)"
    exec bun run --silent --cwd packages/perf perf bisect "$@"

# One run of a bench with a CPU profile (CDP), profiling build by default; the .cpuprofile goes next to the results
perf-profile id *args: _stack
    #!/usr/bin/env bash
    set -euo pipefail
    eval "$(tools/dev/playwright-env.sh)"
    exec bun run --silent --cwd packages/perf perf profile "$@"

# The counter gate of `just ci` (layer C): every bench with work counters, twice, in dev, then the budgets. Not in
# `just check`: the scenarios need the dev stack and take minutes (docs/plans/perf-harness.md → Log)
perf-gate: _stack
    just perf --layer C
    just perf-counters

# The latest result of each named bench on this machine becomes its counter budget (perf/budgets/, committed: the diff
# is the review) and its baseline (~/.cache/narrative-perf/<machine>/baselines.json); `--series mode/runtime[,…]` takes the
# baselines of those series only (`prod/chromium-browser`; `none`: the budget only)
perf-accept +ids:
    bun run --silent --cwd packages/perf perf accept "$@"

# Stryker mutation run on slide-model (slow; AGENTS.md has its state)
mutate:
    bun run --cwd packages/slide-model mutate

# PowerPoint round trip of a real deck (target: 0 differences); the path is absolute or relative to where you run just
pptx-roundtrip deck:
    cd apps/server && bun run tsx src/scripts/pptxRoundtrip.ts "{{ absolute_path(join(invocation_directory(), deck)) }}"

# PowerPoint import + export time and peak RSS per phase, p50/p95 over runs (`--runs N`, `--deck x.pptx`, `--json f`, `--cpu-prof`; needs the docker services)
perf-pptx *args: _services
    cd apps/server && node --env-file=../../.env ../../node_modules/tsx/dist/cli.mjs perf/pptx.ts {{ args }}

# A brand's style pack (or all), built from its sources by the brands the private overlay defines (private/bootstrap), written to private/packs (A4.7)
style-pack brand="all" sources="":
    cd apps/server && bun run tsx src/stylePacks/bootstrap/cli.ts {{ brand }} "{{ sources }}"

# Put a bootstrapped pack into a folder through the command API (NARRATIVE_TOKEN: a personal access token, scope api); api defaults to the dev stack
style-pack-import pack folder api="":
    cd apps/server && bun run tsx src/stylePacks/bootstrap/importPack.ts "{{ absolute_path(join(invocation_directory(), pack)) }}" {{ folder }} "{{ api }}"

# ── everyday ─────────────────────────────────────────────────────────────

# Web :5173 + server :3001 (WebSocket :3002) + video worker (the docker services must be up: `just services`)
dev: _services
    bun run dev

# The dev stack without the video worker (faster start)
dev-lite: _services
    bun run dev:no-worker

# The desktop shell (apps/desktop, ADR 0015) against a server: `just desktop` (the dev stack),
# `just desktop prod`, or any origin (`just desktop https://narrative.example.com`)
desktop server="dev":
    #!/usr/bin/env bash
    set -euo pipefail
    bun run --cwd apps/desktop build
    node -e 'require("electron")' 2>/dev/null || bun run --cwd apps/desktop electron:install
    exec node_modules/.bin/electron apps/desktop "--server={{ server }}"

# Package the desktop app into apps/desktop/release/: `just desktop-dist` (Linux deb + AppImage),
# `just desktop-dist mac` (on the MacBook: signed + notarized), `just desktop-dist win` (NSIS, built here)
desktop-dist target="linux":
    #!/usr/bin/env bash
    set -euo pipefail
    case "{{ target }}" in linux) flag=--linux ;; mac) flag=--mac ;; win) flag=--win ;; *) echo "desktop-dist: linux, mac or win" >&2; exit 1 ;; esac
    if [[ "{{ target }}" == mac && "$(uname)" != Darwin ]]; then echo "desktop-dist: macOS builds run on the MacBook" >&2; exit 1; fi
    cd apps/desktop
    node scripts/build.mjs
    ../../node_modules/.bin/electron-builder --config electron-builder.config.cjs "$flag" --publish never
    # What desktop-publish checks the packages against (scripts/release-info.mjs).
    node scripts/release-info.mjs write

# Put a released desktop build into the production update feed (signs through 1Password; linux|mac|win)
desktop-publish target:
    infra/scripts/desktop-publish.sh "{{ target }}"

# The Tauri prototype (apps/desktop-tauri) against a server: dev (default), prod or an https origin; needs Rust. On macOS against dev, `just tauri` drives the same window
desktop-tauri server="dev":
    #!/usr/bin/env bash
    set -euo pipefail
    command -v cargo >/dev/null || { echo "desktop-tauri: needs Rust (rustup.rs)" >&2; exit 1; }
    if [ "{{ server }}" = "dev" ] && [ "$(uname -s)" = "Darwin" ]; then
      (cd apps/desktop-tauri/src-tauri && cargo build --features perf-driver)
      exec bun run tsx apps/web/e2e/perf/lib/tauriDrive.ts serve
    fi
    cd apps/desktop-tauri/src-tauri
    exec cargo run -- "--server={{ server }}"

# Drive the running `just desktop-tauri` window, which stays yours too: `just tauri help`
[positional-arguments]
tauri *args:
    @bun run tsx apps/web/e2e/perf/lib/tauriDrive.ts "$@"

# Package the Tauri prototype for this OS (deb/rpm/AppImage, or an unsigned .app + .dmg; loads production)
desktop-tauri-dist:
    bun run --cwd apps/desktop-tauri build

# Ubuntu 26.04 only: the AppArmor profile that lets this checkout's Electron use its sandbox (asks for sudo)
desktop-apparmor:
    tools/dev/desktop-apparmor.sh

# Start the docker services the dev stack needs (Postgres, MinIO + its bucket, imgproxy, Redis)
services:
    #!/usr/bin/env bash
    set -euo pipefail
    cd infra
    # minio pulls from a private GHCR mirror (docs/storage.md → MinIO image);
    # minio-perms runs before it on its own (depends_on).
    if ! docker compose --env-file ../.env up -d --wait postgres minio imgproxy media-redis; then
      echo "services: if the MinIO image failed to pull, log in once: docker login ghcr.io -u petronijus (a token with read:packages)" >&2
      exit 1
    fi
    # minio-init creates the bucket; `up` reports success whatever the job's exit code.
    docker compose --env-file ../.env up minio-init --no-log-prefix | tail -n 1
    code="$(docker inspect --format '{{{{.State.ExitCode}}' narrative-minio-init)"
    [[ "$code" == 0 ]] || { echo "services: minio-init exited $code (docker compose logs minio-init)" >&2; exit 1; }

# Regenerate the capability manifest and the Claude Code plugin after a command change
capabilities:
    bun run capabilities
    bun run --cwd packages/commands skill

# Set every workspace version (and the plugin's) for a release: `just bump 0.10.15`
bump version:
    #!/usr/bin/env bash
    set -euo pipefail
    [[ "{{ version }}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bump: want X.Y.Z, got {{ version }}" >&2; exit 1; }
    for f in package.json apps/*/package.json packages/*/package.json; do
      node -e 'const fs=require("fs"),f=process.argv[1],p=JSON.parse(fs.readFileSync(f));p.version=process.argv[2];fs.writeFileSync(f,JSON.stringify(p,null,2)+"\n")' "$f" "{{ version }}"
    done
    bun run --cwd packages/commands skill
    # The README's release badge (perl: the same in-place edit on GNU and BSD).
    perl -pi -e 's#(img\.shields\.io/badge/release-)\d+\.\d+\.\d+#${1}{{ version }}#' README.md
    grep -q "badge/release-{{ version }}-" README.md || { echo "bump: the README release badge was not updated" >&2; exit 1; }
    echo "Versions set to {{ version }}. Next: CHANGELOG section, commit, tag v{{ version }}, push, just gh-release v{{ version }}, just deploy v{{ version }} (docs/deploy.md)."

# GitHub release for a pushed tag, titled and described by its CHANGELOG.md section (edits it if it exists)
gh-release tag:
    #!/usr/bin/env bash
    set -euo pipefail
    title="$(tools/dev/release-notes.py {{ tag }} --title)"
    notes="$(tools/dev/release-notes.py {{ tag }})"
    if gh release view {{ tag }} >/dev/null 2>&1; then
      gh release edit {{ tag }} --title "$title" --notes "$notes"
    else
      gh release create {{ tag }} --verify-tag --title "$title" --notes "$notes"
    fi

# The build host (infra/release.env) fetches the tag, builds, pushes and deploys; this machine only checks
# and orders, so its uplink, CPU and env files do not matter. Claude Code asks before running it.
# Release a pushed tag to production: images to GHCR, the tagged tree to the VM, deploy, verify (docs/deploy.md)
deploy tag:
    infra/scripts/ship.sh "$1"

# ── guards (private; fail with the fix) ──────────────────────────────────

# Postgres reachable where .env points (POSTGRES_URL), whichever compose project started it
_services:
    #!/usr/bin/env bash
    url="$(grep -E '^POSTGRES_URL=' .env 2>/dev/null | cut -d= -f2- || true)"
    hostport="${url##*@}"; hostport="${hostport%%/*}"
    host="${hostport%%:*}"; port="${hostport##*:}"
    [[ "$hostport" == *:* ]] || port=5432
    if ! (exec 3<>"/dev/tcp/${host:-127.0.0.1}/${port:-5432}") 2>/dev/null; then
      echo "Postgres is not reachable at ${host:-127.0.0.1}:${port:-5432}: just services" >&2; exit 1
    fi

_stack:
    @curl -sf -o /dev/null http://localhost:3001/health && curl -sf -o /dev/null http://localhost:5173 || { echo "the dev stack is not running: just dev (in another terminal)" >&2; exit 1; }

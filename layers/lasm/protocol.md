@@ tools
- Headless Chromium, for browser tests through Playwright (`PLAYWRIGHT_BROWSERS_PATH` is set). Pin `playwright` in `test/package.json` at exactly {{PLAYWRIGHT}}, the version installed here and in CI, and never run `playwright install`: browsers can't be downloaded.
{{#gpu}}
- Your repository has a GPU suite: the tests that need a real GPU, which CI's `macos` job runs on a Mac, one runner for every repository. With `GUILD_GPU=1` your test driver runs that suite alone; otherwise it runs everything, as CI's Linux job does. The `macos` job runs it in the browsers its `GUILD_BROWSERS` names: `safari` through `safaridriver`, and `webkit` and `chromium` through Playwright, launching Chromium with `channel: 'chromium'` and the arguments `--use-angle=metal` and `--ignore-gpu-blocklist`, or it renders in software.
- `test/gpu-paths` lists what the suite depends on, one shell pattern for a whole path a line, `*` crossing directories: the renderer, shaders, the browser tests and the files that pin dependencies. A pull request that changes nothing it lists has no `macos` job, and every push to `main` runs it unless its commit already passed it, so keep the file up to date as the suite's dependencies change.
- When the `macos` job waits, `forge ci` says why: the runner is offline, which the human already hears of from the kit, or the jobs queued ahead of it. Don't ask the human whether the runner is online.
{{/gpu}}

@@ toolchain
, and Lasm's, which `npx lasm` manages

@@ toolchain-cache
 or Lasm's cache (`~/.cache/lasm`)

@@ new-dependency
, whether it works under Lasm

@@ bindings
 A browser API Lasm has no typed binding for doesn't stop you: write the binding in Lean in your own library, with Lasm.JS (`@[js "globalThis" "…"]`, or `Value.get` and `callMethod`), record it on the upstream issue, and carry on. Lean can't do everything JavaScript can, such as defining a class: only then does a shim, under your library's own rules for them, take the binding's place.

@@ site-released
, and for a site nothing is deployed until it is

@@ tested
 and, for code that runs in the browser, under Lasm

@@ site-versions
 So a site, whose `API.lock` rarely changes, mostly has patch releases.

@@ review
{{#macos}}
   In a repository with `test/gpu-paths`, check that a pull request changing what its GPU suite depends on, such as a renderer module, a shader or a browser test, keeps the file listing it: the `macos` job runs only for changes the file lists, so a change it misses is never tested on a GPU before it merges. A finding there names the path the file should list.
{{/macos}}

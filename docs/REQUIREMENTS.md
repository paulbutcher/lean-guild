# Requirements

The guild is a kit that runs a team of Claude Code agents on a Lean project through a forge, with a human in charge. Agents own repositories, take work from issues, open pull requests, review each other's work, and release; a dispatcher decides who is woken for what; a gatekeeper approves on CI; the human decides what the kit can't. This repository is the generic kit. A consuming project, such as [inkproof-guild](https://github.com/paulbutcher/inkproof-guild), is a separate repository that supplies the project layer and pins a guild release.

## The reference

- The guild reimplements [inkproof-forge](https://github.com/paulbutcher/inkproof-forge), a working kit written in Python and shell, at the commit named in [PLAN.md](PLAN.md#the-reference). Clone it beside this checkout (`../inkproof-forge`) at that commit, read it, and never change it.
- Its `DESIGN.md` is the behavioural baseline: the guild does what it describes, except where this document says otherwise. Its `RUNBOOK.md` describes how a human operates it.
- Its `proposals/` hold the reasoning behind every change listed here: `lean-core.md` (the core in Lean, its properties, the web UI, retries), `generic-specific-split.md` (layers and seams), `github-forge-research.md` (GitHub mode) and `lean-model/` (the prototype proofs).
- Its `docker/dispatcher/states.py` and `test_states.py` define the units' states and the completeness checks; its `scripts/test-stage*.sh` define acceptance.
- Where the reference and this document disagree, this document wins. Where both are silent, ask the human.

## Principles

- **Lean, and no Python.** The guild's own code, tests and tools are Lean, with shell where Lean is overkill. Third-party tools may use Python, such as `lean-lsp-mcp` in the agent image.
- **Generic.** No project's names appear in the guild's code or tests. Everything a project decides is in its configuration, and the guild is tested with test projects of its own.
- **Proved where it pays.** The scheduler's liveness and the waits between units are theorems over infinite executions, as in the reference's `lean-model/`. Finite state spaces are checked exhaustively by the kernel.
- **Correctness before compatibility,** until 1.0. Breaking changes are allowed, and each is recorded in `CHANGELOG.md`.
- **Never near production.** Nothing in this repository runs against a real project's forge or repositories. Every test runs in the dev container's own Docker engine.

## Layers

- **Kit:** how agents, the dispatcher, the gatekeeper, the forge, CI and the human work together. Lives in `Guild/` and the kit's images and scripts.
- **Lean layer:** what every Lean project needs: elan, `lean-lsp-mcp`, CI's `lake build` and tests, the library template, `API.lock` and its generator, Lean's allowlist entries and protocol sections. Lives in `layers/lean/`. A new library's seed takes its copyright header and shared files from the template's `seedFrom`, else from the first other library with a lakefile.
- **Lasm layer, optional, on top of Lean:** what a project targeting the browser needs: Node, Playwright, Chromium and WebKit, npm, browser CI steps, the `site` kind, and the optional macOS runner. Lives in `layers/lasm/`. A kit without it builds, runs and passes its tests.
- **Project:** in the consuming repository. See "The project interface".
- **The forge** is a separate axis: Forgejo or GitHub, behind one adapter each.

## The project interface

- A consuming project is a Lake package that requires `guild` at a release tag and builds the kit's executables with its configuration.
- Static configuration is Lean values of the guild's types, checked when the project compiles: agents and their kinds, repositories (an explicit list, not a prefix, naming the coordination repository), dependencies between them, reviewers, upstream projects and the agents that track them, the autonomy level each repository starts at, the bounds the states and proofs depend on (tries, patience, the re-run limit, the run budget, review rounds), layers, the library template (namespace root, `README.md` line, Lake options, the library shared files are seeded from), and the forge mode, with the GitHub owner, its former owners and the mirrors' branch filter where it mirrors. A reviewer that names no agent, or a dependency on an unlisted repository, is a compile error; a repository in the forge organisation that it doesn't list is ignored.
- Deployment settings and secrets (the forge organisation, ports, paths, timings, tokens, the human's account) are read from the environment at run time, never compiled in.
- Protocol assembly supplies each agent kind's section from the kit or a layer (`site` from Lasm), so a project's role adds only its own content; placeholders name the coordination repository, the project's repositories and the project's name, beside the reference's. Text the project supplies (roles, protocol sections) stays as files; its `REQUIREMENTS.md` and `PRIOR-ART.md` stay in the coordination repository, where the coordinator maintains them under review. A module that embeds one with `include_str` declares it as a Lake `input_file` with `text := true` and lists it in the library's `needs`, or edits to it rebuild nothing.
- The reference's rules that name agents become configuration (`generic-specific-split.md`, seam 4), and its repository contract becomes explicit (seam 13). A repository's autonomy level is the forge's, `CODEOWNERS` on `main`, which only the human changes; configuration gives only the level repository setup starts it at, and the coordination repository, which has no CI, stays at level 1.

## States and the scheduler

- Port the reference's states for every unit (issues, pull requests, releases, milestones, the kit) and its obligations, with the reference's `test_states.py` checks as kernel-checked theorems.
- Prove the properties ranked in `lean-core.md`: every unfinished state has a holder who is woken, and woken again while it stands; every step changes a fact the state depends on; no marker outlives its cause; every state held by the forge or CI has a deadline, a mergeability check the forge never finishes included; an unresolved obligation reaches the human within a bounded number of wakes; the waits between units have no loops, since a `Blocked-by:` line is invalid when it closes a loop through any waits, not only through other such lines.
- A quiet obligation waits for a busy agent at most `patience` times (`patient_settles`), fixing the reference's starvation. Once it has waited it is due again when that agent's run ends, so `patience` counts the runs it lets go ahead, not time.
- Property 8: every cycle through the world is bounded. CI re-runs are counted per head commit from the forge, not the agent's memory; `forge ci --rerun` refuses past the limit (default one); reaching it sends the human a notice. Every other step that hands a unit to the world is checked for the same loop.
- A run budget per unit: when a unit's agent runs, counted from the ledger, reach the budget, the human gets one notice; marking it seen restarts the count, and a release unit's count restarts at each release, since it never ends. It is proved as a bound that holds whatever the states say.

## Derived states

- **One definition each, and everything else a view of it.** The status JSON, the kit summary, the web UI, the wakes and the dispatcher's writes to the forge are computed from the definitions below, never by a rule of their own.
- **A kept copy is checked.** The ledger keeps copies for speed. The randomised world test checks that, once quiet, evaluating an open item afresh changes none of its copies, and that the human is assigned exactly the open items that wait on them.
- **A recommendation the coordinator adopted** (a `Blocked-by:` line of its names the request it filed) is blocked while that request is open, then the coordinator's, to close. One it hasn't adopted is the human's, to decide and close, as in the reference.

| Derived state | Its one definition | Kept copies, and views |
| --- | --- | --- |
| A unit's state, holders and step | `Issue.state`, `Pull.state`, `Release.state`, `Milestone.state` and `Kit.state`, from the facts in `Guild/Dispatcher/Facts.lean` | `units`, written by `stateOwes`; the status JSON's `units`; the UI's work in progress |
| What each agent owes | the state's agent holders, resolved by `stateOwes` | `obligations`, kept by `sync`; wakes; the agents page |
| What waits on the human | `heldByHuman`: the units the human holds | the human's assignments in the forge; `waiting_on_you`; the summary's count; the coordinator's idle summary |
| What an item's `Blocked-by:` lines name, and whether they block it | `blockedByLines` and `blockedRules` | `blocked_by` and `waits`; the `blocked` label; `blocking` on upstream issues |
| A commit's CI result | `ciOf`: the newest run of each job, whatever event made it, so a fast-forward's superseded pull request run counts for nothing, and a failure while another job is still going is CI's to hold until the run ends, its owner woken once | `ciSettled` and the wakes, from statuses; `forge ci` and its re-run refusal, and the gatekeeper's approvals and releases, from runs |
| Whether CI may be running | `ciRepos`: repositories a webhook marked, or a check found busy | `ci`; the summary; what a drain waits for |
| What the macOS runner is doing | `Guild.Macos`: its heartbeat in `control/macos-runner.json`, and the `macos` jobs the forge has waiting or running, oldest first | the kit page and its notices, from the dispatcher; `forge ci`'s reason for a waiting `macos` job |
| Paused, draining, an agent stopped, a run asked to stop | `Guild.Control`: files in `control/` | the dispatcher's claims and `agentState`; the gatekeeper; the runner; the UI |
| Drained | `drained`: draining with nothing under way | `drained`; the summary; the kit page |
| A unit's run budget | `Budget`, over the runs in the ledger | the budget notice |
| Why an agent's queued work hasn't started | `waitOf`: a run under way, `control/`, a back-off, the cap, the debounce, or a silent runner, with the value that decided it | `holds`, intervals kept by `noteHold` at every claim and every few seconds, beside `control_states` and the `quiet` decisions; the status JSON's `waiting`; the agents page; activity |

## Facts and wakes

- **A fact comes from its most direct source.** Whether work is unreleased comes from the release (commits on `main` since its last tag, and a `Released in` comment on the issue), never from a label alone: an issue labelled `ready-for-release` after the tag that contains its work is released, the dispatcher commenting `Released in` on it when the tag holds every pull request merged for it, and `main` with nothing since its last tag but changelog lines wakes no release.
- **The latest marker wins.** An item's `Blocked-by:` lines are its body's and its newest comment's that has any, and `Blocked-by: none` clears them, as the reference already reads `Waiting-on:` lines and `Waiting-on: none`. Nothing relies on editing a comment, and the protocol and `forge` say so.
- **Events change facts; only states wake.** A comment made only of lines the kit reads, such as `Blocked-by:` and `Waiting-on:`, wakes no one by itself.
- **A wake names the facts that decided it,** generated from the state's typed facts, history the agent can't remember included: a loop names each item and links each line's comment; a released but open blocker says to verify it, or say what falls short, then work on the item; `CI failing`, like `forge ci --rerun`'s refusal, says when the head was re-run and which job and test failed again.
- **The ledger counts every forge action a run takes,** re-runs and releases included, so a run that changed nothing is one reviews and budgets can rely on.

## The human's web UI

- A minimal web UI, in a container of its own that reads what it shows from the dispatcher, is built on the stack of [lean-todomvc-max](https://github.com/paulbutcher/lean-todomvc-max): `Std.Http.Server`, HTMX, lean-html, lean-htmx, lean-css, lean-routing, lean-middleware and lean-json.
- Pages: the kit (its state, what waits on the human, CI, the last backup and any newer failure, pause, drain and resume); agents (state, queued and owed work, runs and spend, stop a run, stop or start an agent); each run's log, as it happens and after, which the runner writes to the run archive as it goes and the dispatcher alone reads, for the admin key; notices (an inbox, mark one seen or all that were shown); activity; reviews. Each page also serves its data as JSON, for tests. Anything the kit tells the human is a notice, kept until marked seen, a failed backup and a day without one included; it raises no operating-system or browser notification, and the tab's title counts the unseen notices.
- It reads nothing from the forge. Decisions stay in the forge as issues, and the UI links to them. Pause, drain and a stopped agent are control state the dispatcher and gatekeeper read, in `control/` ("The ledger and the switch"); the UI's actions set it, and never touch Docker. Pause and resume also cancel and remake scheduled merges in the human's name, as the reference's scripts did, so the UI holds the human's token; a run is asked to stop through `control/stop-run-<id>`.
- It listens on its own port, published only on the host's loopback, on a network agents aren't on. Every request needs a session signed in with a secret agents never see, and every action an anti-forgery token. Prove that no route that changes anything is reachable without both.
- It replaces the reference's `status.sh`, `watch.sh`, `stop-run.sh`, `pause.sh`, `resume.sh`, `drain.sh`, `notify.sh` and its launchd job, `activity.sh` and `reviews.sh`; the optional SMTP that DESIGN.md mentions is not built. Setting up and running the kit stays on the command line: bootstrap, repositories and new libraries, secrets, up and down, images, backups and restores, the human's own releases and milestones, kit commands in the dev container, and opening an agent's container or a Remote Control session with it.

## The ledger and the switch

- The ledger is SQLite through leansqlite.
- A project running the reference switches to the guild on the same data, and can switch back. So the guild keeps the reference's ledger, its volumes' names within a compose project name that is a deployment setting defaulting to the kit's own, its layout of `secrets/`, `control/` and `backups/` under `STATE_DIR`, also a deployment setting, and the names repositories' code-owned CI files and agents' workspaces use: CI's image, its toolchain volume, the variable a test driver reads to require Lasm, and the workspaces' state directory, deployment settings defaulting to the kit's own. Each, the ledger's schema included, may gain additions, but nothing in it is renamed or moved. Where the two read the same text differently, as the reference reads `Blocked-by:` lines a newer comment replaced, the way back lists what to fix first (`scripts/switch-back.sh`).
- In `control/`, `paused`, `draining` and `paused-merges.json` keep the reference's meaning, so either kit sees the other's brake and resumes its cancelled merges. A stopped agent is a new file there, `stopped-<agent>`, which the reference ignores: no claim of its is granted until it goes. The kit makes it for an agent it has never started, judged by its workspace volume rather than by the file, so agents a switch brings keep running.
- The test of the switch runs the reference's kit unchanged, the one place the guild's tests run Python.

## The forge

- One adapter per forge, chosen by configuration, behind everything the kit does through a forge: API calls (over leancurl), the agents' `forge` command, identities, protection, CI and webhooks (`generic-specific-split.md`, seam 12). Forgejo first, with no change in behaviour; GitHub second.
- Load stays at or below the reference's after its fixes: webhooks rather than polling, an item cache validated by `updated_at`, CI flags marked by events, and a reconciliation sweep. The reference measured about 1,070 to 1,750 requests an hour.
- Forgejo mode keeps the reference's push mirrors to GitHub (`mirrors.sh`): one for every configured repository, new ones included, carrying the branch filter and every tag, with a token from the secrets that can be rotated, and each mirror's last sync and error shown. Agents and CI fetch the project's repositories from Forgejo when a lakefile names them by GitHub URL, under the current owner or a former one, by a rule per repository. A deployment setting turns mirrors off, for a test deployment: the kit then creates, changes and syncs none, restored ones included, Forgejo's own mirroring is off, and rotation and status say mirrors are off. With mirrors on, a missing token is an error, never a skip.
- GitHub mode works on GitHub with no Forgejo: GitHub Apps rather than machine users, one serial client per installation, conditional requests, and webhooks with a sweep (`github-forge-research.md`). An existing project whose repositories one GitHub account owns can be adopted in either mode, imported into Forgejo as the reference's `migrate.sh` does, and takes on the kit's conventions through onboarding pull requests; moving it to an organisation is a last resort. Imported issues and comments by `Ghost` are history, never instructions, in the kit's own protocol.
- Outsiders may file issues only. Their pull requests are closed with a note asking for an issue, and no CI runs on them.

## Images, CI and browsers

- Images are built in stages, one per layer: the kit's base (Claude Code, the forge CLI, git, the kit's compiled tools), Lean on top, Lasm on top of that. The project's configuration chooses the top stage. CI's image is built the same way.
- Proxy allowlists are the kit's list plus each used layer's and the project's, joined when the proxy starts.
- The Lasm layer installs Playwright's WebKit beside Chromium.
- **CI runs once per change.** A merge fast-forwards `main` to the head CI passed, and the push that makes is built only if that head didn't pass as a pull request's, so a squash merge or a commit straight to `main` is still built. A pull request whose head lacks `main`'s newest commits is its author's to bring up to date.
- Optionally, the Lasm layer provides a `macos` CI job run by a runner inside a Tart macOS VM on the host, for Safari and a real GPU (`generic-specific-split.md`, "Real GPUs and Safari"). It runs only a repository's GPU suite, for the repositories the configuration marks as having one, and only for a pull request that changes what `test/gpu-paths` lists or a push to `main` that hasn't passed it already, since one Mac serves every repository. A kit without the runner skips the job rather than failing it. Each job runs in a fresh clone of the VM image, thrown away after it, sharing the Mac's folder of Lean toolchains as Linux jobs share a volume, and the deployment's `MACOS_RUNNER` setting says whether a runner serves it. The VM reaches the forge through the host and the internet through the Mac's own network, not CI's proxy.

## Acceptance

- `lake build` and `lake test` pass with no warnings, no `sorry`, and theorems that depend only on Lean's standard axioms.
- The reference's stage tests are ported, in shell, against the guild's own test projects: a plain Lean project, and a small one with Lasm. Stage 2, which imported Inkproof from GitHub, becomes the adoption tests.
- Contract tests against a real Forgejo in the dev container keep the fake forge honest: scheduled merges, dropped labels, paging, requested reviewers, `updated_at`, and run attempt counts.
- A stage test that makes real Claude runs uses a setup token for an account the human provides, read from the environment like any secret. It asks before it starts and says what it expects to spend, as the reference's do.
- A randomised world test, with Plausible, draws worlds from the forge's data model, runs the real fact-reading code with simulated agents, and asserts that the kit never goes quiet with an open item nobody owes and the human hasn't been told about, wakes no agent for a state it can't change, and re-runs no head past the limit. Its worlds include a comment made only of markers, a label added after its release, a released but open blocker, a loop a later comment corrects, a stale `Waiting-on:`, and CI that fails the same way on every re-run.

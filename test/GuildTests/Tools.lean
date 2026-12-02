/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
import Guild.Agent.ForgeCli
import Guild.Agent.Hook
import GuildTests.Contract

/-! The agents' tools against the fake forge: `forge`'s version (the reference's `test_forge.py`),
its re-run limit, counted from the forge, its reviews and merges; and the hook's stop check. -/

namespace GuildTests.Tools

open Guild Guild.Forge Guild.Agent Guild.Gatekeeper GuildTests.Contract

def a := "def a : Nat\n"
def b := "def b : Nat\n"

def versionOf (tags : List (String × String)) (working : String) : String :=
  ((versionLine (tags.map (·.1)) (fun t => tags.lookup t) working).splitOn ":").headD ""

def passing : String := "on: [pull_request]\njobs:\n  build:\n    runs-on: docker\n    steps:\n      - run: true\n"
def failing : String := "on: [pull_request]\njobs:\n  build:\n    runs-on: docker\n    steps:\n      - run: exit 1\n"

structure World where
  ref : IO.Ref Fake.World
  as : String → Forge

def world : IO World := do
  let w : Fake.World :=
    { admins := ["human"],
      repos := [{ name := "lib", labels := ["request", "new", "needs-human"],
                  writers := ["owner", "reviewer", "coordinator"] }] }
  let ref ← IO.mkRef w
  let as := Fake.as ref
  let k : NewCommit :=
    { branch := "main", message := "start",
      files := [(".forgejo/workflows/checks.yml", passing), ("README.md", "lib")] }
  discard <| ((as "owner").commit "lib" k).run
  return { ref, as }

def cli (w : World) (who : String) (limit : Nat := 1) (rounds : Nat := 2) : Cli :=
  { forge := w.as who, own := some "lib", coordinator := some "coordinator", reviewer := some "reviewer",
    supervisor := some "supervisor", rerunLimit := limit, reviewRounds := rounds, pause := fun _ => pure () }

def out (x : Out α) : T (Except String α) := do
  match ← x.run.run with
  | .ok r => return r
  | .error e => throw (toString e)

def pullWith (w : World) (name workflow : String) : T Nat := do
  let k : NewCommit := { branch := name, start := some "main", message := name,
                         files := [(".forgejo/workflows/checks.yml", workflow), (s!"{name}.txt", name)] }
  discard <| lift ((w.as "owner").commit "lib" k)
  lift ((w.as "owner").createPull "lib" { head := name, title := name })

def spec (statuses : List String) : String :=
  let fs := statuses.map fun s => s!"\{\"section\": \"Definition of done\", \"finding\": \"x\", \"status\": \"{s}\"}"
  s!"\{\"summary\": \"A review.\", \"findings\": [{", ".intercalate fs}]}"

def has (s part : String) : Bool := (s.splitOn part).length > 1

def cases : List (String × T Unit) :=
  [("forge version: from the highest tag and the working tree", do
      let tags := [("v0.9.0", a), ("v0.20.0", a), ("v0.19.0", a), ("not-a-version", b), ("v1.0", b)]
      ensure (versionOf tags a == "v0.20.1") (versionOf tags a)
      ensure (versionOf tags (a ++ b) == "v0.21.0") (versionOf tags (a ++ b))),
   ("forge version: the first release", do ensure (versionOf [] a == "v0.1.0") (versionOf [] a)),
   ("forge ci: a failing run, then one re-run, then no more, counted from the forge", do
      let w ← world
      let n ← pullWith w "broken" failing
      let .ok (line, ok) ← out ((cli w "owner").ciReport "lib" (some n)) | throw "ci failed"
      ensure (!ok && line.startsWith "failure") line
      let .ok said ← out ((cli w "owner").rerun "lib" (some n)) | throw "the first re-run was refused"
      ensure (has said "1 of the 1") said
      let .ok (line, _) ← out ((cli w "owner").ciReport "lib" (some n)) | throw "ci failed"
      ensure (has line "re-run once of the 1 allowed") line
      -- A fresh forge command remembers nothing; the forge's attempt counts refuse it.
      let .error m ← out ((cli w "owner").rerun "lib" (some n)) | throw "a second re-run went ahead"
      ensure (has m "the limit") m
      let .ok _ ← out ((cli w "owner" (limit := 2)).rerun "lib" (some n)) | throw "a limit of two refused the second"),
   ("forge ci --rerun: only a failed run", do
      let w ← world
      let n ← pullWith w "fine" passing
      let .error m ← out ((cli w "owner").rerun "lib" (some n)) | throw "a passing run was run again"
      ensure (has m "CI passes") m),
   ("forge ci: a failure while the run's other job waits says so, and isn't re-run until the run ends", do
      let w ← world
      let some main ← lift ((w.as "owner").branch "lib" "main") | throw "no main"
      let run (id : Nat) (macos : RunStatus) : Fake.RunPart :=
        { run := { id, workflow := "checks.yml", status := if macos.finished then .failure else .waiting,
                   sha := main.sha, event := "push", created := Fake.stamp 99999 },
          jobs := [{ id := id + 1, name := "build", status := .failure, attempt := 1 },
                   { id := id + 2, name := "macos", status := macos, attempt := 1 }] }
      let put (part : Fake.RunPart) : IO Unit := w.ref.modify fun x => { x with repos := x.repos.map fun r =>
        if r.name == "lib" then { r with runs := (r.runs.filter (·.run.sha != main.sha)).push part } else r }
      put (run 90000 .waiting)
      let .ok (line, ok) ← out ((cli w "owner").ciReport "lib" none) | throw "ci failed"
      ensure (!ok && line.startsWith "failure" && has line "`checks.yml: build` failure" &&
        has line "the run is still going, `checks.yml: macos` waiting") line
      let .error m ← out ((cli w "owner").rerun "lib" none) | throw "a run still going was run again"
      ensure (has m "only once it has ended" && has m "forge ci lib main --log") m
      put (run 90000 .success)
      let .ok said ← out ((cli w "owner").rerun "lib" none) | throw "the ended run wasn't run again"
      ensure (has said "Running lib's run 90000") said),
   ("forge ci: a `macos` job that waits says why, from the runner's heartbeat and the queue", do
      let w ← world
      let some main ← lift ((w.as "owner").branch "lib" "main") | throw "no main"
      let part : Fake.RunPart :=
        { run := { id := 70000, workflow := "checks.yml", status := .running, sha := main.sha, event := "push",
                   created := Fake.stamp 500, ref := "main" },
          jobs := [{ id := 70001, name := "build", status := .success, attempt := 1 },
                   { id := 70002, name := "macos", status := .waiting, attempt := 1 }] }
      w.ref.modify fun x => { x with repos := x.repos.map fun r =>
        if r.name == "lib" then { r with runs := (r.runs.filter (·.run.sha != main.sha)).push part } else r }
      let report (hb : Option Macos.Heartbeat) : T String := do
        let c := { cli w "owner" with macos := some do return (hb, 1000, ← Macos.jobs (w.as "owner") ["lib"]) }
        let .ok (line, _) ← out (c.ciReport "lib" none) | throw "ci failed"
        return line
      let line ← report none
      ensure (line.startsWith "running" && has line "`macos` waiting: the macOS runner is offline, never seen") line
      let line ← report (some { seen := 990, state := "waiting", since := 900, timeout := 10800 })
      ensure (has line "`macos` waiting: next for the macOS runner; the runner is free") line
      let line ← out ((cli w "owner").ciReport "lib" none)
      ensure (line.toOption.all fun (l, _) => !has l "macos runner") "without a runner, nothing is said of it"),
   ("forge ci: a fast-forward's failed pull request run, passed since as a push, leaves main passing", do
      let w ← world
      let some main ← lift ((w.as "owner").branch "lib" "main") | throw "no main"
      lift (Fake.failedPullRuns w.ref "lib" main.sha)
      let .ok (line, ok) ← out ((cli w "owner").ciReport "lib" none) | throw "ci failed"
      ensure (ok && line.startsWith "success") line
      let .error m ← out ((cli w "owner").rerun "lib" none) | throw "a passing commit was run again"
      ensure (has m "CI passes") m),
   ("forge ci --log: each job's log from the newest run it ran in, a job that never ran in a line, and an unreadable log doesn't stop the rest", do
      let w ← world
      let some main ← lift ((w.as "owner").branch "lib" "main") | throw "no main"
      let part (id : Nat) (event : String) (at_ : Nat) (macos : RunStatus) : Fake.RunPart :=
        { run := { id, workflow := "checks.yml", status := .success, sha := main.sha, event, created := Fake.stamp at_ },
          jobs := [{ id := id + 1, name := "build", status := .success, attempt := 1 },
                   { id := id + 2, name := "macos", status := macos, attempt := 1 },
                   { id := id + 3, name := "lint", status := .skipped, attempt := 1 }] }
      let parts := #[part 80000 "pull_request" 100 .success, part 80010 "push" 200 .skipped]
      w.ref.modify fun x => { x with repos := x.repos.map fun r =>
        if r.name == "lib" then { r with runs := r.runs.filter (·.run.sha != main.sha) ++ parts } else r }
      let .ok log ← out ((cli w "owner").ciLogs "lib" none false) | throw "--log failed"
      ensure (has log "=== lib run 80000, job macos: success" && has log "job 80002" &&
        has log "=== lib run 80010, job build: success" && !has log "run 80000, job build" &&
        has log "job checks.yml: lint: skipped") log
      let c := cli w "owner"
      let jobLog (r : String) (id : Nat) : Guild.Forge.M String :=
        if id == 80011 then throw (.status 500 "boom") else c.forge.jobLog r id
      let c := { c with forge := { c.forge with jobLog } }
      let .ok log ← out (c.ciLogs "lib" none false) | throw "--log failed when one log couldn't be read"
      ensure (has log "boom" && has log "job 80002") log),
   ("forge review: approves without open findings, asks for changes with them", do
      let w ← world
      let n ← pullWith w "reviewed" passing
      let .ok m ← out ((cli w "reviewer").review "lib" n (spec ["fixed", "withdrawn"])) | throw "refused"
      ensure (m.startsWith "Approved") m
      let n ← pullWith w "found" passing
      let .ok m ← out ((cli w "reviewer").review "lib" n (spec ["new", "fixed"])) | throw "refused"
      ensure (m.startsWith "Requested changes") m
      let rs ← lift ((w.as "human").reviews "lib" n)
      ensure (rs.any fun r => r.verdict == .requestChanges && has r.body "conformance-findings") "no findings record"),
   ("forge review: past the rounds, a dispute goes to the human once per head", do
      let w ← world
      let n ← pullWith w "disputed" passing
      for _ in [0, 1] do
        let .ok m ← out ((cli w "reviewer").review "lib" n (spec ["kept"])) | throw "refused"
        ensure (m.startsWith "Requested changes") m
      let .ok m ← out ((cli w "reviewer").review "lib" n (spec ["kept", "agreed"])) | throw "refused"
      ensure (has m "needs-human") m
      let i ← lift ((w.as "human").issue "lib" n)
      ensure ((i.map (·.labels.contains "needs-human")) == some true) "not labelled needs-human"
      let .ok m ← out ((cli w "reviewer").review "lib" n (spec ["kept"])) | throw "refused"
      ensure (m.startsWith "Already put to the human") m),
   ("forge review: only the reviewer, and only once CI passed", do
      let w ← world
      let n ← pullWith w "early" failing
      let .error m ← out ((cli w "owner").review "lib" n (spec [])) | throw "the owner reviewed"
      ensure (has m "only the reviewer") m
      let .error m ← out ((cli w "reviewer").review "lib" n (spec [])) | throw "reviewed a failing build"
      ensure (has m "CI for") m
      let .error m ← out ((cli w "reviewer").review "lib" n "{\"summary\": \"x\", \"findings\": [{\"section\": \"s\", \"finding\": \"f\", \"status\": \"maybe\"}]}")
        | throw "took a finding with no status"
      ensure (has m "status") m),
   ("forge pr approve: the coordinator, on passing CI", do
      let w ← world
      let n ← pullWith w "approve" passing
      let .error _ ← out ((cli w "owner").approve "lib" n "fine") | throw "the owner approved"
      let .ok m ← out ((cli w "coordinator").approve "lib" n "fine") | throw "the coordinator was refused"
      ensure (m.startsWith "Approved") m),
   ("forge pr automerge: merges at once when it can, else schedules", do
      let w ← world
      let n ← pullWith w "merge-now" passing
      let .ok m ← out ((cli w "owner").merge n true) | throw "refused"
      ensure (has m "merged") m
      Fake.protect w.ref "lib" { approvals := 1, approvers := ["reviewer"], contexts := [] } |> lift
      let n ← pullWith w "merge-later" passing
      let .ok m ← out ((cli w "owner").merge n true) | throw "refused"
      ensure (has m "will merge once") m
      let .error m ← out ((cli w "owner").merge n false) | throw "merged without an approval"
      ensure (has m "didn't merge") m),
   ("the hook: a run may not stop with untriaged requests by trusted authors", do
      let w ← world
      let n ← lift ((w.as "reviewer").createIssue "lib" { title := "a request", labels := ["request", "new"] })
      discard <| lift ((w.as "human").createIssue "lib" { title := "the human's", labels := ["request", "new"] })
      let dir := System.FilePath.mk ".lake" / "hook-test" / toString (← IO.monoNanosNow)
      IO.FS.createDirAll dir
      let e : HookEnv := { run := true, entrypoint := "sdk-cli", state := dir, control := dir, repo := some "lib",
                           trusted := ["reviewer"], guard := {}, forge := pure (some (w.as "owner")) }
      ensure ((← untriaged e) == [n]) "the untrusted author's request counted, or the trusted one's didn't"
      let (_, code) ← handle e "stop" (Json.mkObj [])
      ensure (code == 2) s!"stop exited {code}"
      IO.FS.writeFile (dir / "paused") ""
      let (_, code) ← handle e "stop" (Json.mkObj [])
      ensure (code == 0) "while paused, a run was held back from stopping"),
   ("the hook: runs aren't guarded; the human's sessions are", do
      let base : HookEnv := { run := true, entrypoint := "sdk-cli", state := ".", control := ".", repo := none,
                              trusted := [], guard := {}, forge := pure none }
      ensure (!base.human) "a run counted as the human's"
      ensure { base with run := false, entrypoint := "claude-vscode" }.human "the editor's session isn't the human's"
      ensure { base with run := false, entrypoint := "cli" }.human "the command line's session isn't the human's"
      ensure (!{ base with entrypoint := "cli" }.human) "a run from the command line counted as the human's")]

def check : IO Bool := do
  let mut ok := true
  for (name, t) in cases do
    match ← t.run with
    | .ok () => IO.println s!"PASS (tools): {name}"
    | .error m => IO.println s!"FAIL (tools): {name}: {m}"; ok := false
  return ok

end GuildTests.Tools

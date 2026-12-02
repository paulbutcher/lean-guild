/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
import GuildTests.Dispatch.Harness

/-! The macOS runner as the kit sees it: its heartbeat, the queue, and the dispatcher's status and
notices, against the fake forge. -/

namespace GuildTests.Macos

open Guild Guild.Macos Guild.Dispatcher GuildTests.Dispatch Json

/-! ## Theorems -/

theorem stale_offline (h : Heartbeat) (now : Nat) (old : h.seen + stale < now) : online (some h) now = false := by
  simp [online]; intro; omega

theorem stopped_offline (h : Heartbeat) (now : Nat) (s : h.state = "stopped") : online (some h) now = false := by
  simp [online, s]

theorem never_seen_offline (now : Nat) : online none now = false := rfl

/-- A runner that isn't online is never overdue: what it last said may be long out of date. -/
theorem overdue_online (hb : Option Heartbeat) (now : Nat) (o : overdue hb now = true) : online hb now = true := by
  unfold overdue at o
  cases hb with
  | none => simp at o
  | some h => simp only [Option.any_some, Bool.and_eq_true] at o; exact o.1.1

/-- A waiting job's reason, while the runner is offline, says so. -/
theorem offline_reason (hb : Option Heartbeat) (now : Nat) (jobs : List Job) (j : Job) (o : online hb now = false) :
    waitReason hb now jobs j = s!"the macOS runner is offline, {lastSeen hb now}" := by
  simp [waitReason, o]

/-! ## The queue -/

def job (repo ref : String) (run created : Nat) (running := false) : Job :=
  { repo, ref, sha := s!"{run}0000000000", run, running, created }

def heartbeat (state : String) (seen since : Nat) : Heartbeat := { seen, state, since, timeout := 10800 }

def queueCases : List (String × Bool) :=
  let a := job "core" "#3" 1 100
  let b := job "core" "main" 2 50
  let c := job "web" "#7" 3 200
  let r := job "web" "#5" 4 10 (running := true)
  let jobs := [a, b, c, r]
  let hb := some (heartbeat "running" 1000 900)
  [("the queue is the waiting jobs, oldest first", queue jobs == [b, a, c]),
   ("a job says where it is in the queue, behind which jobs, and what the runner runs",
     waitReason hb 1000 jobs c ==
       "queued third for the macOS runner, behind core main at 20000000, core#3 at 10000000; the runner is running web#5 at 40000000"),
   ("the oldest is next", (waitReason hb 1000 jobs b).startsWith "next for the macOS runner"),
   ("offline, it says when the runner was last seen",
     waitReason (some (heartbeat "waiting" 1000 900)) 2000 jobs a == "the macOS runner is offline, last seen 00:16 UTC"),
   ("a stopped runner says it stopped", lastSeen (some (heartbeat "stopped" 1000 900)) 1010 == "stopped at 00:16 UTC"),
   ("past its timeout, a running runner is overdue", overdue (some (heartbeat "running" 20000 100)) 20010 &&
     !overdue (some (heartbeat "running" 20000 10000)) 20010 && !overdue (some (heartbeat "waiting" 20000 100)) 20010),
   ("a heartbeat reads back", Heartbeat.parse? (toJson (heartbeat "waiting" 5 3)).compress == some (heartbeat "waiting" 5 3))]

/-! ## The dispatcher -/

/-- The dispatcher with a macOS runner, serving `core`'s GPU suite. -/
def withRunner (t : T) : T :=
  let c := t.env.config
  let repositories := c.repositories.map fun r => if r.name == core then { r with gpu := true } else r
  { t with env := { t.env with macosRunner := true, config := { c with repositories } } }

/-- A run in `repo` whose `macos` job waits, or runs, made `ago` seconds since. -/
def macosRun (t : T) (repo : String) (id : Nat) (ref : String) (ago : Nat) (running := false) : IO Unit := do
  let created ← t.at ago
  let run : Guild.Forge.Run :=
    { id, workflow := "checks.yml", status := .running, sha := s!"{id}abcdef0123", event := "pull_request", created, ref }
  let jobs : List Guild.Forge.Job :=
    [{ id := id * 10, name := "gpu", status := .success, attempt := 1 },
     { id := id * 10 + 1, name := "macos", status := if running then .running else .waiting, attempt := 1 }]
  t.repo repo fun r => { r with runs := r.runs.push { run, jobs } }

def beat (t : T) (state : String) (ago sinceAgo : Nat) : IO Unit := do
  let now := (← t.env.now).toUInt64.toNat
  IO.FS.writeFile (heartbeatFile t.control) (toJson (heartbeat state (now - ago) (now - sinceAgo))).compress

def macosNotices (t : T) : ExceptT String IO (List String) := do
  return (← t.io (q "SELECT key FROM notices WHERE kind='macos' ORDER BY id")).toList.map (·.str "key")

def statusMacos (t : T) : ExceptT String IO Json := do
  return ((← t.io status).getObjVal? "macos").toOption.getD .null

def labels (j : Json) (k : String) : List String :=
  match j.getObjVal? k with
  | .ok (.arr xs) => xs.toList.filterMap fun x => (x.getObjValAs? String "label").toOption
  | _ => []

def cases : List (String × (T → Check)) := [
  ("jobs waiting while the runner is offline are one notice, and the status lists them oldest first", fun t => do
    let t := withRunner t
    macosRun t core 1 "#3" 600
    macosRun t core 2 "main" 1200
    t.io checkMacos
    t.io checkMacos
    same (← macosNotices t) ["macos-offline:0"]
    let m ← statusMacos t
    same ((m.getObjValAs? Bool "online").toOption) (some false) "online"
    same (labels m "waiting") ["t-core main at 2abcdef0", "t-core#3 at 1abcdef0"]),
  ("a runner online and waiting raises nothing", fun t => do
    let t := withRunner t
    beat t "waiting" 10 300
    macosRun t core 1 "#3" 600
    t.io checkMacos
    same (← macosNotices t) []
    same (((← statusMacos t).getObjValAs? Bool "online").toOption) (some true) "online"),
  ("a job run past the runner's timeout is one notice, naming it", fun t => do
    let t := withRunner t
    beat t "running" 10 (4 * 3600)
    macosRun t core 1 "#3" (4 * 3600) (running := true)
    t.io checkMacos
    t.io checkMacos
    let some text := (← t.io (q "SELECT text FROM notices WHERE kind='macos'"))[0]?.map (·.str "text") | throw "no notice"
    ensure ((text.splitOn "t-core#3 at 1abcdef0").length > 1) s!"the notice doesn't name the job: {text}"
    same ((← macosNotices t).length) 1 "notices"
    same (labels (← statusMacos t) "running") ["t-core#3 at 1abcdef0"]),
  ("only GPU repositories' jobs count", fun t => do
    let t := withRunner t
    macosRun t scale 1 "#3" 600
    t.io checkMacos
    same (← macosNotices t) []),
  ("without a runner, nothing is checked or shown", fun t => do
    macosRun t core 1 "#3" 600
    t.io checkMacos
    same (← macosNotices t) []
    same (← statusMacos t) .null)]

def check : IO Bool := do
  let mut ok := true
  for (name, passed) in queueCases do
    unless passed do
      IO.eprintln s!"Macos: {name}"
      ok := false
  return (← runCases "the macOS runner" cases) && ok

end GuildTests.Macos

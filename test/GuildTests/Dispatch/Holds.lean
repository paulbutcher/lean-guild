/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
import GuildTests.Dispatch.Runs

namespace GuildTests.Dispatch.Holds

open Guild Guild.Dispatcher GuildTests.Dispatch GuildTests.Dispatch.Runs

structure Interval where
  reason : String
  detail : String
  started : Float
  ended : Option Float
  deriving BEq, Repr

def intervals (t : T) (agent := "core") : IO (List Interval) := do
  let rows ← t.run (q "SELECT reason, detail, started, ended FROM holds WHERE agent=? ORDER BY id" [agent])
  return rows.toList.map fun r =>
    { reason := r.str "reason", detail := r.str "detail", started := r.real "started", ended := r.real? "ended" }

def tick (t : T) : IO Unit := t.run noteHolds

def touch (t : T) (name : String) : IO Unit := IO.FS.writeFile (t.control / name) ""
def clear (t : T) (name : String) : IO Unit := do
  if ← (t.control / name).pathExists then IO.FS.removeFile (t.control / name)

def cases : List (String × (T → Check)) := [
  ("each hold on queued work is one interval, with its reason and deciding value", fun t => do
    let t0 ← t.env.now
    trigger t "core" "work:1" "some work"
    tick t
    t.pass 10
    -- Back-off: every queued trigger waits.
    t.io (exec "UPDATE triggers SET not_before=?" [(t0 + 600 : Float)])
    tick t
    t.pass 10
    -- The cap: a day's worth of runs.
    t.io (exec "UPDATE triggers SET not_before=NULL")
    let cap := t.env.capOf "core"
    for _ in List.range cap do
      t.io (exec "INSERT INTO runs (agent, claimed, ended, outcome) VALUES ('core',?,?,'completed')" [t0, t0])
    tick t
    t.pass 10
    t.io (exec "DELETE FROM runs")
    touch t "paused"
    tick t
    t.pass 10
    clear t "paused"; touch t "draining"
    tick t
    t.pass 10
    clear t "draining"; touch t "stopped-core"
    tick t
    t.pass 60
    clear t "stopped-core"
    t.io (runnerSeen "core")
    let some c ← t.io (claim "core") | throw "no claim"
    tick t
    t.pass 30
    tick t
    let at_ (s : Nat) := some (t0 + s.toFloat)
    let got ← intervals t
    same (got.map fun i => (i.reason, i.started, i.ended))
      [("debounce", t0, at_ 10), ("back-off", t0 + 10, at_ 20), ("cap", t0 + 20, at_ 30),
       ("paused", t0 + 30, at_ 40), ("draining", t0 + 40, at_ 50), ("stopped", t0 + 50, at_ 110)]
    let detail (r : String) := ((got.find? (·.reason == r)).map (·.detail)).getD ""
    ensure (has (detail "debounce") s!"the newest trigger at {Time.iso t0}") (detail "debounce")
    ensure (has (detail "back-off") s!"until {Time.iso (t0 + 600)}") (detail "back-off")
    ensure (has (detail "cap") s!"cap of {cap} runs, with {cap} runs") (detail "cap")
    same (detail "paused", detail "draining", detail "stopped")
      ("control/paused", "control/draining", "control/stopped-core")
    let kit ← t.io (q "SELECT state, agent, started, ended FROM control_states ORDER BY id")
    same (kit.toList.map fun r => (r.str "state", r.str "agent", r.real "started", r.real? "ended"))
      [("paused", "", t0 + 30, at_ 40), ("draining", "", t0 + 40, at_ 50), ("stopped", "core", t0 + 50, at_ 110)]
    -- While the run is under way, nothing is held.
    discard <| t.io (endRun "core" c.run (report "completed"))
    same (← intervals t).length 6),
  ("a runner that never calls in holds due work, and the status says so", fun t => do
    trigger t "core" "work:1" "some work"
    t.io (exec "UPDATE triggers SET created=?" [← ago t 3600])
    tick t
    same ((← intervals t).map (·.reason)) ["runner silent"]
    let s ← t.io status
    let reason := do
      let w ← ((← (← s.getObjVal? "agents").getObjVal? "core").getObjVal? "waiting")
      (← w.getObjVal? "reason").getStr?
    same reason.toOption (some "runner silent")),
  ("a quiet trigger skipped while its agent is busy is recorded with its key, once", fun t => do
    trigger t "core" "work:1" "some work"
    for _ in [1, 2] do t.io (queue { agent := "core", key := "quiet:1", description := "a quiet one", quiet := true })
    let rows ← t.io (q "SELECT what, subject FROM quiet WHERE agent='core'")
    same (rows.toList.map fun r => (r.str "what", r.str "subject")) [("skipped while busy", "quiet:1")]),
  ("a claim abandoned unstarted is recorded with its run", fun t => do
    trigger t "core" "work:1" "some work"
    t.io (exec "UPDATE triggers SET created=?" [← ago t 3600])
    let some c ← t.io (claim "core") | throw "no claim"
    t.pass (t.env.timings.claimStart.toUInt64.toNat + 1)
    t.io abandonUnstarted
    let rows ← t.io (q "SELECT what, subject FROM quiet WHERE agent='core'")
    same (rows.toList.map fun r => (r.str "what", r.str "subject")) [("abandoned", s!"run {c.run}")])]

/-! ## Any sequence -/

inductive Step where
  | trigger | pass (s : Nat) | backoff | clearBackoff | pause | drain | stop | resume | seen | claim | finish
  deriving Repr

def stepOf (n : Nat) : Step :=
  match n % 11 with
  | 0 => .trigger | 1 => .pass 30 | 2 => .backoff | 3 => .clearBackoff | 4 => .pause | 5 => .drain
  | 6 => .stop | 7 => .resume | 8 => .seen | 9 => .claim | _ => .finish

def apply (t : T) (s : Step) (k : Nat) : Check := do
  match s with
  | .trigger => trigger t "core" s!"work:{k}" "some work"
  | .pass n => t.pass n
  | .backoff => t.io (exec "UPDATE triggers SET not_before=? WHERE run_id IS NULL" [((← t.env.now) + 300 : Float)])
  | .clearBackoff => t.io (exec "UPDATE triggers SET not_before=NULL WHERE run_id IS NULL")
  | .pause => touch t "paused"
  | .drain => touch t "draining"
  | .stop => touch t "stopped-core"
  | .resume => do clear t "paused"; clear t "draining"; clear t "stopped-core"
  | .seen => t.io (runnerSeen "core")
  | .claim => discard <| t.io (claim "core")
  | .finish =>
    for r in ← t.io (q "SELECT id FROM runs WHERE agent='core' AND ended IS NULL") do
      discard <| t.io (endRun "core" (r.nat "id") (report "completed"))

/-- After any sequence of triggers, control changes and claims, one agent's intervals don't
overlap, and each moment its queued work was held is covered by exactly the interval for its
reason, and no other moment by any. -/
def covered (steps : List Nat) : IO (Except String Unit) := do
  let t ← T.new
  let mut seen : List (Float × Option String) := []
  let mut k := 0
  for n in steps do
    k := k + 1
    match ← (apply t (stepOf n) k).run with
    | .error m => return .error m
    | .ok () => pure ()
    tick t
    seen := ((← t.env.now), ((← t.run (waitFor "core")).hold).map (·.1)) :: seen
    t.pass 1
  let iv ← intervals t
  let sorted := iv.mergeSort (·.started ≤ ·.started)
  for (a, b) in sorted.zip (sorted.drop 1) do
    unless a.ended.any (· ≤ b.started) do return .error s!"{repr a} overlaps {repr b}"
  for (at_, reason) in seen do
    let over := iv.filter fun i => i.started ≤ at_ && i.ended.all (at_ < ·)
    match reason with
    | some r => unless over.map (·.reason) == [r] do
        return .error s!"held for {r} at {Time.iso at_}, covered by {repr over}"
    | none => unless over.isEmpty do
        return .error s!"not held at {Time.iso at_}, but covered by {repr over}"
  return .ok ()

def check : IO Bool := do
  let a ← runCases "dispatcher holds" cases
  IO.setRandSeed 7
  let mut ok := true
  for i in List.range 100 do
    let len ← IO.rand 5 40
    let steps ← (List.range len).mapM fun _ => IO.rand 0 10
    match ← covered steps with
    | .ok () => pure ()
    | .error m =>
      IO.println s!"FAIL (dispatcher holds): sequence {i}, steps {steps}: {m}"
      ok := false
      break
  if ok then IO.println "PASS (dispatcher holds): 100 random sequences, each held moment covered by exactly one interval"
  return a && ok

end GuildTests.Dispatch.Holds

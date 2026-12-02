/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
module

public import Guild.Forge
public import Guild.Dispatcher.Time
public import Json
import JsonDeriving

/-! The macOS runner as the kit sees it. It runs on the Mac, outside the kit's containers:
`scripts/macos-runner.sh run` writes a heartbeat to `control/macos-runner.json` as it goes, and the
forge's runs say which `macos` jobs it is running and which wait for it. The dispatcher, the web UI
and `forge ci` all read it through this module. -/

@[expose] public section

namespace Guild.Macos

open Guild.Forge Json

def heartbeatFile (control : System.FilePath) : System.FilePath := control / "macos-runner.json"

/-- What `macos-runner.sh run` last wrote: when, in seconds since the epoch, what it was doing
(`starting` a VM, `waiting` for a job, `running` one, or `stopped`) and since when, and the
runner's job timeout in seconds. -/
structure Heartbeat where
  seen : Nat
  state : String
  since : Nat
  timeout : Nat
  deriving FromJson, ToJson, BEq, Repr

/-- The heartbeat is written every 30 seconds: one older than this is from a runner that stopped
without saying so, such as a Mac that slept. -/
def stale : Nat := 90

def Heartbeat.parse? (text : String) : Option Heartbeat :=
  (parse text).toOption.bind fun j => (fromJson? j).toOption

def readHeartbeat (control : System.FilePath) : IO (Option Heartbeat) := do
  let path := heartbeatFile control
  unless ← path.pathExists do return none
  return Heartbeat.parse? (← IO.FS.readFile path)

def online (hb : Option Heartbeat) (now : Nat) : Bool :=
  hb.any fun h => h.state != "stopped" && now ≤ h.seen + stale

/-- A `macos` job that is waiting for the runner or running on it. -/
structure Job where
  repo : Repo
  /-- `#n` for a pull request, or the branch. -/
  ref : String
  sha : String
  run : Nat
  running : Bool
  /-- When its run was made, in seconds since the epoch. -/
  created : Nat
  deriving BEq, Repr

def Job.label (j : Job) : String :=
  let at_ := s!"at {j.sha.take 8}"
  if j.ref.startsWith "#" then s!"{j.repo}{j.ref} {at_}"
  else if j.ref.isEmpty then s!"{j.repo} {at_}" else s!"{j.repo} {j.ref} {at_}"

/-- The jobs waiting for the runner, oldest first: the forge hands them out in that order. -/
def queue (jobs : List Job) : List Job :=
  (jobs.filter (!·.running)).mergeSort fun a b => a.created < b.created || (a.created == b.created && a.run ≤ b.run)

def ordinal : Nat → String
  | 1 => "first" | 2 => "second" | 3 => "third" | 4 => "fourth" | 5 => "fifth"
  | n => s!"{n}th"

/-- A time of day, in UTC, or the whole time when it isn't today. -/
def clock (now t : Nat) : String :=
  let iso := Guild.Dispatcher.Time.iso t.toFloat
  if now / 86400 == t / 86400 then s!"{((iso.drop 11).take 5).toString} UTC" else iso

def lastSeen (hb : Option Heartbeat) (now : Nat) : String :=
  match hb with
  | some h => if h.state == "stopped" then s!"stopped at {clock now h.seen}" else s!"last seen {clock now h.seen}"
  | none => "never seen"

/-- Why a waiting job waits: the runner is offline, or the jobs ahead of it. -/
def waitReason (hb : Option Heartbeat) (now : Nat) (jobs : List Job) (j : Job) : String :=
  if !online hb now then s!"the macOS runner is offline, {lastSeen hb now}"
  else
    let ahead := (queue jobs).takeWhile (· != j)
    let busy := (jobs.filter (·.running)).map (·.label)
    let doing := match busy with
      | [] => "the runner is free"
      | ls => s!"the runner is running {", ".intercalate ls}"
    if ahead.isEmpty then s!"next for the macOS runner; {doing}"
    else s!"queued {ordinal (ahead.length + 1)} for the macOS runner, behind {", ".intercalate (ahead.map (·.label))}; {doing}"

/-- Whether the runner has run one job for longer than its timeout allows, as its heartbeat says. -/
def overdue (hb : Option Heartbeat) (now : Nat) : Bool :=
  hb.any fun h => online hb now && h.state == "running" && now > h.since + h.timeout

/-- The `macos` jobs waiting or running in the repositories named. -/
def jobs (f : Forge) (repos : List Repo) : M (List Job) := do
  let mut out := []
  for repo in repos do
    for r in ← f.activeRuns repo do
      for j in ← f.jobs repo r.id do
        if j.name == "macos" && (j.status == .waiting || j.status == .running) then
          out := out ++ [{ repo, ref := r.ref, sha := r.sha, run := r.id, running := j.status == .running,
                           created := (Guild.Dispatcher.Time.when r.created).toUInt64.toNat }]
  return out

end Guild.Macos

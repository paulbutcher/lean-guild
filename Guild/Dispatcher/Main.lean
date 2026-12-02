/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
module

import Guild.Dispatcher.Service

/-! The dispatcher's command line: with no arguments it serves.

The project's configuration is the kit's export, `CONFIG_FILE`. Its settings come from the
environment: `FORGE_ORG`, `HUMAN_USER` and `FORGE_WEB_URL`, and optionally `FORGE_URL`,
`DISPATCHER_ACCOUNT`, `GATEKEEPER_ACCOUNT`, `STATE_DIR`, `CONTROL_DIR`, `DISPATCHER_SECRETS`,
`RUNNER_KEYS_DIR`, `PORT`, `RUN_ARCHIVE`, `DISPATCHER_WATCHDOG_SECONDS`, `MACOS_RUNNER`, and the timings, by the
reference's names. -/

open Guild Guild.Dispatcher Json

def opt (name default : String) : IO String := do return (← IO.getEnv name).getD default

def need (name : String) : IO String := do
  match ← IO.getEnv name with
  | some v => if v.isEmpty then throw (IO.userError s!"{name} is empty") else pure v
  | none => throw (IO.userError s!"{name} is not set")

def seconds (name : String) (default : Float) : IO Float := do
  return ((← IO.getEnv name).bind parseFloat?).getD default

def log (m : String) : IO Unit := do
  let err ← IO.getStderr
  err.putStrLn s!"dispatcher: {m}"
  err.flush


/-- Each of the process's threads: its name, its state and what it waits in, from `/proc`, as a
debugger can't always reach it in a container. -/
def threads : IO (List String) := do
  let read (p : System.FilePath) : IO String := do
    try return (← IO.FS.readFile p).trimAscii.toString catch _ => return "?"
  let tasks : List IO.FS.DirEntry ← try pure (← System.FilePath.readDir "/proc/self/task").toList catch _ => pure []
  tasks.mapM fun d => do
    let state := ((← read (d.path / "stat")).splitOn ") ").getD 1 "?" |>.take 1
    return s!"{d.fileName} {← read (d.path / "comm")} {state} {← read (d.path / "wchan")}"

/-- Asks the dispatcher's own `/healthz` every `every` seconds. After three answers missed in a row
it logs every thread and exits, so that Docker's restart policy starts it again: a hung dispatcher
otherwise stops the whole kit, quietly. `DISPATCHER_WATCHDOG_SECONDS=0` turns it off, to keep a
hung dispatcher for a debugger. -/
def watchdog (port : Nat) (every : Float) : IO Unit := do
  let mut missed := 0
  repeat
    IO.sleep (every * 1000).toUInt32
    let r ← Leancurl.Curl.send { url := s!"http://127.0.0.1:{port}/healthz", timeoutMs := some 10000 }
    if r matches .ok { status := 200, .. } then missed := 0 else missed := missed + 1
    if missed ≥ 3 then
      log s!"no answer to /healthz three times in a row, {every.toUInt64} seconds apart; its threads (id, name, state, wait):"
      for t in ← threads do log s!"  {t}"
      log "exiting, for Docker to start it again"
      IO.Process.exit 1
def timings : IO Timings := do
  let delays := ((← opt "ENV_RETRY_DELAYS" "300,900,3600").splitOn ",").filterMap parseFloat?
  return {
    debounce := ← seconds "DEBOUNCE_SECONDS" 60, maxDelay := ← seconds "MAX_DELAY_SECONDS" 900,
    reconcile := ← seconds "RECONCILE_SECONDS" 900, settle := ← seconds "CONFORMANCE_SETTLE_SECONDS" 600,
    stuck := ← seconds "MERGE_STUCK_SECONDS" 600, noCi := ← seconds "CI_MISSING_SECONDS" 600,
    ciLate := ← seconds "CI_LATE_SECONDS" 3600, openedHold := ← seconds "PR_OPENED_HOLD_SECONDS" 600,
    retries := (← seconds "MAX_RUN_RETRIES" 2).toUInt64.toNat, retryDelay := ← seconds "RETRY_DELAY_SECONDS" 300,
    envDelays := if delays.isEmpty then [300, 900, 3600] else delays,
    limitMargin := ← seconds "LIMIT_RESET_MARGIN_SECONDS" 120, idle := ← seconds "IDLE_SECONDS" 1200,
    claimStart := ← seconds "CLAIM_START_SECONDS" 900, itemMaxAge := ← seconds "ITEM_CACHE_SECONDS" 3600 }

def serve : IO UInt32 := do
  let configFile ← opt "CONFIG_FILE" "/etc/guild/config.json"
  let config ← match (parse (← IO.FS.readFile configFile)).toOption.map (fromJson? (α := Guild.Config)) with
    | some (.ok c) => pure c
    | _ => throw (IO.userError s!"{configFile} isn't the kit's configuration")
  let secrets : System.FilePath := ← opt "DISPATCHER_SECRETS" "/run/secrets/dispatcher"
  let tokenFile := secrets / "token"
  -- Bootstrap makes the token after the kit starts.
  unless ← tokenFile.pathExists do
    log s!"waiting for {tokenFile}"
    repeat
      IO.sleep 10000
      if ← tokenFile.pathExists then break
  let token := (← IO.FS.readFile tokenFile).trimAscii.toString
  let org ← need "FORGE_ORG"
  let me ← opt "DISPATCHER_ACCOUNT" "dispatcher"
  let stateDir : System.FilePath := ← opt "STATE_DIR" "/state"
  IO.FS.createDirAll stateDir
  let clock := Time.unixNow
  let started ← clock
  let e : Env :=
    { config, org, human := ← need "HUMAN_USER", forgeWeb := ((← need "FORGE_WEB_URL").dropSuffix "/").toString,
      gatekeeper := ← opt "GATEKEEPER_ACCOUNT" "gatekeeper", me,
      forge := Forge.Forgejo.connect { url := ← opt "FORGE_URL" "http://forgejo:3000", org, account := me, token },
      db := ← openLedger (stateDir / "ledger.db"), control := ← opt "CONTROL_DIR" "/control", stateDir,
      keysDir := ← opt "RUNNER_KEYS_DIR" "/run/secrets/runner-keys", adminKeyFile := secrets / "admin-key", archive := ← opt "RUN_ARCHIVE" "/var/lib/guild/archive",
      macosRunner := (← opt "MACOS_RUNNER" "off") == "on",
      timings := ← timings, caches := ← Caches.new, now := clock, log,
      later := fun delay act => discard <| IO.asTask (prio := .dedicated) do IO.sleep (delay * 1000).toUInt32; act,
      started }
  let e := e.forgetWrites
  discard <| firstStarted.run e
  -- Until the first check, CI may be running anywhere.
  for r in e.repos do (ciMayRun r).run e
  let keys : Keys := { webhookSecret := secrets / "webhook-secret", adminKey := e.adminKeyFile }
  let port := (← opt "PORT" "8080").toNat?.getD 8080
  let addr : Std.Net.SocketAddress := .v4 { addr := Std.Net.IPv4Addr.ofParts 0 0 0 0, port := port.toUInt16 }
  discard <| (Std.Http.Server.serve addr (app e keys)).block
  log s!"listening on :{port}; agents: {", ".intercalate config.agentNames}"
  -- The HTTP server's work runs on the shared task pool: what sleeps, or waits on the forge, has a
  -- thread of its own, so that it never holds a worker the server needs.
  discard <| IO.asTask (prio := .dedicated) (every e 60 "the idler" idler)
  discard <| IO.asTask (prio := .dedicated) (every e 5 "rechecking timers" rechecker)
  discard <| IO.asTask (prio := .dedicated) (every e 5 "noting why queued work waits" noteHolds)
  let watch ← seconds "DISPATCHER_WATCHDOG_SECONDS" 30
  if watch > 0 then discard <| IO.asTask (prio := .dedicated) (watchdog port watch)
  -- Until a sweep has gone through, as when the forge started after the dispatcher, try again
  -- every minute rather than waiting the whole interval, since webhooks wait on it.
  repeat
    try reconciler.run e catch err => log s!"the reconciler failed: {err}"
    let seeded := (← (kvGet "rules-seeded").run e).isSome
    IO.sleep ((if seeded then e.timings.reconcile else 60) * 1000).toUInt32
  return 0

public def main (args : List String) : IO UInt32 := do
  match args with
  | [] => serve
  | _ => IO.eprintln "usage: guild-dispatcher"; return 2

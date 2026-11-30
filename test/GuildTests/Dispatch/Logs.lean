/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
import GuildTests.Dispatch.Runs

namespace GuildTests.Dispatch.Logs

open Guild Guild.Dispatcher GuildTests.Dispatch GuildTests.Dispatch.Runs Json

/-- The dispatcher with an archive of its own, as the agents' runners write it: a folder per agent. -/
def withArchive (t : T) : IO (T × System.FilePath) := do
  let dir := t.control.parent.getD "." / "archive"
  IO.FS.createDirAll (dir / "core" / "runs")
  return ({ t with env := { t.env with archive := dir } }, dir)

def logOf (t : T) (id : Nat) : ExceptT String IO (Bool × Bool × Option String) := do
  let j ← t.io (runLog id)
  let get (k : String) := (j.getObjVal? k).toOption
  return ((get "found").bind (·.getBool?.toOption) |>.getD false,
          (get "running").bind (·.getBool?.toOption) |>.getD false,
          (get "log").bind (·.getStr?.toOption))

def cases : List (String × (T → Check)) := [
  ("a run's log is read from the archive as its runner writes it, and after it ends", fun t => do
    let (t, dir) ← withArchive t
    trigger t "core" "work:1" "some work"
    t.io (exec "UPDATE triggers SET created=?" [← ago t 3600])
    let some c ← t.io (claim "core") | throw "no claim"
    -- Where the runner reports it, inside the agent's container.
    t.io (exec "UPDATE runs SET started=?, archived_log=? WHERE id=?"
      [← t.env.now, "/var/lib/guild/archive/runs/20261125-110000-abc.md", c.run])
    same (← logOf t c.run) (true, true, none) "before the log arrives"
    IO.FS.writeFile (dir / "core" / "runs" / "20261125-110000-abc.md") "# core\n\nFirst."
    same (← logOf t c.run) (true, true, some "# core\n\nFirst.")
    -- A character the runner is part-way through writing waits for the rest of it.
    IO.FS.writeBinFile (dir / "core" / "runs" / "20261125-110000-abc.md") ("# core\n\nFirst. é".toUTF8.extract 0 16)
    same (← logOf t c.run) (true, true, some "# core\n\nFirst. ")
    IO.FS.writeFile (dir / "core" / "runs" / "20261125-110000-abc.md") "# core\n\nFirst.\n\nEnded."
    discard <| t.io (endRun "core" c.run (report "completed"))
    same (← logOf t c.run) (true, false, some "# core\n\nFirst.\n\nEnded.")),
  ("no such run is said so", fun t => do
    same (← logOf t 99) (false, false, none)),
  ("a path in the ledger reaches only run logs in the run's agent's folder", fun t => do
    let (t, dir) ← withArchive t
    IO.FS.createDirAll (dir / "sessions")
    IO.FS.writeFile (dir / "sessions" / "secret.jsonl") "the human's session"
    IO.FS.writeFile (dir / "core" / "runs" / "x.jsonl") "a transcript"
    for (i, stored) in ([(1, "/var/lib/guild/archive/../sessions/secret.jsonl"), (2, "/var/lib/guild/archive/runs/x.jsonl"),
                        (3, "../sessions/secret.jsonl")] : List (Nat × String)) do
      t.io (exec "INSERT INTO runs (id, agent, claimed, archived_log) VALUES (?,?,?,?)" [i, "core", ← t.env.now, stored])
      same ((← logOf t i).2.2) none s!"run {i}, {stored}"),
  ("a log is a plainly named markdown file, in a plainly named agent's folder", fun _ => do
    let some _ := Guild.Dispatcher.archivedLog "/a" "core" "/x/runs/y.md" | throw "a plain log name"
    ensure (Guild.Dispatcher.archivedLog "/a" ".." "/x/runs/y.md").isNone "an agent named .."
    ensure (Guild.Dispatcher.archivedLog "/a" "core" "/x/runs/.md").isNone "a hidden file")]

def check : IO Bool := runCases "dispatcher run logs" cases

end GuildTests.Dispatch.Logs

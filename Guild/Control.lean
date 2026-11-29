/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
module

/-! The human's brakes, as files in `control/` under `STATE_DIR`, with the reference's names and
meanings, so either kit sees the other's. Each is read afresh whenever it matters, so a brake
takes effect without a restart. -/

@[expose] public section

namespace Guild.Control

def pausedFile (dir : System.FilePath) : System.FilePath := dir / "paused"
def drainingFile (dir : System.FilePath) : System.FilePath := dir / "draining"
def stoppedFile (dir : System.FilePath) (agent : String) : System.FilePath := dir / s!"stopped-{agent}"
def stopRunFile (dir : System.FilePath) (run : Nat) : System.FilePath := dir / s!"stop-run-{run}"

/-- Nothing changes in the forge but by the human: no run starts, a run under way stops, and the
gatekeeper approves and releases nothing. -/
def paused (dir : System.FilePath) : IO Bool := (pausedFile dir).pathExists

/-- Runs under way finish, and none starts. -/
def draining (dir : System.FilePath) : IO Bool := (drainingFile dir).pathExists

/-- The agent takes no work, which the reference ignores. -/
def stopped (dir : System.FilePath) (agent : String) : IO Bool := (stoppedFile dir agent).pathExists

/-- The human asked for the run to stop. -/
def stopAsked (dir : System.FilePath) (run : Nat) : IO Bool := (stopRunFile dir run).pathExists

end Guild.Control

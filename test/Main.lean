/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
import GuildTests

/-- The scratch folders the dispatcher and UI tests make, one for each case: left in place, they
pile up by the hundred thousand and swamp the editor's file watcher. -/
def tidy : IO Unit := do
  for d in [".lake/dispatch-test", ".lake/ui-test"] do
    let p : System.FilePath := (← IO.currentDir) / d
    if ← p.pathExists then IO.FS.removeDirAll p

def main : IO UInt32 := do
  tidy
  let results := [← GuildTests.Fuel.check, ← GuildTests.Interface.check, ← GuildTests.Contract.checkFake, ← GuildTests.Forge.check, ← GuildTests.Gatekeeper.check, ← GuildTests.Hook.check, ← GuildTests.Tools.check, ← GuildTests.Runner.check, ← GuildTests.Dispatch.Issues.check, ← GuildTests.Dispatch.Asks.check, ← GuildTests.Dispatch.Units.check, ← GuildTests.Dispatch.Obligations.check, ← GuildTests.Dispatch.Runs.check, ← GuildTests.Dispatch.Properties.check, ← GuildTests.Dispatch.Runs.checkAdditions, ← GuildTests.Dispatch.Holds.check, ← GuildTests.Dispatch.Logs.check, ← GuildTests.Macos.check, ← GuildTests.Ui.check, ← GuildTests.World.check]
  tidy
  pure (if results.all id then 0 else 1)

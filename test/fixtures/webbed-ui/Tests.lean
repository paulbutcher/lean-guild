/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
import WebbedUi

/-- The tests that need no GPU. -/
def plain : IO UInt32 := do
  if colour.length == 4 && colour.all (· ≤ 255) then
    IO.println "plain: the colour has four channels"; return 0
  IO.println "plain: the colour isn't RGBA"; return 1

/-- The GPU suite: the browser tests, which Node runs in each browser this machine offers. -/
def gpu : IO UInt32 := do
  let child ← IO.Process.spawn
    { cmd := "node", args := #["test/browser.mjs", ",".intercalate (colour.map toString)] }
  child.wait

/-- Everything, or with `GUILD_GPU=1`, as the macOS runner sets it, the GPU suite alone. -/
def main : IO UInt32 := do
  let onlyGpu := (← IO.getEnv "GUILD_GPU") == some "1"
  let p ← if onlyGpu then pure 0 else plain
  let g ← gpu
  return if p == 0 && g == 0 then 0 else 1

/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
import GuildTests.Checks

namespace GuildTests

namespace Release
open Guild.Release

def finished : Name → Bool | .upToDate => true | _ => false

theorem told : ∀ f : Facts, f.valid → GuildTests.told state finished f := by
  intro ⟨a, b, c, d, e, g, h, i, j, k⟩; revert a b c d e g h i j k; decide +kernel

theorem movesOn : ∀ f : Facts, f.valid → GuildTests.movesOn Facts.valid state steps f := by
  intro ⟨a, b, c, d, e, g, h, i, j, k⟩; revert a b c d e g h i j k; decide +kernel

theorem canFinish : ∀ f : Facts, f.valid → GuildTests.canFinish state steps 12 f := by
  intro ⟨a, b, c, d, e, g, h, i, j, k⟩; revert a b c d e g h i j k; decide +kernel

end Release

namespace Issue
open Guild.Issue

def finished : Name → Bool | .closed => true | _ => false

theorem told : ∀ f : Facts, f.valid → GuildTests.told state finished f := by
  intro ⟨a, b, c, d, e, g, h, i, j, k, l, m, n, o, p⟩; revert a b c d e g h i j k l m n o p; decide +kernel

theorem movesOn : ∀ f : Facts, f.valid → GuildTests.movesOn Facts.valid state steps f := by
  intro ⟨a, b, c, d, e, g, h, i, j, k, l, m, n, o, p⟩; revert a b c d e g h i j k l m n o p; decide +kernel

theorem canFinish : ∀ f : Facts, f.valid → GuildTests.canFinish state steps 12 f := by
  intro ⟨a, b, c, d, e, g, h, i, j, k, l, m, n, o, p⟩; revert a b c d e g h i j k l m n o p; decide +kernel

theorem adopted_blocked (f : Facts) (hk : f.kind = .recommendation) (ha : f.adopted = true)
    (ho : f.isOpen = true) (hb : f.hold = .blocked) :
    (state f).name = .blocked ∧ (state f).holders = [.blockers] := by
  simp [state, hk, ha, ho, hb, Guild.Hold.state, Guild.HoldNames.blocked]

theorem adopted_then_coordinator (f : Facts) (hk : f.kind = .recommendation) (ha : f.adopted = true)
    (ho : f.isOpen = true) (hb : f.hold = .none) :
    (state f).name = .adopted ∧ (state f).holders = [.coordinator] := by
  simp [state, hk, ha, ho, hb, Guild.Hold.state]

theorem not_adopted_with_human (f : Facts) (hk : f.kind = .recommendation) (ha : f.adopted = false)
    (ho : f.isOpen = true) : (state f).name = .withHuman ∧ (state f).holders = [.human] := by
  simp [state, hk, ha, ho]

end Issue

/-- What waits on the human is exactly the units the human holds, whatever the units. -/
theorem heldByHuman_iff (units : List (String × List String)) (u : String) :
    u ∈ Guild.heldByHuman units ↔ ∃ hs, (u, hs) ∈ units ∧ Guild.Role.human.label ∈ hs := by
  simp [Guild.heldByHuman]

namespace Milestone
open Guild.Milestone

def finished : Name → Bool | .closed | .empty => true | _ => false

theorem told : ∀ f : Facts, f.valid → GuildTests.told state finished f := by
  intro ⟨a, b, c, d⟩; revert a b c d; decide +kernel

theorem movesOn : ∀ f : Facts, f.valid → GuildTests.movesOn Facts.valid state steps f := by
  intro ⟨a, b, c, d⟩; revert a b c d; decide +kernel

theorem canFinish : ∀ f : Facts, f.valid → GuildTests.canFinish state steps 12 f := by
  intro ⟨a, b, c, d⟩; revert a b c d; decide +kernel

end Milestone

namespace Kit
open Guild.Kit

def finished : Name → Bool | .finished | .notStarted => true | _ => false

theorem told : ∀ f : Facts, f.valid → GuildTests.told state finished f := by
  intro ⟨a, b, c, d⟩; revert a b c d; decide +kernel

theorem movesOn : ∀ f : Facts, f.valid → GuildTests.movesOn Facts.valid state steps f := by
  intro ⟨a, b, c, d⟩; revert a b c d; decide +kernel

theorem canFinish : ∀ f : Facts, f.valid → GuildTests.canFinish state steps 12 f := by
  intro ⟨a, b, c, d⟩; revert a b c d; decide +kernel

end Kit

end GuildTests

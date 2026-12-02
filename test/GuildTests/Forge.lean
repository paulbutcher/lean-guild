/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
import Guild.Forge.Forgejo
import GuildTests.Fuel

namespace GuildTests.Forge

open Guild.Forge Guild.Forge.Forgejo Plausible

theorem verdict_name : ∀ v ∈ [Verdict.approve, .requestChanges, .comment], verdict (verdictName v) = v := by
  decide +kernel

theorem fold_unreserved (l : List Char) (acc : String) (h : l.all unreserved = true) :
    l.foldl (fun acc c =>
      if unreserved c then acc.push c
      else (String.singleton c).toUTF8.foldl (fun a b =>
        (a.push '%').push (hexDigit (b.toNat / 16)) |>.push (hexDigit (b.toNat % 16))) acc) acc
      = acc ++ String.ofList l := by
  induction l generalizing acc with
  | nil => apply String.ext; simp
  | cons c l ih =>
    simp only [List.all_cons, Bool.and_eq_true] at h
    simp only [List.foldl_cons, h.1, ite_true]
    rw [ih _ h.2]
    apply String.ext
    simp


/-! ## CI's result for a commit -/

theorem newest_all_pass (rs : List JobRun) (h : newestRuns rs ≠ [])
    (pass : ∀ r ∈ newestRuns rs, r.status = .success ∨ r.status = .skipped) : ciOf rs = .success := by
  have none_fail : (newestRuns rs).any (fun r => [RunStatus.failure, .cancelled].contains r.status) = false := by
    rw [List.any_eq_false]
    intro r hr
    rcases pass r hr with e | e <;> simp only [e] <;> decide
  have all_pass : (newestRuns rs).all (fun r => r.status == .success || r.status == .skipped) = true := by
    rw [List.all_eq_true]
    intro r hr
    rcases pass r hr with e | e <;> simp only [e] <;> decide
  unfold ciOf
  rw [ite_eq_right (by simpa [List.isEmpty_iff] using h), ite_eq_right (by simp only [none_fail]; decide), ite_eq_left all_pass]

/-- Only a failed or cancelled job fails CI: a blocked one is waiting on the jobs it needs. -/
theorem fails_only_on_failure (rs : List JobRun)
    (h : ∀ r ∈ newestRuns rs, r.status ≠ .failure ∧ r.status ≠ .cancelled) :
    ciOf rs ≠ .failure ∧ ciOf rs ≠ .failing := by
  have none_fail : (newestRuns rs).any (fun r => [RunStatus.failure, .cancelled].contains r.status) = false := by
    rw [List.any_eq_false]
    intro r hr
    have := h r hr
    cases e : r.status <;> simp_all <;> exact ⟨rfl, rfl⟩
  simp only [ciOf]
  simp only [none_fail, Bool.false_eq_true, ite_false]
  split <;> (try split) <;> simp

/-- A failure is `failing` only while another job is still going: then the forge can't re-run it. -/
theorem failing_while_going (rs : List JobRun) (h : ciOf rs = .failing) :
    (newestRuns rs).any (!·.status.finished) = true := by
  revert h
  simp only [ciOf]
  split <;> (try split) <;> (try split) <;> simp_all [List.all_eq_true, List.any_eq_true]

/-- inkproof-web's run 1905: `build` failed while `macos` waited for a runner, and then ran. -/
def waitingRunner : Bool :=
  let at_ (job : String) (status : RunStatus) : JobRun := { job, at_ := "2026-12-01T13:00:00Z", status }
  let going := [at_ "checks.yml: build" .failure, at_ "checks.yml: macos" .waiting]
  let ended := [at_ "checks.yml: build" .failure, at_ "checks.yml: macos" .success]
  ciOf going == .failing && ciOf ended == .failure &&
    ciDetail going == "`checks.yml: build` failure; the run is still going, `checks.yml: macos` waiting" &&
    ciDetail ended == "`checks.yml: build` failure" && ciDetail [at_ "x" .success] == ""

/-- Runs of three jobs, each `(job, status)`, listed oldest first. -/
def runsOf (spec : List (Nat × Nat)) : List JobRun :=
  let statuses := [RunStatus.success, .failure, .running, .skipped, .cancelled]
  (spec.zipIdx).map fun ((j, s), i) =>
    { job := s!"checks / job{j % 3}", at_ := s!"2026-01-01T00:{toString (1000 + i)}Z",
      status := statuses.getD (s % statuses.length) .success }

/-- Only the newest run of each job counts: dropping the runs it supersedes, or listing the runs in
another order, changes nothing. A proof needs the invariant of `newestRuns`'s fold, that it holds the
newest run of each job seen so far, and `String`'s order as a strict total order. -/
def onlyNewestCounts (spec : List (Nat × Nat)) : Bool :=
  let rs := runsOf spec
  let newest := rs.filter fun r => !rs.any fun o => o.job == r.job && r.at_ < o.at_
  ciOf rs == ciOf newest && ciOf rs == ciOf rs.reverse

/-- The gpu case: a pull request's failed build, then a fast-forward, then the push's passing one. -/
def fastForwardPasses : Bool :=
  let s (context : String) (state : StatusState) (at_ : String) : Status := { context, state, updatedAt := at_ }
  ciOf ([s "checks / tested (pull_request)" .success "2026-11-29T16:24:45Z",
          s "checks / tested (push)" .success "2026-11-29T16:26:05Z",
          s "checks / build (pull_request)" .failure "2026-11-29T16:50:43Z",
          s "checks / build (push)" .success "2026-11-29T19:56:19Z"].map (·.jobRun)) == .success

/-- A name or a ref that needs no escaping reaches the forge as it is. -/
theorem encode_unreserved (s : String) (h : s.toList.all unreserved = true) : encode s = s := by
  unfold encode
  rw [fold_unreserved _ _ h]
  apply String.ext
  simp

/-- What `encode` writes can't end a query value or a path segment early. A property, since the
escapes come from folding over the character's UTF-8 bytes, where `ByteArray.foldl` has too few
lemmas for a short proof. -/
def safe (s : String) : Bool :=
  (encode s).toList.all fun c => unreserved c || c == '%'

def check : IO Bool := do
  let r ← Fuel.checkIO (∀ s : String, safe s = true) { numInst := 2000 }
  let encoded := r matches .success _
  IO.println (if encoded then "PASS: percent-encoding leaves nothing that ends a value"
    else s!"FAIL: percent-encoding left a character that ends a value: {r}")
  let r ← Fuel.checkIO (∀ spec : List (Nat × Nat), onlyNewestCounts spec = true) { numInst := 2000 }
  let newest := r matches .success _
  IO.println (if newest then "PASS: only the newest run of each job decides a commit's CI"
    else s!"FAIL: an older run of a job changed a commit's CI: {r}")
  IO.println (if fastForwardPasses then "PASS: a pull request's failed run, superseded by the push's, leaves the commit passing"
    else "FAIL: a pull request's failed run, superseded by the push's, still fails the commit")
  IO.println (if waitingRunner then "PASS: a failure while another job waits is failing, and says what it waits on"
    else "FAIL: a failure while another job waits")
  return encoded && newest && fastForwardPasses && waitingRunner

end GuildTests.Forge

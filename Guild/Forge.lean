/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
module

/-! Everything the kit does through a forge, as one account sees it: one `Forge` value per
account, since each service and agent acts with its own token. Each forge has an adapter, and the
tests a fake; the contract tests hold both to the same observations.

Times are the forge's own ISO 8601 strings in UTC, which order as text. -/

@[expose] public section

namespace Guild.Forge

inductive Error where
  /-- The forge answered, with a status the operation doesn't expect. -/
  | status (code : Nat) (message : String)
  /-- The request never got an answer. -/
  | transport (message : String)
  /-- The forge answered with something the adapter can't read. -/
  | decode (message : String)
  deriving Repr, BEq

def Error.toString : Error → String
  | .status code m => s!"the forge answered {code}: {m}"
  | .transport m => s!"the forge couldn't be reached: {m}"
  | .decode m => s!"the forge's answer couldn't be read: {m}"

instance : ToString Error := ⟨Error.toString⟩

abbrev M := ExceptT Error IO

/-- A repository, by its name in the project's organisation. -/
abbrev Repo := String

inductive Which where
  | «open» | closed | all
  deriving Repr, BEq, DecidableEq

inductive Kinds where
  | issues | pulls | all
  deriving Repr, BEq, DecidableEq

/-- Which issues to list. Every filter is applied exactly, by the adapter if the forge won't. -/
structure IssueQuery where
  which : Which := .open
  kinds : Kinds := .all
  /-- Items carrying all of these labels. -/
  labels : List String := []
  /-- Items updated at or after this time. -/
  since : Option String := none
  deriving Repr

/-- An issue, or a pull request seen as an issue. -/
structure Issue where
  number : Nat
  isPull : Bool
  isOpen : Bool
  title : String
  body : String
  author : String
  labels : List String
  assignees : List String
  createdAt : String
  updatedAt : String
  closedAt : Option String
  milestone : Option String
  deriving Repr, BEq

structure Pull where
  number : Nat
  isOpen : Bool
  merged : Bool
  title : String
  body : String
  author : String
  headSha : String
  headRef : String
  baseRef : String
  /-- `none` while the forge is still working it out. -/
  mergeable : Option Bool
  /-- Requested reviewers as the forge lists them. Forgejo also lists everyone who has approved,
  requested or not: the timeline's `reviewRequest` entries say who was asked. -/
  requestedReviewers : List String
  createdAt : String
  updatedAt : String
  mergedAt : Option String
  /-- The commit the merge made on the base branch. -/
  mergeSha : Option String := none
  deriving Repr, BEq

inductive Verdict where
  | approve | requestChanges | comment
  /-- A state the kit doesn't act on, such as a pending review. -/
  | other (name : String)
  deriving Repr, BEq, DecidableEq

structure Review where
  id : Nat
  author : String
  verdict : Verdict
  /-- The head commit it was given on. -/
  commit : String
  dismissed : Bool
  stale : Bool
  submittedAt : String
  body : String
  deriving Repr, BEq

structure Comment where
  id : Nat
  author : String
  body : String
  createdAt : String
  deriving Repr, BEq

/-- What happened to an issue or pull request, from its timeline. -/
inductive Event where
  | comment (id : Nat) (body : String)
  | label (name : String) (added : Bool)
  | closed
  | reopened
  | review
  | push
  | scheduleMerge
  | cancelScheduledMerge
  | reviewRequest (reviewer : String) (removed : Bool)
  | assign (assignee : String) (removed : Bool)
  | merged
  /-- Kept by its forge name, for anything the kit doesn't read. -/
  | other (kind : String)
  deriving Repr, BEq

structure Entry where
  time : String
  actor : String
  event : Event
  deriving Repr, BEq

inductive StatusState where
  | pending | success | failure | error | warning
  | other (name : String)
  deriving Repr, BEq, DecidableEq

/-- A commit status, as CI reports it. -/
structure Status where
  context : String
  state : StatusState
  updatedAt : String
  deriving Repr, BEq

inductive RunStatus where
  | waiting | running | success | failure | cancelled | skipped | blocked
  | other (name : String)
  deriving Repr, BEq, DecidableEq

def RunStatus.name : RunStatus → String
  | .waiting => "waiting" | .running => "running" | .success => "success" | .failure => "failure"
  | .cancelled => "cancelled" | .skipped => "skipped" | .blocked => "blocked" | .other s => s

/-- A blocked job waits on the jobs it needs, so it hasn't finished. -/
def RunStatus.finished : RunStatus → Bool
  | .success | .failure | .cancelled | .skipped => true
  | _ => false

/-- Whether a job has started, and so has a log. -/
def RunStatus.ran : RunStatus → Bool
  | .waiting | .skipped | .blocked => false
  | _ => true

/-- A CI run. Re-running it keeps the run, and raises its jobs' attempts. -/
structure Run where
  id : Nat
  workflow : String
  status : RunStatus
  sha : String
  event : String
  created : String
  /-- `#n` for pull request n's run, or the branch a push's ran on; empty if the forge didn't say. -/
  ref : String := ""
  deriving Repr, BEq

structure Job where
  id : Nat
  name : String
  status : RunStatus
  /-- 1 for the first attempt, one more for each re-run. -/
  attempt : Nat
  deriving Repr, BEq

/-! ## CI's result for a commit -/

inductive CiState where
  | none | running | success | failure
  /-- A job's newest run failed while another job's is still going: the forge can re-run the run
  only once it ends. -/
  | failing
  deriving Repr, BEq, DecidableEq, Inhabited

def CiState.name : CiState → String
  | .none => "none" | .running => "running" | .success => "success" | .failure => "failure"
  | .failing => "failure"

/-- One run of a CI job on a commit. Of two runs of a job, the one with the greater `at_` is newer. -/
structure JobRun where
  job : String
  at_ : String
  status : RunStatus
  deriving Repr, BEq

/-- Each job's newest run, in the order the jobs first appear; of two as new, the first listed. -/
def newestRuns (rs : List JobRun) : List JobRun :=
  rs.foldl (fun acc r =>
    if acc.any (·.job == r.job) then acc.map fun o => if o.job == r.job && o.at_ < r.at_ then r else o
    else acc ++ [r]) []

/-- CI's result for a commit: the newest run of each job decides, whatever event made it, since a
fast-forward merge leaves a pull request's runs on main's commit beside the push's. A job skipped by
its condition passes. -/
def ciOf (rs : List JobRun) : CiState :=
  let rs := newestRuns rs
  if rs.isEmpty then .none
  else if rs.any (fun r => [RunStatus.failure, .cancelled].contains r.status) then
    if rs.all (·.status.finished) then .failure else .failing
  else if rs.all (fun r => r.status == .success || r.status == .skipped) then .success
  else .running

/-- What a failure rests on: each job whose newest run failed, and while others are still going,
what they are doing. Empty unless a job failed. -/
def ciDetail (rs : List JobRun) : String :=
  let rs := newestRuns rs
  let failed := rs.filter fun r => [RunStatus.failure, .cancelled].contains r.status
  let going := rs.filter (!·.status.finished)
  let jobs (l : List JobRun) (f : JobRun → String) := ", ".intercalate (l.map f)
  if failed.isEmpty then ""
  else s!"{jobs failed fun r => s!"`{r.job}` {r.status.name}"}" ++
    (if going.isEmpty then "" else s!"; the run is still going, {jobs going fun r => s!"`{r.job}` {r.status.name}"}")

/-- A commit status as a run of its job. The forge names it `<workflow> / <job> (<event>)`, and the
job is the same whatever the event. -/
def Status.jobRun (s : Status) : JobRun :=
  let parts := s.context.splitOn " ("
  let job := if parts.length > 1 && s.context.endsWith ")" then " (".intercalate parts.dropLast else s.context
  { job, at_ := s.updatedAt, status := match s.state with
      | .success | .warning => .success
      | .failure | .error => .failure
      | .pending => .running
      | .other "skipped" => .skipped
      | .other n => .other n }

structure Release where
  tag : String
  draft : Bool
  publishedAt : Option String
  deriving Repr, BEq

structure Tag where
  name : String
  sha : String
  deriving Repr, BEq

structure Milestone where
  title : String
  isOpen : Bool
  openIssues : Nat
  closedIssues : Nat
  deriving Repr, BEq

/-- A commit, and the paths it changed. -/
structure Changed where
  sha : String
  paths : List String
  deriving Repr, BEq

structure Branch where
  sha : String
  timestamp : String
  deriving Repr, BEq

structure RepoInfo where
  name : String
  archived : Bool
  deriving Repr, BEq

inductive MergeResult where
  | merged
  /-- Scheduled to merge once checks succeed. Forgejo acts on a schedule only when a review or a
  status arrives after it, so one made when everything has already passed never fires. -/
  | scheduled
  /-- The forge is still checking that it merges cleanly. -/
  | tryLater
  | refused (message : String)
  deriving Repr, BEq

structure NewIssue where
  title : String
  body : String := ""
  /-- Dropped by the forge unless the account may write to the repository's issues. -/
  labels : List String := []
  assignees : List String := []

structure NewPull where
  head : String
  base : String := "main"
  title : String
  body : String := ""

/-- What a webhook says happened, as far as the kit acts on it. -/
inductive HookEvent where
  /-- A CI run finished: for a pull request's head, or for a push. -/
  | runFinished (pull : Option Nat)
  | pullOpened (n : Nat)
  /-- A pull request's head moved. -/
  | pullPushed (n : Nat)
  | push (ref : String)
  /-- Anything else, by the forge's names for its kind and action. -/
  | other (kind action : String)
  deriving Repr, BEq

structure Hook where
  /-- The organisation or account the repository belongs to. -/
  owner : String
  repo : Repo
  event : HookEvent
  deriving Repr, BEq

structure NewRelease where
  tag : String
  target : String
  name : String
  body : String

/-- A commit of whole files to a branch, made through the API. -/
structure NewCommit where
  branch : String
  /-- Where a new branch starts; `none` to commit to an existing one. -/
  start : Option String := none
  message : String
  files : List (String × String)

structure Forge where
  account : String
  repos : M (List RepoInfo)
  repoExists : Repo → M Bool
  branch : Repo → String → M (Option Branch)
  /-- A file's text at a ref (branch, tag or commit), or `none` if it isn't there. -/
  file : Repo → (path ref : String) → M (Option String)
  issue : Repo → Nat → M (Option Issue)
  issues : Repo → IssueQuery → M (List Issue)
  labels : Repo → M (List String)
  comments : Repo → Nat → M (List Comment)
  timeline : Repo → Nat → M (List Entry)
  pull : Repo → Nat → M (Option Pull)
  pulls : Repo → Which → M (List Pull)
  /-- The messages of a pull request's commits. -/
  pullCommits : Repo → Nat → M (List String)
  pullFiles : Repo → Nat → M (List String)
  reviews : Repo → Nat → M (List Review)
  statuses : Repo → (sha : String) → M (List Status)
  /-- Runs for a commit, newest first. -/
  runs : Repo → (sha : String) → M (List Run)
  /-- Runs not yet finished, newest first. -/
  activeRuns : Repo → M (List Run)
  jobs : Repo → (run : Nat) → M (List Job)
  jobLog : Repo → (job : Nat) → M String
  releases : Repo → M (List Release)
  tags : Repo → M (List Tag)
  /-- The commits `head` has that `base` lacks, or `none` if the forge knows either ref by no commit. -/
  compare : Repo → (base head : String) → M (Option (List Changed))
  milestones : Repo → M (List Milestone)
  createIssue : Repo → NewIssue → M Nat
  setAssignees : Repo → Nat → List String → M Unit
  close : Repo → Nat → M Unit
  /-- Adds a label the repository has, by name. -/
  addLabel : Repo → Nat → String → M Unit
  removeLabel : Repo → Nat → String → M Unit
  comment : Repo → Nat → String → M Unit
  createPull : Repo → NewPull → M Nat
  requestReviewers : Repo → Nat → List String → M Unit
  review : Repo → Nat → Verdict → (body commit : String) → M Unit
  /-- A fast-forward merge that deletes its branch, or with `schedule`, one when checks succeed: main's
  head becomes the commit CI passed, so it needs no second run. -/
  merge : Repo → Nat → (schedule : Bool) → M MergeResult
  /-- A squash merge past `main`'s protection, as a repository admin may, if the head is still
  `head`, deleting its branch. -/
  forceMerge : Repo → Nat → (head : String) → M MergeResult
  cancelMerge : Repo → Nat → M Unit
  /-- Who may merge into a protected `main`: only the accounts named, or with `none`, whoever its
  protection otherwise lets. Nothing for an unprotected `main`. -/
  mergers : Repo → Option (List String) → M Unit
  rerun : Repo → (run : Nat) → M Unit
  /-- The release's web page. -/
  createRelease : Repo → NewRelease → M String
  /-- The new commit's sha. -/
  commit : Repo → NewCommit → M String

namespace Forge

/-- CI re-runs of a commit, counted from the forge: each run's attempts beyond its first. -/
def reruns (f : Forge) (repo : Repo) (sha : String) : M Nat := do
  let mut n := 0
  for r in ← f.runs repo sha do
    let top := (← f.jobs repo r.id).foldl (fun m j => max m j.attempt) 1
    n := n + (top - 1)
  return n

/-- Each job's runs on a commit, from the forge's record of its CI runs, and the runs. A run that
lists no jobs stands for itself, and one skipped whole ran nothing, so it fails. -/
def jobRuns (f : Forge) (repo : Repo) (sha : String) : M (List Run × List JobRun) := do
  let runs ← f.runs repo sha
  let mut out := []
  for r in runs do
    let jobs ← f.jobs repo r.id
    out := out ++ if jobs.isEmpty then
        [{ job := s!"run {r.id}", at_ := r.created, status := if r.status == .skipped then .failure else r.status }]
      else jobs.map fun j => { job := s!"{r.workflow}: {j.name}", at_ := r.created, status := j.status }
  return (runs, out)

/-- The line of a CI job's log that says what failed, if one does: the last that names a failure. -/
def failedLine (log : String) : Option String :=
  let unstamp (l : String) : String :=
    match l.splitOn " " with
    | first :: rest =>
      if first.length ≥ 20 && first.endsWith "Z" && (first.take 4).all Char.isDigit then " ".intercalate rest else l
    | [] => l
  let names (l part : String) : Bool := (l.splitOn part).length > 1
  let found := ((log.splitOn "\n").map fun l => (unstamp l).trimAscii.toString).filter fun l =>
    names l "FAIL" || names l "✘" || l.startsWith "error"
  found.getLast?.map fun l => (l.take 200).toString

/-- What failed in the newest CI run for a commit: each failed job, and the line of its log that
says what failed. -/
def failures (f : Forge) (repo : Repo) (sha : String) : M (List (String × Option String)) := do
  let some run := (← f.runs repo sha).head? | return []
  let jobs := (← f.jobs repo run.id).filter (·.status == .failure)
  jobs.mapM fun j => do return (j.name, failedLine (← f.jobLog repo j.id))

def describeFailures (fs : List (String × Option String)) : String :=
  if fs.isEmpty then "its run" else
    ", ".intercalate (fs.map fun (j, l) => match l with | some l => s!"job {j} (`{l}`)" | none => s!"job {j}")

/-- When CI last finished on a commit, as the forge stamps its statuses. -/
def lastStatus (f : Forge) (repo : Repo) (sha : String) : M (Option String) := do
  return ((← f.statuses repo sha).map (·.updatedAt)).max?

end Forge

end Guild.Forge

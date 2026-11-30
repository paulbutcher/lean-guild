/-
Copyright (c) 2026 Paul Butcher. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.
-/
module

public import Html

/-! The markdown a run's log is written in, as the runner writes it: headings, rules, lists,
paragraphs with `**bold**` and `` `code` ``, fenced blocks, and the `<details>` it folds each tool's
result into. Everything else is text: a log holds whatever the agent read, so no HTML in it is
passed through. -/

@[expose] public section

namespace Guild.Ui.Markdown

open Html

/-- `**bold**` and `` `code` ``; anything else as it is. -/
def inline (s : String) : List (Node .phrasing) :=
  let codeParts := s.splitOn "`"
  -- Odd pieces are inside backticks, unless the last has no closing one.
  let closed := codeParts.length % 2 == 1
  (codeParts.zipIdx.flatMap fun (piece, i) =>
    if i % 2 == 1 && (closed || i + 1 < codeParts.length) then [code [Node.text piece]]
    else
      let prefix_ := if i % 2 == 1 then "`" else ""
      let bold := (prefix_ ++ piece).splitOn "**"
      let shut := bold.length % 2 == 1
      bold.zipIdx.flatMap fun (b, j) =>
        if b.isEmpty then []
        else if j % 2 == 1 && (shut || j + 1 < bold.length) then [strong [Node.text b]]
        else [Node.text (if j % 2 == 1 then "**" ++ b else b)])

/-- A fence's opening: three or more of `~` or `` ` ``, then anything. -/
def fenceOf (line : String) : Option String :=
  let t := line.trimAscii.toString
  let c := t.front
  if c != '~' && c != '`' then none else
  let run := (t.takeWhile (· == c)).toString
  if run.length ≥ 3 then some run else none

def closes (opener line : String) : Bool :=
  let t := line.trimAscii.toString
  !t.isEmpty && t.all (· == opener.front) && t.length ≥ opener.length

/-- What is being gathered: a paragraph's lines, a list's items, or a fenced block's lines. -/
inductive Open
  | none | para (lines : List String) | list (items : List String) | fence (opener : String) (lines : List String)

structure St where
  /-- The open `<details>`, innermost first, each with its summary and what it holds so far, in
  reverse; the last is the page itself. -/
  stack : List (String × List (Node .flow)) := [("", [])]
  cur : Open := .none

def St.emit (st : St) (n : Node .flow) : St :=
  match st.stack with
  | (s, ns) :: rest => { st with stack := (s, n :: ns) :: rest }
  | [] => { st with stack := [("", [n])] }

def St.flush (st : St) : St :=
  let st' := { st with cur := .none }
  match st.cur with
  | .none => st'
  | .para ls => st'.emit (p (inline (" ".intercalate ls)))
  | .list items => st'.emit (ul (items.map fun i => li [p (inline i)]))
  | .fence _ ls => st'.emit (pre [code [Node.text ("\n".intercalate ls)]])

def St.close (st : St) : St :=
  match st.stack with
  | (s, ns) :: parent :: rest =>
    { st with stack := parent :: rest }.emit (details (summary [Node.text s]) ns.reverse)
  | _ => st

def St.line (st : St) (line : String) : St :=
  match st.cur with
  | .fence opener ls => if closes opener line then st.flush else { st with cur := .fence opener (ls ++ [line]) }
  | cur =>
    let t := line.trimAscii.toString
    if let some opener := fenceOf line then { st.flush with cur := .fence opener [] }
    else if t.startsWith "<details><summary>" && t.endsWith "</summary>" then
      let s := ((t.drop 18).dropEnd 10).toString
      let st := st.flush
      { st with stack := (s, []) :: st.stack }
    else if t == "</details>" then st.flush.close
    else if t.isEmpty then st.flush
    else if t == "---" then st.flush.emit hr
    else if t.startsWith "### " then st.flush.emit (h3 (inline (t.drop 4).toString))
    else if t.startsWith "## " then st.flush.emit (h2 (inline (t.drop 3).toString))
    else if t.startsWith "# " then st.flush.emit (h1 (inline (t.drop 2).toString))
    else if t.startsWith "- " then
      match cur with
      | .list items => { st with cur := .list (items ++ [(t.drop 2).toString]) }
      | _ => { st.flush with cur := .list [(t.drop 2).toString] }
    else match cur with
      | .para ls => { st with cur := .para (ls ++ [t]) }
      | _ => { st.flush with cur := .para [t] }

/-- A log as HTML. -/
def render (text : String) : List (Node .flow) :=
  let st := ((text.splitOn "\n").foldl St.line {}).flush
  let rec closeAll : Nat → St → St
    | 0, st => st
    | n + 1, st => closeAll n st.close
  match (closeAll st.stack.length st).stack with
  | (_, ns) :: _ => ns.reverse
  | [] => []

end Guild.Ui.Markdown

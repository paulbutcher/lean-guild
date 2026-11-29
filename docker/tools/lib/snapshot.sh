# Copyright (c) 2026 Paul Butcher. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

# kit snapshot: what a backup must preserve, as one JSON object of key -> value, for
# scripts/backup.sh to record and scripts/restore-test.sh to compare against a restore:
#   repo:<repo>                 true
#   ref:<repo>:heads/<branch>   commit
#   ref:<repo>:tags/<tag>       commit
#   item:<repo>#<n>             {title, state, pr, comments}: issues and pull requests

cmd_snapshot() {
  TOKEN="$(token_of human)"
  local r repos
  repos="$(pages "/orgs/$ORG/repos" | jq -r .name)"
  {
    for r in $repos; do
      jq -nc --arg r "$r" '{("repo:" + $r): true}'
      pages "/repos/$ORG/$r/branches" | jq -c --arg r "$r" '{("ref:" + $r + ":heads/" + .name): .commit.id}'
      pages "/repos/$ORG/$r/tags" | jq -c --arg r "$r" '{("ref:" + $r + ":tags/" + .name): .commit.sha}'
      pages "/repos/$ORG/$r/issues?state=all&type=all" | jq -c --arg r "$r" \
        '{("item:" + $r + "#" + (.number | tostring)): {title, state, pr: (.pull_request != null), comments}}'
    done
  } | jq -s 'add // {}'
}

# kit snapshot-compare BEFORE AFTER RESTORED: whether RESTORED, a snapshot of a restored backup,
# has everything that stood still while the backup was made, between the live snapshots BEFORE
# and AFTER. Prints a summary, then MATCH or each difference.
cmd_snapshot_compare() {
  jq -n -r --slurpfile b "$1" --slurpfile a "$2" --slurpfile x "$3" '
    ($b[0]) as $b | ($a[0]) as $a | ($x[0]) as $x
    | [$b | to_entries[] | select($a[.key] == .value)] as $stable
    | [$stable[] | select($x[.key] != .value) | "\(.key): live \(.value | tojson), restored \($x[.key] | tojson)"] as $bad
    | def n(p): [$stable[] | select(.key | startswith(p))] | length;
      "Compared \(n("repo:")) repositories, \(n("ref:")) refs, \(n("item:")) issues and pull requests with \([$stable[] | select(.key | startswith("item:")) | .value.comments] | add // 0) comments; \(($b | length) - ($stable | length)) item(s) changed while the backup was made and were skipped.",
      (if ($bad | length) == 0 then "MATCH" else ("MISMATCH \($bad | length)", $bad[:20][]) end)'
}

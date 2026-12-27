#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034 # jq programs in single quotes; output globals read by callers.
# fm-watches-lib.sh - read and compare standing watches (data/watches/).
#
# A standing watch is one JSON record that says which later change needs a new
# look. This library is the single owner of the record's format, of finding the
# records of every Firstmate home on this machine, and of comparing them with a
# pull request. bin/fm-watches.sh is the only writer. Sourced, never executed.
# Nothing here prints: every function answers through its exit status and the
# FM_WATCHES_* variables it names.
#
# A record is data/watches/<id>.json: a regular file, not a link, one hard link,
# mode 0600, at most 64 KiB, at most 100 records in a home. Its fields:
#   v         1
#   id        [a-z0-9-], at most 60, equal to the file name; never ends in
#             -hit-<number>, which names follow-up rows
#   title, then, topic (optional)    one line each; what to do on a hit is "then"
#   next_k, next_n                   the next trigger and hit number, so that a
#                                    number is never used twice
#   triggers  {k, kind, text (optional), ...}, where kind is one of
#     paths   repo "github.com/<owner>/<repo>", branch, paths[], seen (the last
#             commit of the branch that was compared)
#     head    pr (a pull request URL)
#     person  only text: a condition that a person has to report
#     hash    files[] of {path, seen}: files of the keeping home's machine. seen is
#             the last SHA-256 (64 lowercase hex digits), "absent", or "not-regular"
#     exists  name, a command name or a path of that machine, and there, a boolean:
#             whether it was there when it was last looked for
#   hits      {n, k, at, row, and optionally pr, head, commit, text, files[],
#             states[], more, closed {verdict, by, at, text}}; open while it has no
#             closed. row is null or watch-<id>-hit-<number>, the watch's own id.
#             states says for each of files[] of a hash or exists trigger: changed,
#             gone, not-regular or appeared
#   clears    {pr, head, k[], verdict, by, at, text}: this pull request was read
#             at exactly this head, for these triggers
# Text is one line of at most 200 characters without control, format or line
# separator characters. A pr holds one URL and no whitespace. Commits are 40
# lowercase hex digits. Anything else, an unknown field included, makes the record
# not valid.
#
# A watched path is plain text, never a pattern: an exact path; a folder, ending
# in "/", which also matches an entry with the folder's own name (a submodule or
# a link in its place); or one "*" that stands for any text, "/" included.
#
# A path of a hash or exists trigger is absolute, has no empty, "." or ".." part
# and no "/" at its end; a command name has no "/". A record watches at most 100
# files, each once. This library checks the form of these paths and never opens or
# looks up one: only bin/fm-watches.sh does, in the home that keeps the record.
# So a merge and every other home read such a record without touching a file it
# names. By itself it matches no pull request; a hit of it that names one does.
#
# Code from before these two kinds takes a record that has one for not valid, and
# then refuses every merge. Record one only after every home on this machine runs
# a version that knows them.
#
# Only github.com is accepted so far. A host declared in one home's
# config/github-hosts would make a record valid there and not valid in the next.
#
# No value of a record is run or used as a pattern, and none is opened as a path
# but the files of a hash trigger, as said above. Repo and
# branch are the only ones that reach a forge address, and their form is checked
# first (no "..", "?", "#", "%" or leading "-"). Every forge call is a GET.

_FM_WATCHES_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-pr-lib.sh
. "$_FM_WATCHES_LIB_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$_FM_WATCHES_LIB_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$_FM_WATCHES_LIB_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$_FM_WATCHES_LIB_DIR/fm-secondmate-registry-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
. "$_FM_WATCHES_LIB_DIR/fm-parent-channel-lib.sh"

FM_WATCHES_MAX_BYTES=65536
FM_WATCHES_MAX_RECORDS=100
FM_WATCHES_MAX_PATHS=500
FM_WATCHES_MAX_FILES=100

FM_WATCHES_ERROR=
FM_WATCHES_RECORD=
FM_WATCHES_RECORDS=
FM_WATCHES_IDS=()
FM_WATCHES_SKIPPED=()
FM_WATCHES_TOP=
FM_WATCHES_RESULT=
FM_WATCHES_MATCHES='[]'
FM_WATCHES_COVERING=0
FM_WATCHES_PR_STATE=
FM_WATCHES_PR_HEAD=
FM_WATCHES_PR_BASE=
FM_WATCHES_PR_COUNT=

# Shared jq definitions. `quoted` writes outside text as an ASCII JSON string of
# at most 200 characters, so that a file name cannot reach the terminal raw:
# plain JSON text keeps characters that turn or break the line.
FM_WATCHES_JQ='
  def sha: type == "string" and test("\\A[0-9a-f]{40}\\z");
  def line: type == "string" and length > 0 and length <= 200
    and (test("[\\p{C}\\p{Zl}\\p{Zp}]") | not);
  def count: type == "number" and . == floor and . >= 1 and . <= 1000000;
  def only($known): type == "object" and ((keys - $known) == []);
  def open_hit: .closed == null;
  def same($url): (. // "" | ascii_downcase) == ($url | ascii_downcase);
  def cleared($pr; $head; $k):
    any(.clears[]; (.pr | same($pr)) and .head == $head and any(.k[]; . == $k));
  def hex4: . as $n | [4096, 256, 16, 1] | map(($n / . | floor) % 16)
    | map("0123456789abcdef"[. : . + 1]) | add;
  def ascii: @json | explode | map(
      if . < 127 then [.] | implode
      elif . < 65536 then "\\u" + hex4
      else . - 65536 | "\\u" + (55296 + (. / 1024 | floor) | hex4) + "\\u" + (56320 + . % 1024 | hex4) end)
    | join("");
  def quoted: .[:200] | ascii;
  def local_path: line and startswith("/") and (contains("\ufffd") | not)
    and all(split("/")[1:][]; . != "" and . != "." and . != "..");
'

# Three lines for one whole document: the reason it is not valid, or nothing; the
# URLs in it, which are left to the caller because fm_pr_url_parse owns their
# form; and the record itself.
_FM_WATCHES_VALID_JQ="$FM_WATCHES_JQ"'
  def numbered($field; $next): map(.[$field]) as $n
    | all($n[]; count and . < $next) and ($n | unique | length) == ($n | length);
  def repo: type == "string" and test("\\A[a-z0-9.-]+/[A-Za-z0-9-]+/[A-Za-z0-9._-]+\\z");
  def branch: line and test("\\A[A-Za-z0-9_][A-Za-z0-9._/-]*\\z")
    and (test("\\.\\.|//|/\\.|/\\z") | not);
  def url: line and (test("[\\s\\p{Z}]") | not);
  def own_row: "watch-\($id)-hit-" as $start | type == "string" and startswith($start)
    and (.[($start | length):] | test("\\A[1-9][0-9]{0,6}\\z"));
  def watched: line and (split("/") as $parts
    | ($parts[-1] == "") as $folder
    | (if $folder then $parts[:-1] else $parts end) as $names
    | ([scan("[*]")] | length) as $stars
    | ($names | length) > 0 and all($names[]; . != "" and . != "." and . != "..")
      and ($stars == 0 or ($stars == 1 and ($folder | not))));
  def trigger: (.text == null or (.text | line)) and
    if .kind == "paths" then
      only(["k", "kind", "text", "repo", "branch", "paths", "seen"])
      and (.repo | repo) and (.branch | branch) and (.seen | sha)
      and (.paths | type == "array" and length > 0 and all(.[]; watched))
    elif .kind == "head" then only(["k", "kind", "text", "pr"]) and (.pr | url)
    elif .kind == "person" then only(["k", "kind", "text"]) and (.text | line)
    elif .kind == "hash" then
      only(["k", "kind", "text", "files"]) and (.files | type == "array" and length > 0 and all(.[];
        only(["path", "seen"]) and (.path | local_path)
        and (.seen | type == "string" and test("\\A([0-9a-f]{64}|absent|not-regular)\\z"))))
    elif .kind == "exists" then
      only(["k", "kind", "text", "name", "there"]) and (.there | type == "boolean")
      and (.name | local_path or (line and . != "." and . != ".." and (test("[/\ufffd]") | not)))
    else false end;
  def judged: (.verdict == "read" or .verdict == "not-applicable")
    and (.by | line) and (.at | line) and (.text | line);
  def hit:
    only(["n", "k", "at", "row", "pr", "head", "commit", "text", "files", "states", "more", "closed"])
    and (.k | count) and (.at | line)
    and (.row == null or (.row | own_row)) and (.pr == null or (.pr | url))
    and (.head == null or (.head | sha)) and (.commit == null or (.commit | sha))
    and (.text == null or (.text | line)) and (.more == null or (.more | type) == "number")
    and (.files == null or (.files | type == "array" and all(.[]; type == "string" and length <= 200)))
    and (.states == null or ((.states | type == "array" and all(.[]; IN("changed", "gone", "not-regular", "appeared")))
      and (.states | length) == (.files | length)))
    and (.closed == null
      or (.closed | only(["verdict", "by", "at", "text"]) and judged));
  def clear: only(["pr", "head", "k", "verdict", "by", "at", "text"])
    and (.pr | url) and (.head | sha) and (.k | type == "array" and length > 0 and all(.[]; count))
    and judged;
  def reason: if type == "object" and (.v | type) == "number" and .v > 1 then "written by a newer version"
  elif only(["v", "id", "title", "then", "topic", "next_k", "next_n", "triggers", "hits", "clears"])
    and .v == 1 and .id == $id
    and (.title | line) and (.then | line)
    and (.topic == null or (.topic | type == "string" and test("\\A[A-Za-z0-9._-]{1,128}\\z")))
    and (.next_k | count) and (.next_n | count)
    and (.triggers | type == "array" and length > 0 and all(.[]; type == "object" and trigger))
    and (.hits | type == "array" and all(.[]; type == "object" and hit))
    and (.clears | type == "array" and all(.[]; type == "object" and clear))
    and (.next_k as $k | .triggers | numbered("k"; $k))
    and (.next_n as $n | .hits | numbered("n"; $n))
  then [.triggers[] | select(.kind == "hash") | .files[].path]
    | if length > $max_files then "more than \($max_files) watched files"
      elif (unique | length) < length then "a file is watched twice" else "" end
  else "unknown field value" end;
  if length != 1 then empty else .[0]
    | reason as $reason
    | $reason,
      (if $reason != "" then "" else [(.triggers[] | .pr // empty, (.repo // empty | "https://\(.)/pull/1")),
        (.hits[], .clears[] | .pr // empty)] | unique | join(" ") end),
      tojson end
'

fm_watches_id_valid() {  # <id>
  local LC_ALL=C
  [[ "${1-}" =~ ^[a-z0-9][a-z0-9-]{0,59}$ ]] && [[ ! "$1" =~ -hit-[0-9]+$ ]]
}

# 0 when <url> is a pull request on github.com. Runs in a subshell, so the
# caller's own FM_PR_* identity stays as it was.
fm_watches_url_valid() (  # <url>
  fm_pr_url_parse "$1" && [ "$FM_PR_PROVIDER" = github ] && [ "$FM_PR_HOST" = github.com ]
)

# Read and check one record. Sets FM_WATCHES_RECORD to it as one line of JSON,
# or returns 1 with the reason in FM_WATCHES_ERROR.
fm_watches_record_read() {  # <file> <id>
  local file=$1 id=$2 answer='' reason='' urls='' url device
  FM_WATCHES_RECORD=
  FM_WATCHES_ERROR="unknown field value"
  fm_watches_id_valid "$id" || return 1
  FM_WATCHES_ERROR="not a private file"
  device=$(fm_pr_file_device "$(dirname "$file")") || return 1
  fm_pr_private_file_valid "$file" 600 "$device" || return 1
  FM_WATCHES_ERROR="too large"
  [ "$(wc -c < "$file")" -le "$FM_WATCHES_MAX_BYTES" ] || return 1
  FM_WATCHES_ERROR="not valid JSON"
  answer=$(jq -rs --arg id "$id" --argjson max_files "$FM_WATCHES_MAX_FILES" "$_FM_WATCHES_VALID_JQ" \
    "$file" 2>/dev/null) && [ -n "$answer" ] || return 1
  {
    IFS= read -r reason
    IFS= read -r urls
    IFS= read -r FM_WATCHES_RECORD
  } <<< "$answer"
  for url in $urls; do
    fm_watches_url_valid "$url" || reason="unknown field value"
  done
  FM_WATCHES_ERROR=$reason
  [ -z "$reason" ] || {
    FM_WATCHES_RECORD=
    return 1
  }
}

# Text from outside as an ASCII JSON string, for a message. A path of this
# machine is given a larger limit than the 200 characters for other text.
fm_watches_quote() {  # <text> [<max-characters>]
  jq -rn --arg text "$1" --argjson max "${2:-200}" "$FM_WATCHES_JQ"' $text[:$max] | ascii'
}

# List the record ids of one home into FM_WATCHES_IDS; none is a valid answer.
# Returns 1 with FM_WATCHES_ERROR when the folder cannot be listed in full.
fm_watches_ids() {  # <data-dir>
  local dir="$1/watches" file
  FM_WATCHES_IDS=()
  FM_WATCHES_ERROR="the folder $(fm_watches_quote "$dir" 4096) cannot be read"
  [ -d "$1" ] && [ -r "$1" ] && [ -x "$1" ] || return 1
  if [ -e "$dir" ] || [ -L "$dir" ]; then
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ -r "$dir" ] && [ -x "$dir" ] || return 1
  fi
  for file in "$dir"/*.json; do
    [ -e "$file" ] || [ -L "$file" ] || continue
    file=${file##*/}
    FM_WATCHES_IDS+=("${file%.json}")
  done
  FM_WATCHES_ERROR="there are more than $FM_WATCHES_MAX_RECORDS records in $(fm_watches_quote "$dir" 4096)"
  [ "${#FM_WATCHES_IDS[@]}" -le "$FM_WATCHES_MAX_RECORDS" ] || return 1
  FM_WATCHES_ERROR=
}

# Append every record of one home to FM_WATCHES_RECORDS, one JSON line each:
#   {"home": "main" or the secondmate id, "dir": <home>, "record": {...}}
_fm_watches_add_home() {  # <home> <data-dir>
  local home=$1 data=$2 label rc=0 id start file
  label=$(fm_parent_channel_home_id "$home") || rc=$?
  case "$rc" in
    0) ;;
    1) label=main ;;
    *) FM_WATCHES_ERROR="the home marker of $(fm_watches_quote "$home" 4096) cannot be read"; return 1 ;;
  esac
  fm_watches_ids "$data" || return 1
  start=$(jq -cn --arg home "$label" --arg dir "$home" '{home: $home, dir: $dir}') || return 1
  for id in ${FM_WATCHES_IDS[@]+"${FM_WATCHES_IDS[@]}"}; do
    file="$data/watches/$id.json"
    fm_watches_record_read "$file" "$id" || {
      FM_WATCHES_ERROR="watch record $(fm_watches_quote "$file" 4096) cannot be used: $FM_WATCHES_ERROR"
      FM_WATCHES_ERROR+="; its home can check it with: bin/fm-watches.sh list"
      return 1
    }
    FM_WATCHES_RECORDS+="${start%\}},\"record\":$FM_WATCHES_RECORD}"$'\n'
  done
}

# 0 when the records together stay within the watched-path limit for each repo.
fm_watches_within_limits() {  # <record-lines>
  local over
  FM_WATCHES_ERROR="the watched paths could not be counted"
  over=$(printf '%s' "$1" | jq -rs --argjson max "$FM_WATCHES_MAX_PATHS" '
    [.[].record.triggers[] | select(.kind == "paths") | {repo: (.repo | ascii_downcase), n: (.paths | length)}]
    | group_by(.repo) | map(select((map(.n) | add) > $max) | .[0].repo) | .[0] // empty') || return 1
  FM_WATCHES_ERROR="the homes of this machine have more than $FM_WATCHES_MAX_PATHS watched paths in $over"
  [ -z "$over" ] || return 1
  FM_WATCHES_ERROR=
}

# Read the records of every home on this machine into FM_WATCHES_RECORDS (lines
# as above; empty when there are none), this home's own ones always and first:
# the walk names a home its parent does not list only as a state directory.
# FM_WATCHES_SKIPPED names what cannot be seen from here: remote homes, and a
# parent on another machine. Returns 1 with FM_WATCHES_ERROR when a home, a
# folder or a record cannot be read, or the way to the top home is lost, since
# what cannot be read may be about anything.
fm_watches_read_all() {
  local own="${FM_DATA_OVERRIDE:-$FM_HOME/data}" state home
  FM_WATCHES_RECORDS=
  fm_watches_top_home || {
    FM_WATCHES_ERROR="the watches of this machine cannot be listed: $FM_WATCHES_ERROR"
    return 1
  }
  fm_watches_skipped || return 1
  _fm_watches_add_home "$FM_HOME" "$own" || return 1
  for state in "${FM_LOCAL_FIRSTMATE_STATES[@]:1}"; do
    home=${state%/state}
    [ "$home/data" -ef "$own" ] || _fm_watches_add_home "$home" "$home/data" || return 1
  done
  fm_watches_within_limits "$FM_WATCHES_RECORDS"
}

# Walk the homes of this machine: FM_LOCAL_FIRSTMATE_STATES and FM_WATCHES_SKIPPED.
fm_watches_skipped() {
  local root
  FM_WATCHES_SKIPPED=()
  if ! fm_local_firstmate_state_dirs "$FM_HOME/state"; then
    FM_WATCHES_ERROR="the watches of this machine cannot be listed: $FM_LOCAL_FIRSTMATE_ERROR"
    return 1
  fi
  FM_WATCHES_SKIPPED=(${FM_LOCAL_FIRSTMATE_SKIPPED[@]+"${FM_LOCAL_FIRSTMATE_SKIPPED[@]}"})
  root=$(fm_firstmate_root_home "$FM_HOME") || return 1
  [ ! -e "$root/.fm-secondmate-parent" ] || FM_WATCHES_SKIPPED+=("the parent home on another machine")
}

# Set FM_WATCHES_TOP to the top home of this machine: this home, or the last one
# above it here. A home whose parent is on another machine is one. A secondmate
# home without its parent file is none, whether it is this home or one above it:
# the homes above it are there, and cannot be found. Returns 1 with FM_WATCHES_ERROR.
fm_watches_top_home() {
  local root
  FM_WATCHES_TOP=
  FM_WATCHES_ERROR="cannot resolve the root Firstmate home"
  root=$(fm_firstmate_root_home "$FM_HOME") || return 1
  if { [ -e "$root/.fm-secondmate-home" ] || [ -L "$root/.fm-secondmate-home" ]; } \
    && [ ! -e "$root/.fm-secondmate-parent" ]; then
    FM_WATCHES_ERROR="the secondmate home $(fm_watches_quote "$root" 4096) lost its parent file"
    FM_WATCHES_ERROR+=" .fm-secondmate-parent; its parent home writes that file back by seeding the home"
    FM_WATCHES_ERROR+=" again (bin/fm-home-seed.sh, or bin/fm-remote-home-seed.sh for a home on another machine)"
    return 1
  fi
  FM_WATCHES_TOP=$root
  FM_WATCHES_ERROR=
}

# 0 when the other homes of this machine read this home's records: it is the top
# home, or the registry chain below the top home lists it.
fm_watches_home_listed() {
  local root state
  fm_watches_top_home || {
    FM_WATCHES_ERROR+="; until then no other home would read these watches"
    return 1
  }
  root=$FM_WATCHES_TOP
  [ ! "$root" -ef "$FM_HOME" ] || return 0
  FM_WATCHES_ERROR="the homes of this machine cannot be listed"
  fm_local_firstmate_state_dirs "$root/state" || {
    FM_WATCHES_ERROR="$FM_WATCHES_ERROR: $FM_LOCAL_FIRSTMATE_ERROR"
    return 1
  }
  for state in "${FM_LOCAL_FIRSTMATE_STATES[@]}"; do
    [ ! "${state%/state}" -ef "$FM_HOME" ] || return 0
  done
  FM_WATCHES_ERROR="this home is not in its parent's registry, so no other home would read its watches"
  return 1
}

# Compare record lines with one pull request or commit. <files> is a JSON file
# with [{filename, previous_filename}], or empty when the list was not read;
# <pr-url> and <head> may be empty. Sets FM_WATCHES_RESULT:
#   no-record     nothing is recorded about this repo and branch or this PR
#   files-needed  a paths trigger covers the branch, and <files> was not given
#   no-match      the change touches nothing that is watched
#   match         FM_WATCHES_MATCHES lists [{home, dir, id, k, kind, files[],
#                 cleared, last}]; cleared is true when that trigger is cleared at
#                 <head>, and last is the head of its last clear for this PR, or null
#   unreadable    the comparison failed, with FM_WATCHES_ERROR
# Returns 1 only for unreadable. A person, hash or exists trigger matches a PR its
# hits name.
# FM_WATCHES_COVERING is the number of watches with a paths trigger on the branch.
fm_watches_match() {  # <record-lines> <repo> <branch> <pr-url> <head> <files>
  local records=$1 repo=$2 branch=$3 pr=$4 head=$5 files=${6:-} answer
  FM_WATCHES_RESULT=unreadable
  FM_WATCHES_MATCHES='[]'
  FM_WATCHES_COVERING=0
  FM_WATCHES_ERROR="the watched paths could not be compared"
  answer=$(printf '%s' "$records" | jq -cs --arg repo "$repo" --arg branch "$branch" --arg pr "$pr" \
    --arg head "$head" --argjson listed "$([ -n "$files" ] && echo true || echo false)" \
    --slurpfile files "${files:-/dev/null}" "$FM_WATCHES_JQ"'
      def covers($p): . as $name
        | if $p | endswith("/") then ($name | startswith($p)) or $name == $p[:-1]
          elif $p | contains("*") then ($p | split("*")) as [$before, $after]
            | ($name | startswith($before)) and ($name | endswith($after))
              and ($name | length) >= ($p | length) - 1
          else $name == $p end;
      ($files[0] // [] | map(.filename, .previous_filename // empty) | unique) as $names
      | [ .[] | . as $home | .record as $r | $r.triggers[] | . as $t
          | if .kind == "paths" then
              select((.repo | same($repo)) and .branch == $branch)
              | {files: [$names[] | . as $name | select(any($t.paths[]; . as $p | $name | covers($p)))], covers: true}
            elif .kind == "head" then select($pr != "" and (.pr | same($pr))) | {files: [], covers: false}
            else select($pr != "" and any($r.hits[]; .k == $t.k and (.pr | same($pr))))
              | {files: [], covers: false} end
          | . + {home: $home.home, dir: $home.dir, id: $r.id, k: $t.k, kind: $t.kind,
                 cleared: ($r | cleared($pr; $head; $t.k)),
                 last: ([$r.clears[] | select((.pr | same($pr)) and any(.k[]; . == $t.k)) | .head]
                        | last)} ] as $about
      | [ $about[] | select((.covers | not) or (.files | length) > 0) | del(.covers) ] as $matches
      | {result: (if $about == [] then "no-record"
                  elif ($listed | not) and any($about[]; .covers) then "files-needed"
                  elif $matches == [] then "no-match" else "match" end),
         covering: ([$about[] | select(.covers) | [.dir, .id]] | unique | length),
         matches: $matches}' 2>/dev/null) || return 1
  FM_WATCHES_MATCHES=$(jq -c .matches <<< "$answer") || return 1
  FM_WATCHES_COVERING=$(jq -r .covering <<< "$answer") || return 1
  FM_WATCHES_RESULT=$(jq -r .result <<< "$answer") || return 1
  FM_WATCHES_ERROR=
}

# One bounded GET on github.com, ending by FM_WATCHES_DEADLINE (epoch seconds)
# and within 10 seconds. Prints the answer through <jq filter>, one per page.
# Returns 44 when GitHub itself answered 404, and another status for every other
# failure: no answer, a refused login, a server error, or the time being up.
fm_watches_get() {  # <api-path> <jq-filter> [--paginate]
  local left says rc=0
  left=$((FM_WATCHES_DEADLINE - $(date +%s)))
  [ "$left" -gt 0 ] || return 124
  [ "$left" -le 10 ] || left=10
  { says=$(fm_run_timed "$left" env GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 \
    gh api --method GET --hostname github.com "$1" --jq "$2" ${3:+"$3"} < /dev/null 2>&1 >&3) || rc=$?; } 3>&1
  [ "$rc" -ne 1 ] || [[ "$says"$'\n' != *"(HTTP 404)"$'\n'* ]] || rc=44
  return "$rc"
}

# Read one pull request into FM_WATCHES_PR_STATE (open, closed or merged),
# FM_WATCHES_PR_HEAD, FM_WATCHES_PR_BASE and FM_WATCHES_PR_COUNT. Returns 1 when it
# could not be read; the state is then "gone" if GitHub answered 404, else empty.
fm_watches_pr_read() {  # <repo> <number>
  local fields rc=0
  FM_WATCHES_PR_STATE=
  FM_WATCHES_ERROR="pull request https://$1/pull/$2 could not be read"
  fields=$(fm_watches_get "repos/${1#*/}/pulls/$2" \
    '[(if .merged then "merged" else .state end), .head.sha, .base.ref, .changed_files] | @tsv') || rc=$?
  [ "$rc" -ne 44 ] || FM_WATCHES_PR_STATE=gone
  [ "$rc" -eq 0 ] || return 1
  IFS=$'\t' read -r FM_WATCHES_PR_STATE FM_WATCHES_PR_HEAD FM_WATCHES_PR_BASE FM_WATCHES_PR_COUNT <<< "$fields"
  [ -n "${FM_WATCHES_PR_COUNT:-}" ] || return 1
  FM_WATCHES_ERROR=
}

# Write a pull request's whole list of changed files to <out>, or return 1. The
# list counts only when the PR, read after it, has as many changed files, and
# still has <head> and <base>.
fm_watches_pr_files() {  # <repo> <number> <head> <base> <out>
  local short="the changed files of https://$1/pull/$2 could not be read in full" got
  FM_WATCHES_ERROR=$short
  fm_watches_get "repos/${1#*/}/pulls/$2/files?per_page=100" \
    '[.[] | {filename, previous_filename}]' --paginate > "$5.pages" || return 1
  jq -cs 'add // []' "$5.pages" > "$5" 2>/dev/null || return 1
  fm_watches_pr_read "$1" "$2" || return 1
  FM_WATCHES_ERROR=$short
  [ "$FM_WATCHES_PR_HEAD" = "$3" ] && [ "$FM_WATCHES_PR_BASE" = "$4" ] || return 1
  got=$(jq length "$5")
  FM_WATCHES_ERROR="$short ($got of $FM_WATCHES_PR_COUNT)"
  [ "$got" = "$FM_WATCHES_PR_COUNT" ] || return 1
  FM_WATCHES_ERROR=
}

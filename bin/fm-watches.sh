#!/usr/bin/env bash
# shellcheck disable=SC2016 # Single quotes hold jq programs, whose $names are not shell.
# fm-watches.sh - keep this home's standing watches: records of a condition that,
# once met, means something must be looked at again.
#
# Usage:
#   fm-watches.sh add <id> --title <line> --then <line> --review <YYYY-MM-DD>
#       [--topic <topic-id>] <trigger>...
#   fm-watches.sh edit <id> [--then <line>] [--review <YYYY-MM-DD>] [--drop <k>]...
#       [<trigger>...]
#   fm-watches.sh hit <id> --trigger <k> --text <line> [--pr <url>]
#   fm-watches.sh clear <id> <pr-url> --head <sha> <verdict>
#   fm-watches.sh clear <id> --commit <sha> <verdict>
#   fm-watches.sh clear <id> --hit <n> <verdict>
#   fm-watches.sh list [<id>]
#   fm-watches.sh retire <id>
#   fm-watches.sh check | arm | disarm
#
#   <trigger> is one of
#     --paths github.com/<owner>/<repo> <branch> --path <path>... [--seen <sha>]
#     --head-of <pr-url>
#     --person <line>
#     --hash <sha256sum-file>
#     --exists <command or absolute path>
#   each optionally followed by --note <line>; --path, --seen and --note belong
#   to the trigger before them.
#   <verdict> is --read or --not-applicable, with --text <line>.
#
# What this does not do: it stops only a merge through bin/fm-pr-merge.sh, whose
# header owns that refusal; nothing here stops a program that means to get past
# it, since every home runs as the same user; and the watches of a home on
# another machine are not seen here. The record's format and limits, and the
# three forms of a watched path, are in bin/fm-watches-lib.sh.
#
# add writes data/watches/<id>.json and one backlog row, watch-<id>, held parked
# until the review date and tagged to the topic. --seen is the last commit that
# was read; without it, that is the branch's tip now. An id is never used twice.
# edit adds and drops triggers; there is no change in place, so a changed trigger
# has a new number and an old clear does not cover it. --review sets the row's
# new date, and writes the row again when it is missing.
#
# --hash watches files of this machine: <sha256sum-file> is what sha256sum prints
# for them, with absolute paths, at most 100 files in one record. It is read once
# and copied into the record. Its values are the ones that were read and approved,
# so a file that differs already is a hit at the first check. A file has at most
# 4 MiB; for one that is not there yet, use --exists.
# --exists waits until a command, by its name, or anything at a path is there. For
# a command the PATH of the check counts, which is the watcher's, and not that of
# the session that runs add; give a path where the two may differ.
# add and edit refuse a file that is over the limit or cannot be read, and a command
# or path that is there already. Nothing that a record names is ever run.
# Record a --hash or --exists watch only after every home on this machine runs a
# version that knows them: older code refuses every merge once it meets one.
#
# add and edit refuse a record that a reader would refuse, and add and arm refuse
# in a home the registry of its parent does not list, because no other home
# would ever read its records.
#
# hit records that a person trigger is met; --pr names the pull request it is
# about. For a hash or exists trigger, whose other hits the check records, it takes
# only a hit that names a pull request. Open hits share one backlog row,
# watch-<id>-hit-<n>, held parked with no date, so bin/fm-wait-relay.sh raises it
# until every hit is cleared.
#
# clear, edit, retire and disarm run only in the session that holds this home's session
# lock; the supervision branch may run them while the captain is away.
# clear <pr-url> reads the pull request itself: <sha> must be its current head,
# or its final head once merged, its list of changed files must be complete, and
# a trigger must match. It then covers exactly that head and the triggers that
# matched. --commit clears a landed commit that belongs to no pull request.
# --hit closes one hit and clears no head; for a pull request it is accepted only
# when that was closed unmerged, no longer matches, or is answered with 404 by
# GitHub, which is safe because a later landing is still compared.
# retire refuses while a hit is open, closes the row, and moves the record to
# data/watches/archive/.
#
# check is what the watcher runs every few minutes, once `arm` has registered
# state/watches.check.sh; `disarm` removes it. Per watched branch it walks the
# new commits from `seen`, first parents only, at most 5 for each trigger in one
# run, and saves `seen` after each. A commit that touches no watched path is
# passed. One that does is passed only when it is the merge commit of a merged
# pull request into that branch whose final head was cleared; every other one is
# written down as an open hit in the same step that moves `seen`. A merge commit
# made by hand can hold changes that its pull request does not, and is passed like
# any other when that pull request was cleared. A commit whose list of files is not
# complete is always a hit. It also compares open pull requests into the branch,
# once for each head, and the pull request of each head-of trigger. While 20 hits
# of open pull requests of one watch are uncleared, later ones wait, so that a
# visitor cannot fill the record; a commit that lands needs no such place.
# It reads the files of each hash trigger, in this home only, and compares them
# with the stored values: a file that changed, is gone, or is no regular file any
# more (a link, a folder, a pipe) is a hit, and so is a command or path of an exists
# trigger that appeared. The hit and what was seen are written in one step, so the
# same change is told once and a later one is a new hit. A hit names files and never
# shows content. A file without permission, over the limit, or not read within the 5
# seconds that all files of a run have is no hit: it is told, and its stored value
# stays. Only the last part of a path may not be a link; folders above it are
# followed. A command that goes away is no hit, and is one again when it comes back.
# It prints on standard output, at once, one line for each new hit row and for
# anything it could not write. What it could not read or compare, work left for the
# next run, pull requests that wait and a record that is full, it tells at most once
# an hour for the same watch, trigger and kind of failure, whichever commit or pull
# request it was (state/.watches-told; a note that cannot be used silences nothing).
# When its own time ran out, what it could not read is work left, not a failure. So
# silence means that it looked and there is nothing new, or that it said within the
# last hour that it could not look.
# Each run starts after the last watch that the run before finished in its time
# (state/.watches-last), so a slow one does not keep the others from their turn.
#
# A record is written to a temporary file and renamed, under one lock for all
# homes of this machine (state/.watches.lock in the top home). The newest 40
# clears and 10 closed hits are kept, and every closed hit of a person, hash or
# exists trigger that names a pull request, since that is what the trigger matches.
# In a home whose backlog is kept by hand (config/backlog-backend=manual) no row
# is written; the command prints the row to write or close.
#
# Exit status: 0 done, 1 refused or failed, 2 usage, 6 refused for the
# supervision branch. check says what failed on standard output, not here.
#
# No -e: an early silent exit of check would read as "nothing to do".
set -u
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
FM_HOME=$(CDPATH='' cd -- "$FM_HOME" 2>/dev/null && pwd -P) || {
  printf 'fm-watches: the home directory is unavailable\n'
  exit 1
}
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
WATCHES="$DATA/watches"
COMPARED="$STATE/.watches-compared"
TOLD="$STATE/.watches-told"
LAST="$STATE/.watches-last"
COMMAND=${1:-}

# shellcheck source=bin/fm-watches-lib.sh
. "$SCRIPT_DIR/fm-watches-lib.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"
# shellcheck source=bin/fm-lease-lib.sh
. "$SCRIPT_DIR/fm-lease-lib.sh"

usage() {
  awk 'NR <= 2 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
}

bad_usage() {
  printf 'fm-watches: %s; see fm-watches.sh --help\n' "$1" >&2
  exit 2
}

fail() {
  printf 'fm-watches: %s\n' "$1" >&2
  exit 1
}

# --- one record at a time ---------------------------------------------------

LOCK=
WORK=
FINISHED=0
# shellcheck disable=SC2329 # Invoked by the EXIT trap.
cleanup() {
  unlock
  [ -z "$WORK" ] || { rm -f -- "$WORK"/*; rmdir -- "$WORK"; }
  [ "$COMMAND" != check ] || [ "$FINISHED" = 1 ] || say "the check ended early; it looks again in the next run"
}

lock() {
  local root
  [ -z "$LOCK" ] || return 0
  FM_WATCHES_ERROR="another command is writing a watch; run this again"
  root=$(fm_firstmate_root_home "$FM_HOME") || return 1
  fm_lock_acquire_wait_max "$root/state/.watches.lock" 5 || return 1
  LOCK="$root/state/.watches.lock"
}

unlock() {
  [ -z "$LOCK" ] || fm_lock_release "$LOCK"
  LOCK=
}

# Check a record with the reader's own rules, then put it in place.
save() {  # <id> <json>
  local tmp
  FM_WATCHES_ERROR="the record could not be written"
  mkdir -p "$WATCHES" || return 1
  tmp=$(umask 077; mktemp "$WATCHES/.$1.XXXXXX") || return 1
  if printf '%s\n' "$2" > "$tmp" && chmod 0600 "$tmp" && fm_watches_record_read "$tmp" "$1" \
    && mv -f -- "$tmp" "$WATCHES/$1.json"; then
    return 0
  fi
  rm -f -- "$tmp"
  return 1
}

ID_FORM="a watch id is [a-z0-9-], at most 60 characters, and does not end in -hit-<number>"
record_exists() { [ -e "$WATCHES/$1.json" ] || [ -L "$WATCHES/$1.json" ]; }

# Read one record into REC, or stop with the reason.
REC=
load() {  # <id>
  fm_watches_id_valid "$1" || fail "$ID_FORM"
  record_exists "$1" || fail "there is no watch $1 in this home"
  fm_watches_record_read "$WATCHES/$1.json" "$1" || fail "watch $1 cannot be used: $FM_WATCHES_ERROR"
  REC=$FM_WATCHES_RECORD
}

# Apply a jq filter to the record as it is on disk now, under the lock.
change() {  # <id> <jq-filter> [jq-args...]
  local id=$1 filter=$2 next
  shift 2
  lock || return 1
  fm_watches_record_read "$WATCHES/$id.json" "$id" || { unlock; return 1; }
  next=$(jq -c "$@" "$FM_WATCHES_JQ $filter"'
    | [.triggers[] | select(.kind | IN("paths", "head") | not) | .k] as $by_hit
    | .clears |= .[-40:]
    | ([.hits[] | select(open_hit or (.pr != null and (.k as $k | any($by_hit[]; . == $k)))) | .n]
       + ([.hits[] | select(open_hit | not) | .n] | .[-10:])) as $kept
    | .hits |= map(select(.n as $n | any($kept[]; . == $n)))' <<< "$FM_WATCHES_RECORD") \
    || { FM_WATCHES_ERROR="the record could not be changed"; unlock; return 1; }
  [ "$next" = "$FM_WATCHES_RECORD" ] || save "$id" "$next" || { unlock; return 1; }
  unlock
  REC=$FM_WATCHES_RECORD
}

query() {  # <jq-filter> [jq-args...]: one raw answer from REC
  local filter=$1
  shift
  jq -r "$@" "$FM_WATCHES_JQ $filter" <<< "$REC"
}

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }

home_name() {
  fm_parent_channel_home_id "$FM_HOME" || printf 'main\n'
}

# --- the backlog rows -------------------------------------------------------

backlog_by_hand() { fm_backlog_backend_manual "$CONFIG"; }

axi() {
  local left=20
  [ "$COMMAND" != check ] || left=$((CHECK_END - $(date +%s)))
  [ "$left" -gt 0 ] || return 124
  AXI_OUT=$(fm_run_timed "$left" env FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" FM_DATA_OVERRIDE="$DATA" \
    "$SCRIPT_DIR/fm-tasks-axi.sh" "$@" < /dev/null 2>&1)
}

put_row() {  # <row> <title> <body> <reason> [<until>]
  if backlog_by_hand; then
    printf 'this backlog is kept by hand: add the row %s, held parked%s: %s\n' "$1" "${5:+ until $5}" "$4"
    return 0
  fi
  axi add "$1" "$2" --kind watch --body "$3" \
    && axi hold "$1" --kind parked --reason "$4" ${5:+--until "$5"}
}

# A row that is gone counts as closed: the backlog keeps only its newest ones.
close_row() {  # <row>
  if backlog_by_hand; then
    printf 'this backlog is kept by hand: close the row %s\n' "$1"
    return 0
  fi
  axi "done" "$1" || [[ "$AXI_OUT" == *"code: NOT_FOUND"* ]]
}

topic_line() { query '.topic // empty | "\n\ntopic: \(.)"'; }

put_watch_row() {  # <id> <review-date>
  local title body
  title=$(query '.title | gsub("\\("; "[") | gsub("\\)"; "]")')
  body="review the watch, then set a new date

This row keeps the topic; the watch itself is the record data/watches/$1.json.
Look: bin/fm-watches.sh list $1
New date: bin/fm-watches.sh edit $1 --review <YYYY-MM-DD>
No longer needed: bin/fm-watches.sh retire $1$(topic_line)"
  put_row "watch-$1" "Watch $1: $title" "$body" "standing watch, not work: review it on this date" "$2" \
    || fail "the record of $1 is written, but its backlog row is not; run: bin/fm-watches.sh edit $1 --review $2"
}

# Give every open hit without a row the row of this watch's open hits, and print
# the new ones. The row comes first: a run cut short repeats this, and a hit
# whose line was lost is still raised by its row.
follow_up() {  # <id>
  local id=$1 new row body
  new=$(query '[.hits[] | select(open_hit and .row == null) | .n] | map(tostring) | join(" ")')
  [ -n "$new" ] || return 0
  row=$(query '[.hits[] | select(open_hit and .row != null) | .row][0] // empty')
  if [ -z "$row" ]; then
    row="watch-$id-hit-${new%% *}"
    body="A standing watch was met. What to look at, and how to clear it: bin/fm-watches.sh list $id
This row closes by itself when every open hit is cleared.$(topic_line)"
    put_row "$row" "Watch $id was met: look again" "$body" "a standing watch was met and waits for a read" || {
      say "watch $id was met, but the backlog row $row could not be written; look: bin/fm-watches.sh list $id"
      return 0
    }
  fi
  change "$id" '(.hits[] | select(open_hit and .row == null and (.n | IN($new[]))) | .row) = $row' \
    --arg row "$row" --argjson new "[${new// /,}]" || { not_saved "$id"; return 0; }
  say "watch $id was met: hit ${new// /, }, backlog row $row; look: bin/fm-watches.sh list $id"
}

open_rows() { query '[.hits[] | select(open_hit) | .row // empty] | unique[]'; }

# Close the rows of <rows before> that no open hit has any more.
close_rows() {  # <rows-before>
  local row left
  left=$(open_rows)
  while IFS= read -r row; do
    [ -n "$row" ] && [[ $'\n'"$left"$'\n' != *$'\n'"$row"$'\n'* ]] || continue
    close_row "$row" || fail "the hit is cleared, but its row is not closed; run: bin/fm-tasks-axi.sh done $row"
  done <<< "$1"
}

# --- files and commands of this machine --------------------------------------

MAX_FILE_BYTES=4194304
FILES_LEFT=5
SEEN='[]'

# One word for each path on standard input, one a line: its SHA-256, absent,
# not-regular, unreadable, too-large, or, when the limit is 0 and nothing is
# opened, there. One process reads all files. It opens regular files only, never
# through a link and without waiting for a pipe that took the place of one, and
# counts the bytes itself, because a file under /proc may say 0 and never end.
LOOK_PL='
  use strict; use warnings;
  use Digest::SHA; use Fcntl qw(O_RDONLY O_NOFOLLOW O_NONBLOCK O_NOCTTY);
  my $limit = shift;
  $| = 1;
  sub no_file { $!{ENOENT} || $!{ENOTDIR} ? "absent" : "unreadable" }
  sub look {
    my ($path) = @_;
    lstat($path) or return no_file();
    return "there" if !$limit;
    return "not-regular" if !-f _;
    sysopen(my $file, $path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY) or return no_file();
    return "not-regular" if !-f $file;
    my ($sum, $size) = (Digest::SHA->new(256), 0);
    while (1) {
      my $got = sysread($file, my $part, 65536);
      return "unreadable" if !defined $got;
      return $sum->hexdigest if !$got;
      $size += $got;
      return "too-large" if $size > $limit;
      $sum->add($part);
    }
  }
  while (my $path = <STDIN>) { chomp $path; print look($path) . "\n" }
'

# Look at [{path, ...}] in the time that is left. Sets SEEN to the same list, each
# with its number i and the word for it as now; one that got no word has "time" when
# the time ran out, else "failed".
look_at() {  # <max-bytes, or 0> <files>
  local start left=10 rc=124 answers=''
  start=$(date +%s)
  [ "$COMMAND" != check ] || left=$FILES_LEFT
  if [ "$left" -gt 0 ]; then
    rc=0
    answers=$(jq -r '.[].path' <<< "$2" \
      | fm_run_timed "$left" perl -e "$LOOK_PL" "$1" 2>/dev/null) || rc=$?
    FILES_LEFT=$((FILES_LEFT - ($(date +%s) - start)))
  fi
  SEEN=$(jq -c --arg words "$answers" --arg none "$(fm_timed_out "$rc" && echo time || echo failed)" \
    '($words | split("\n")) as $words | [to_entries[] | .value + {i: .key, now: ($words[.key] // $none)}]' <<< "$2")
}

look_at_files() { look_at "$MAX_FILE_BYTES" "$1"; }  # <files>

# 0 when a command or anything at a path is there, 1 when not, 2 when a path could
# not be looked at, which SEEN then holds.
is_there() {  # <name>
  local found
  case "$1" in
    /*)
      look_at 0 "$(jq -cn --arg path "$1" '[{path: $path}]')"
      case "$(jq -r '.[0].now' <<< "$SEEN")" in there) return 0 ;; absent) return 1 ;; *) return 2 ;; esac
      ;;
  esac
  # type -P falls back to a file that cannot be run.
  found=$(type -P -- "$1") && [ -x "$found" ]
}

NAMES_JQ='def names: (.[:5] | map(quoted) | join(", ")) + (if length > 5 then " and \(length - 5) more" else "" end);'

# Set UNSEEN to one line for each reason in SEEN why something could not be looked
# at: a word, a tab, and the text.
unseen() {
  UNSEEN=$(jq -r --argjson max "$MAX_FILE_BYTES" "$FM_WATCHES_JQ $NAMES_JQ"'
    {"unreadable": "no permission, or an error while reading", "too-large": "over the limit of \($max) bytes",
     "time": "the time for reading files is used up; they are left for the next run",
     "failed": "perl with its module Digest::SHA did not run"} as $why
    | group_by(.now)[] | select($why[.[0].now])
    | "\(.[0].now)\t\(length) could not be looked at (\($why[.[0].now])): \(map(.path) | names)"' <<< "$SEEN")
}

# --- commands ---------------------------------------------------------------

# Only the session that keeps this home may judge or change a watch.
keeper_only() {  # <what>
  local actor
  actor=$(fm_lease_actor) || exit 2
  if [ "$actor" = branch ]; then
    fm_lease_forbid_branch "$1 (fm-watches)" --away-relocated
    return 0
  fi
  fm_session_lock_owned_by_self "$STATE" \
    || fail "$1 is for the session that holds this home's session lock, and this one does not"
}

commit_id() { fm_pr_head_valid "$1" || bad_usage "$2 takes a whole commit id, 40 hex digits"; }

valid_date() {
  jq -en --arg date "$1" '$date | strptime("%Y-%m-%d") | mktime | strftime("%Y-%m-%d") == $date' > /dev/null 2>&1 \
    || bad_usage "--review takes a date, YYYY-MM-DD"
}

TITLE='' THEN='' TOPIC='' REVIEW='' TRIGGERS='[]' DROPS='[]'
TEXT='' VERDICT='' HEAD='' COMMIT='' HIT='' TRIGGER='' PR=''

on_last_trigger() {  # <kind or empty> <flag> <jq-filter> <value>
  TRIGGERS=$(jq -ce --arg kind "$1" --arg value "$4" \
    "if length > 0 and (\$kind == \"\" or .[-1].kind == \$kind) then $3 else empty end" <<< "$TRIGGERS") \
    || bad_usage "$2 has no trigger to belong to"
}

new_trigger() {  # <jq-object> <value> [<second>]
  TRIGGERS=$(jq -c --arg value "$2" --arg second "${3:-}" ". + [$1]" <<< "$TRIGGERS")
}

parse_flags() {  # <allowed flags, space separated> <args...>
  local allowed=" $1 " flag
  shift
  while [ "$#" -gt 0 ]; do
    flag=$1
    case "$allowed" in *" $flag "*) ;; *) bad_usage "unexpected argument $(fm_watches_quote "$flag")" ;; esac
    case "$flag" in
      --read|--not-applicable)
        [ -z "$VERDICT" ] || bad_usage "give one verdict"
        VERDICT=${flag#--}
        shift
        continue
        ;;
    esac
    [ "$#" -ge 2 ] && [ -n "$2" ] || bad_usage "$flag needs a value"
    case "$flag" in
      --title) TITLE=$2 ;;
      --then) THEN=$2 ;;
      --topic) TOPIC=$2 ;;
      --review) valid_date "$2"; REVIEW=$2 ;;
      --drop) number "$2" "$flag"; DROPS=$(jq -c --argjson k "$2" '. + [$k]' <<< "$DROPS") ;;
      --text) TEXT=$2 ;;
      --head) commit_id "$2" "$flag"; HEAD=$2 ;;
      --commit) commit_id "$2" "$flag"; COMMIT=$2 ;;
      --hit) number "$2" "$flag"; HIT=$2 ;;
      --trigger) number "$2" "$flag"; TRIGGER=$2 ;;
      --pr) PR=$2 ;;
      --paths)
        [ "$#" -ge 3 ] || bad_usage "--paths needs a repo and a branch"
        new_trigger '{kind: "paths", repo: $value, branch: $second, paths: [], seen: ("0" * 40)}' "$2" "$3"
        shift
        ;;
      --path) on_last_trigger paths "$flag" '.[-1].paths += [$value]' "$2" ;;
      --seen) on_last_trigger paths "$flag" '.[-1].seen = $value' "$2" ;;
      --head-of) new_trigger '{kind: "head", pr: $value}' "$2" ;;
      --person) new_trigger '{kind: "person", text: $value}' "$2" ;;
      --hash) read_sums "$2"; new_trigger '{kind: "hash", files: ($value | fromjson)}' "$SUMS" ;;
      --exists) new_trigger '{kind: "exists", name: $value, there: false}' "$2" ;;
      --note) on_last_trigger '' "$flag" '.[-1].text = $value' "$2" ;;
    esac
    shift 2
  done
}

# Read the output of sha256sum, once, into SUMS as [{path, seen}]. A file name with
# a backslash has its line marked by one, and the name's own are doubled.
read_sums() {  # <sha256sum-file>
  local name wrong
  name=$(fm_watches_quote "$1" 4096)
  SUMS=$(head -c $((FM_WATCHES_MAX_BYTES + 1)) -- "$1" 2>/dev/null | jq -cRs --argjson max "$FM_WATCHES_MAX_BYTES" \
    "$FM_WATCHES_JQ"'
    def entry: if test("\\A\\\\?[0-9a-f]{64} [ *]/.*\\z") | not then null
      else capture("\\A(?<mark>\\\\?)(?<seen>.{64}) .(?<path>.*)\\z")
        | if .mark == "" then .
          elif .path | test("\\A([^\\\\]|\\\\\\\\)*\\z") then .path |= gsub("\\\\\\\\"; "\\")
          else .path = "" end
        | if .path | local_path then {path, seen} else null end end;
    if utf8bytelength > $max then "is over \($max) bytes"
    elif . == "" then "is empty"
    elif endswith("\n") | not then "is cut short: its last line has no end"
    else split("\n")[:-1] | map(entry)
      | index(null) as $bad | if $bad == null then . else $bad + 1 end end') \
    || fail "the file $name cannot be read"
  case "$SUMS" in
    \"*) wrong=${SUMS//\"/} ;;
    \[*) return 0 ;;
    *) fail "line $SUMS of $name is not \"<64 hex digits>  <absolute path>\", as sha256sum writes it" ;;
  esac
  fail "the file $name $wrong"
}

number() { [[ "$1" =~ ^[1-9][0-9]{0,5}$ ]] || bad_usage "$2 takes a number"; }

in_memory_ok() {  # <id> <json>: the reader's rules, before anything is written
  fm_watches_id_valid "$1" || fail "$ID_FORM"
  { printf '%s\n' "$2" > "$WORK/candidate" && chmod 0600 "$WORK/candidate" \
    && fm_watches_record_read "$WORK/candidate" "$1"; } || fail "watch $1 is not written: $FM_WATCHES_ERROR"
  [ "$(jq '((.triggers[] | select(.kind == "hash") | .files[].seen) = "0" * 64) | .hits = [] | .clears = []
    | (tojson | utf8bytelength) <= $most or all(.triggers[]; .kind != "hash")' \
    --argjson most $((FM_WATCHES_MAX_BYTES - 2048)) <<< "$2")" = true ] \
    || fail "watch $1 is not written: too large, it would have no room for a hit; watch fewer files in one record"
}

refuse_unseen() {  # <what>
  unseen
  UNSEEN=${UNSEEN%%$'\n'*}
  [ -z "$UNSEEN" ] || fail "$1, ${UNSEEN#*$'\t'}; nothing is written"
}

# Refuse new triggers whose files cannot be compared, or that wait for something
# that is there already.
look_first() {  # <triggers>
  local files name rc
  files=$(jq -c '[.[] | select(.kind == "hash") | .files[]]' <<< "$1")
  if [ "$files" != '[]' ]; then
    look_at_files "$files"
    refuse_unseen "of the files to watch"
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    rc=0
    is_there "$name" || rc=$?
    [ "$rc" -ne 0 ] || fail "$(fm_watches_quote "$name") is there already, so there is nothing to wait for"
    [ "$rc" -eq 1 ] || refuse_unseen "of the paths to wait for"
  done <<< "$(jq -r '.[] | select(.kind == "exists") | .name' <<< "$1")"
}

# Fill in the tip for paths triggers without --seen. The record's form was
# checked before, so repo and branch are safe in an address.
fill_seen() {  # <json>
  local json=$1 rows k repo branch tip
  rows=$(jq -r '.triggers[] | select(.seen == "0" * 40) | [.k, .repo, .branch] | @tsv' <<< "$json")
  while IFS=$'\t' read -r k repo branch; do
    [ -n "$k" ] || continue
    branch_tip "$repo" "$branch" || fail "the tip of $branch in $repo could not be read; nothing is written"
    tip=$TIP
    json=$(jq -c --argjson k "$k" --arg tip "$tip" '(.triggers[] | select(.k == $k) | .seen) = $tip' <<< "$json")
  done <<< "$rows"
  FILLED=$json
}

# Refuse what the readers of all homes would refuse once <json> is in place.
fits_all_homes() {  # <id> <json>
  local lines
  fm_watches_ids "$DATA" || fail "$FM_WATCHES_ERROR; nothing is written"
  record_exists "$1" || [ "${#FM_WATCHES_IDS[@]}" -lt "$FM_WATCHES_MAX_RECORDS" ] \
    || fail "this home already has $FM_WATCHES_MAX_RECORDS records; nothing is written"
  fm_watches_read_all || fail "$FM_WATCHES_ERROR; nothing is written"
  lines=$(printf '%s' "$FM_WATCHES_RECORDS" | jq -cs --arg dir "$FM_HOME" --arg id "$1" --argjson new "$2" \
    'map(select((.dir == $dir and .record.id == $id) | not)) + [{record: $new}] | .[]') || fail "the limits could not be checked"
  fm_watches_within_limits "$lines" || fail "$FM_WATCHES_ERROR; nothing is written"
}

TRIGGER_FLAGS="--paths --path --seen --head-of --person --hash --exists --note"

command_add() {
  local id=${1:-} json
  [ "$#" -ge 1 ] || bad_usage "add needs a watch id"
  shift
  parse_flags "--title --then --topic --review $TRIGGER_FLAGS" "$@"
  [ -n "$TITLE" ] && [ -n "$THEN" ] && [ -n "$REVIEW" ] || bad_usage "add needs --title, --then and --review"
  json=$(jq -cn --arg id "$id" --arg title "$TITLE" --arg todo "$THEN" --arg topic "$TOPIC" \
    --argjson triggers "$TRIGGERS" '{v: 1, id: $id, title: $title, then: $todo}
      + (if $topic == "" then {} else {topic: $topic} end)
      + {next_k: ($triggers | length + 1), next_n: 1,
         triggers: [$triggers | to_entries[] | {k: (.key + 1)} + .value], hits: [], clears: []}')
  in_memory_ok "$id" "$json"
  fm_watches_home_listed || fail "$FM_WATCHES_ERROR; nothing is written"
  look_first "$TRIGGERS"
  fill_seen "$json"
  lock || fail "$FM_WATCHES_ERROR"
  ! record_exists "$id" && [ ! -e "$WATCHES/archive/$id.json" ] || fail "the id $id is or was in use in this home"
  fits_all_homes "$id" "$FILLED"
  save "$id" "$FILLED" || fail "watch $id is not written: $FM_WATCHES_ERROR"
  unlock
  REC=$FM_WATCHES_RECORD
  put_watch_row "$id" "$REVIEW"
  printf 'added: watch %s, backlog row watch-%s until %s\n' "$id" "$id" "$REVIEW"
  [ -e "$STATE/watches.check.sh" ] || printf 'note: nothing compares it yet; run: bin/fm-watches.sh arm\n'
}

command_edit() {
  local id=${1:-} json
  [ "$#" -ge 2 ] || bad_usage "edit needs a watch id and a change"
  shift
  parse_flags "--then --review --drop $TRIGGER_FLAGS" "$@"
  keeper_only "editing a watch"
  load "$id"
  local filter='[.triggers[].k] as $known
    | if all($drops[]; . as $k | any($known[]; . == $k)) then . else error("no such trigger") end
    | (if $todo == "" then . else .then = $todo end)
    | .next_k as $next
    | .triggers |= map(select(.k | IN($drops[]) | not)) + [$new | to_entries[] | {k: ($next + .key)} + .value]
    | .next_k += ($new | length)'
  json=$(jq -c --arg todo "$THEN" --argjson drops "$DROPS" --argjson new "$TRIGGERS" "$filter" <<< "$REC" 2>/dev/null) \
    || fail "a trigger to drop does not exist in $id"
  in_memory_ok "$id" "$json"
  look_first "$TRIGGERS"
  fill_seen "$json"
  TRIGGERS=$(jq -c --argjson from "$(query .next_k)" '[.triggers[] | select(.k >= $from) | del(.k)]' <<< "$FILLED")
  lock || fail "$FM_WATCHES_ERROR"
  fits_all_homes "$id" "$FILLED"
  change "$id" "$filter" --arg todo "$THEN" --argjson drops "$DROPS" --argjson new "$TRIGGERS" \
    || fail "watch $id is not changed: $FM_WATCHES_ERROR"
  [ -z "$REVIEW" ] || put_watch_row "$id" "$REVIEW"
  printf 'edited: watch %s\n' "$id"
}

command_hit() {
  local id=${1:-}
  [ "$#" -ge 1 ] || bad_usage "hit needs a watch id"
  shift
  parse_flags "--trigger --text --pr" "$@"
  [ -n "$TRIGGER" ] && [ -n "$TEXT" ] || bad_usage "hit needs --trigger and --text"
  [ -z "$PR" ] || github_pr "$PR"
  load "$id"
  case "$(query '.triggers[] | select(.k == $k) | .kind' --argjson k "$TRIGGER")" in
    person) ;;
    hash|exists)
      [ -n "$PR" ] || fail "the check records what trigger $TRIGGER of $id sees; a hit by hand names a pull request (--pr)"
      ;;
    *) fail "trigger $TRIGGER of $id is not a person trigger; the check records the others" ;;
  esac
  change "$id" '.next_n as $n | .next_n += 1
    | .hits += [{n: $n, k: $k, at: $at, row: null, text: $text} + (if $pr == "" then {} else {pr: $pr} end)]' \
    --argjson k "$TRIGGER" --arg at "$(now_utc)" --arg text "$TEXT" --arg pr "$PR" \
    || fail "the hit is not recorded: $FM_WATCHES_ERROR"
  follow_up "$id"
}

github_pr() {
  fm_watches_url_valid "$1" || fail "not a github.com pull request: $(fm_watches_quote "$1")"
}

# Read a pull request into PR_REPO, PR_NUMBER and FM_WATCHES_PR_*, or stop. One
# that GitHub does not show has the state "gone".
read_pr() {  # <pr-url>
  github_pr "$1"
  PR_REPO=${1#https://}
  PR_NUMBER=${PR_REPO##*/}
  PR_REPO=${PR_REPO%/pull/*}
  FM_WATCHES_DEADLINE=$(($(date +%s) + 60))
  fm_watches_pr_read "$PR_REPO" "$PR_NUMBER" || [ "$FM_WATCHES_PR_STATE" = gone ] \
    || fail "$FM_WATCHES_ERROR; nothing is cleared"
}

# Compare the pull request just read with REC. Sets KS, the numbers of the
# triggers that match, as a JSON list.
matching_triggers() {  # <pr-url>
  { fm_watches_pr_files "$PR_REPO" "$PR_NUMBER" "$FM_WATCHES_PR_HEAD" "$FM_WATCHES_PR_BASE" "$WORK/files" \
    && compare_record "$FM_WATCHES_PR_BASE" "$1" "$FM_WATCHES_PR_HEAD" "$WORK/files"; } \
    || fail "$FM_WATCHES_ERROR; nothing is cleared"
  KS=$(jq -c '[.[].k]' <<< "$FM_WATCHES_MATCHES")
}

# <sha> must be what the pull request holds now, or held when it was merged.
clearable_head() {  # <id> <pr-url> <sha>
  read_pr "$2"
  [ "$FM_WATCHES_PR_STATE" != closed ] || fail "$2 was closed without a merge; close its hit with --hit"
  [ "$FM_WATCHES_PR_STATE" != gone ] || fail "GitHub does not show $2; close its hit with --hit"
  [ "$FM_WATCHES_PR_HEAD" = "$3" ] || fail "$3 is not the head of $2, which is $FM_WATCHES_PR_HEAD; read that one"
  matching_triggers "$2"
  [ "$KS" != '[]' ] || fail "no trigger of $1 matches $2; nothing to clear"
}

# Hit <n> must be open, and not one that a clear of its pull request would close.
closable_hit() {  # <id> <n>
  local k url
  IFS=$'\t' read -r k url <<< "$(query '.hits[] | select(open_hit and .n == $n) | [.k, .pr // ""] | @tsv' --argjson n "$2")"
  [ -n "$k" ] || fail "there is no open hit $2 in $1"
  [ -n "$url" ] || return 0
  read_pr "$url"
  case "$FM_WATCHES_PR_STATE" in closed|gone) return 0 ;; esac
  matching_triggers "$url"
  jq -e --argjson k "$k" 'index($k) == null' <<< "$KS" > /dev/null \
    || fail "hit $2 still matches $url; clear that pull request with --head"
}

compare_record() {  # <branch> <pr-url> <head> <files>
  fm_watches_match "$(jq -c '{home: "", dir: "", record: .}' <<< "$REC")" "$PR_REPO" "$@"
}

CLOSE_JQ='{verdict: $verdict, by: $by, at: $at, text: $text} as $closed
  | def close(which): .hits |= map(if open_hit and which
      then .closed = $closed | del(.files, .states, .more) else . end); .'

command_clear() {
  local id=${1:-} url='' filter rows
  [ "$#" -ge 2 ] || bad_usage "clear needs a watch id and what to clear"
  shift
  case "$1" in https://*) url=$1; shift ;; esac
  parse_flags "--head --commit --hit --read --not-applicable --text" "$@"
  [ -n "$VERDICT" ] && [ -n "$TEXT" ] || bad_usage "clear needs --read or --not-applicable, and --text"
  case "${url:+u}${COMMIT:+c}${HIT:+h}:${HEAD:+x}" in
    u:x|c:|h:) ;;
    *) bad_usage "clear takes a pull request URL with --head, or --commit, or --hit" ;;
  esac
  keeper_only "clearing a watch"
  load "$id"
  rows=$(open_rows)
  if [ -n "$url" ]; then
    clearable_head "$id" "$url" "$HEAD"
    filter='| .clears |= map(select((.pr | same($pr) | not) or .head != $head)) + [{pr: $pr, head: $head, k: $ks} + $closed]
      | close((.pr | same($pr)) and (.k | IN($ks[])))'
  elif [ -n "$COMMIT" ]; then
    filter='| close(.commit == $commit and .pr == null)'
    [ "$(query 'any(.hits[]; open_hit and .commit == $commit and .pr == null)' --arg commit "$COMMIT")" = true ] \
      || fail "there is no open hit in $id for $COMMIT alone; a pull request is cleared by its URL and --head"
  else
    filter='| close(.n == $n)'
    closable_hit "$id" "$HIT"
  fi
  change "$id" "$CLOSE_JQ $filter" --arg pr "$url" --arg head "$HEAD" --argjson ks "${KS:-[]}" --arg commit "$COMMIT" \
    --argjson n "${HIT:-0}" --arg verdict "$VERDICT" --arg by "$(home_name)" --arg at "$(now_utc)" --arg text "$TEXT" \
    || fail "nothing is cleared: $FM_WATCHES_ERROR"
  close_rows "$rows"
  printf 'cleared: watch %s, open hits left: %s\n' "$id" "$(query '[.hits[] | select(open_hit)] | length')"
}

no_open_hit() {
  [ "$(query 'any(.hits[]; open_hit)')" = false ] || fail "$1 has an open hit; clear it first"
}

command_retire() {
  local id=${1:-}
  [ "$#" -eq 1 ] || bad_usage "retire takes one watch id"
  keeper_only "retiring a watch"
  load "$id"
  no_open_hit "$id"
  close_row "watch-$id" || fail "the row watch-$id could not be closed; the watch is still live"
  mkdir -p "$WATCHES/archive" || fail "the archive folder is unavailable"
  lock || fail "$FM_WATCHES_ERROR"
  load "$id"
  no_open_hit "$id"
  mv -- "$WATCHES/$id.json" "$WATCHES/archive/$id.json" || fail "the record of $id could not be archived"
  printf 'retired: watch %s\n' "$id"
  fm_watches_ids "$DATA" && [ "${#FM_WATCHES_IDS[@]}" -eq 0 ] && [ -e "$STATE/watches.check.sh" ] \
    && printf 'note: that was the last watch here; run: bin/fm-watches.sh disarm\n'
  return 0
}

command_list() {
  local id rc=0
  [ "$#" -le 1 ] || bad_usage "list takes at most one watch id"
  fm_watches_ids "$DATA" || fail "$FM_WATCHES_ERROR"
  if [ "$#" -eq 1 ]; then
    fm_watches_id_valid "$1" || fail "$ID_FORM"
    record_exists "$1" || fail "there is no watch $1 in this home"
    FM_WATCHES_IDS=("$1")
  fi
  for id in ${FM_WATCHES_IDS[@]+"${FM_WATCHES_IDS[@]}"}; do
    if ! fm_watches_record_read "$WATCHES/$id.json" "$id"; then
      printf 'watch record %s cannot be used: %s\n' "$(fm_watches_quote "$WATCHES/$id.json" 4096)" "$FM_WATCHES_ERROR"
      rc=1
      continue
    fi
    REC=$FM_WATCHES_RECORD
    query "$NAMES_JQ"' .id as $id
      | "watch \($id): \(.title | @json)", "  on a hit: \(.then | @json)",
        (.triggers[] | "  trigger \(.k): "
          + (if .kind == "paths" then "\(.repo) \(.branch), compared up to \(.seen): \(.paths | map(quoted) | join(", "))"
             elif .kind == "head" then "head of \(.pr)"
             elif .kind == "hash" then "\(.files | length) files by SHA-256: \(.files | map(.path) | names)"
             elif .kind == "exists" then "\(.name | quoted) appears" + (if .there then ", and it is there now" else "" end)
             else "a person reports" end)
          + (if .text then " - \(.text | @json)" else "" end)),
        (.hits[] | select(open_hit) | "  open hit \(.n), trigger \(.k), \(.at)"
          + (if .pr then ", \(.pr)" else "" end) + (if .head then " at \(.head)" else "" end)
          + (if .commit then ", landed as \(.commit)" else "" end)
          + (if .text then " - \(.text | @json)" else "" end)
          + (if (.files // []) == [] then ""
             elif .states then "\n    files: \([.files, .states] | transpose
               | map("\(.[0] | quoted) \(.[1] | if . == "not-regular" then "not a regular file" else . end)") | join(", "))"
             else "\n    changed: \(.files | map(quoted) | join(", "))" end)
          + (if (.more // 0) > 0 then " and \(.more) more" else "" end)
          + "\n    clear it: bin/fm-watches.sh clear \($id) "
          + (if .pr then "\(.pr) --head \(.head // "<sha>")" elif .commit then "--commit \(.commit)" else "--hit \(.n)" end)
          + " --read|--not-applicable --text \"<what you found>\""),
        (.clears[-3:][] | "  cleared \(.at) by \(.by): \(.pr) at \(.head), \(.verdict) - \(.text | @json)")'
  done
  if ! fm_watches_skipped; then
    printf '%s\n' "$FM_WATCHES_ERROR"
    rc=1
  elif [ "${#FM_WATCHES_SKIPPED[@]}" -gt 0 ]; then
    printf 'not seen from here:'
    printf ' %s;' "${FM_WATCHES_SKIPPED[@]}"
    printf ' ask there\n'
  fi
  return "$rc"
}

# --- check ------------------------------------------------------------------

FM_WATCHES_DEADLINE=0
CHECK_END=0

say() {
  printf 'watches: %s\n' "$1"
}

# Say a line unless the same <key> was told in the last hour, and note it. Only a
# note with a time that is neither older nor in the future counts, so a line is
# never held back because the note is damaged or could not be written.
say_hourly() {  # <key> <line>
  local now at key kept='' known=0
  now=$(date +%s)
  if [ -f "$TOLD" ]; then
    while read -r at key; do
      [[ "$at" =~ ^[1-9][0-9]{0,11}$ ]] && [ "$at" -le "$now" ] && [ $((now - at)) -lt 3600 ] || continue
      kept+="$at $key"$'\n'
      [ "$key" != "$1" ] || known=1
    done 2>/dev/null < "$TOLD"
  fi
  [ "$known" -eq 0 ] || return 0
  say "$2"
  [ ! -d "$TOLD" ] || return 0
  { printf '%s%s %s\n' "$kept" "$now" "$1" > "$TOLD.tmp" && mv -f -- "$TOLD.tmp" "$TOLD"; } 2>/dev/null || return 0
}

# Say that something could not be looked at. Once the time for the forge is used
# up, that is why, and it is work left for the next run.
unread() {  # <id> <k> <kind> <line>
  if out_of_time; then
    say_hourly "$1 $2 left" "watch $1: the time of this check is used up; trigger $2 is left for the next run"
  else
    say_hourly "$1 $2 $3" "watch $1: $4"
  fi
}

# Say what a trigger could not look at, once an hour for each reason.
tell_unseen() {  # <id> <k>
  local why line
  unseen
  while IFS=$'\t' read -r why line; do
    [ -z "$why" ] || say_hourly "$1 $2 file-$why" "watch $1: of what trigger $2 watches, $line"
  done <<< "$UNSEEN"
}

# Say that a record was not written.
not_saved() {  # <id>
  [ "$FM_WATCHES_ERROR" = "too large" ] || { say "watch $1: $FM_WATCHES_ERROR"; return 0; }
  say_hourly "$1 full" \
    "watch $1: the record is full until open hits are cleared; look: bin/fm-watches.sh list $1"
}

# Read through a store for this run, so that two triggers on one branch ask the
# forge once. Sets GOT to the file that holds the answer.
get_once() {  # <api-path> <jq-filter> [--paginate]
  GOT="$WORK/get.$(printf '%s' "$1" | git hash-object --stdin)" || return 1
  [ -e "$GOT" ] && return 0
  fm_watches_get "$@" > "$WORK/answer" && mv -f -- "$WORK/answer" "$GOT"
}

branch_tip() {  # <repo> <branch>: sets TIP
  [ "$FM_WATCHES_DEADLINE" -gt 0 ] || FM_WATCHES_DEADLINE=$(($(date +%s) + 60))
  get_once "repos/${1#*/}/git/ref/heads/$2" .object.sha || return 1
  TIP=$(cat "$GOT")
  fm_pr_head_valid "$TIP"
}

# The commits after <seen> up to <tip> on the first-parent line, oldest first,
# into COMMITS. Returns 1 when not read in full, 2 when <seen> is not on it: the
# list also holds what merges brought in, so the line is followed from the tip.
new_commits() {  # <repo> <seen> <tip>
  get_once "repos/${1#*/}/compare/$2...$3?per_page=100" \
    '{total: .total_commits, commits: [.commits[] | {sha, parent: .parents[0].sha}]}' --paginate || return 1
  COMMITS=$(jq -rs --arg seen "$2" --arg tip "$3" '
    (map(.commits) | add // []) as $all | (.[0].total) as $total
    | if ($all | length) != $total then error("cut short") else . end
    | ($all | map({key: .sha, value: .parent}) | from_entries) as $up
    | {at: $tip, line: []}
    | until(.at == $seen or $up[.at] == null; {at: $up[.at], line: (.line + [.at])})
    | if .at == $seen then .line | reverse[] else "lost" end' "$GOT" 2>/dev/null) || return 1
  [ "$COMMITS" != lost ] || return 2
}

# The files one commit changed against its first parent, into <out>. Returns 1
# when unread, 2 when <out> may be cut short: GitHub lists at most 3000, and gives no count, so
# the changed lines of the list are compared with those of the whole commit.
commit_files() {  # <repo> <sha> <out>
  get_once "repos/${1#*/}/commits/$2?per_page=100" \
    '{sha, stats, files: [.files[] | {filename, previous_filename, additions, deletions}]}' --paginate || return 1
  jq -cs 'map(.files) | add // []' "$GOT" > "$3" 2>/dev/null || return 1
  jq -es --slurpfile files "$3" '.[0].stats as $all | $files[0]
    | length < 3000 and ([.[].additions] | add // 0) == $all.additions
      and ([.[].deletions] | add // 0) == $all.deletions' "$GOT" > /dev/null 2>&1 || return 2
}

# The pull request that made <sha> on the branch: sets LANDED_PR and LANDED_HEAD,
# both empty when no pull request did. GitHub also names a pull request for the
# commits that merely lie on its branch, so its merge commit must be this one.
landed_by() {  # <repo> <branch> <sha>
  local found
  LANDED_PR='' LANDED_HEAD=''
  get_once "repos/${1#*/}/commits/$3/pulls?per_page=100" \
    '[.[] | {number, merged_at, merge_commit_sha, base: .base.ref, repo: .base.repo.full_name, head: .head.sha}]' \
    --paginate || return 1
  found=$(jq -rs --arg sha "$3" --arg branch "$2" --arg repo "${1#*/}" '
    add // []
    | map(select(.merged_at != null and .merge_commit_sha == $sha and .base == $branch
        and (.repo // "" | ascii_downcase) == ($repo | ascii_downcase)))
    | if length > 0 then .[0] | [.number, .head] | @tsv else empty end' "$GOT" 2>/dev/null) || return 1
  [ -z "$found" ] || {
    LANDED_PR="https://$1/pull/${found%%$'\t'*}"
    LANDED_HEAD=${found#*$'\t'}
  }
}

KEPT_JQ='def kept: {files: (.[:5] | map(.[:200] | until((tojson | utf8bytelength) <= 202; .[:-1]))),
  more: ([length - 5, 0] | max)};'
HIT_JQ="$KEPT_JQ"'
  def add_hit($hit): .next_n as $n | .next_n += 1 | .hits += [{n: $n, k: $k, at: $at, row: null} + $hit];
  def same_open: open_hit and .k == $k and (.pr | same($pr));
  def must_wait: [.triggers[] | select(.kind == "paths") | .k] as $paths
    | (.hits | map(select(open_hit and .pr != null and .commit == null and (.k | IN($paths[]))))
      | length) >= 20
      and ((cleared($pr; $head; $k) or any(.hits[]; same_open)) | not);'
NO_FILES='{"files":[],"more":0}'

out_of_time() { [ "$(date +%s)" -ge "$FM_WATCHES_DEADLINE" ]; }

# Compare one commit, and save the hit, if any, together with the new `seen`. A
# record whose `seen` is not <seen> any more is left as it is: another run was
# faster, or the trigger was dropped.
walk_commit() {  # <id> <k> <repo> <branch> <commit> <seen>
  local id=$1 k=$2 repo=$3 branch=$4 commit=$5 seen=$6 rc=0 files hit=true note=''
  LANDED_PR='' LANDED_HEAD=''
  commit_files "$repo" "$commit" "$WORK/files" || rc=$?
  [ "$rc" -ne 1 ] || { unread "$id" "$k" commit "commit $commit in $repo could not be read"; return 1; }
  compare_record "$branch" "" "" "$WORK/files" \
    || { unread "$id" "$k" compare "commit $commit: $FM_WATCHES_ERROR"; return 1; }
  files=$(watched_files "$k")
  [ "$rc" -eq 2 ] || [ "$files" != "$NO_FILES" ] || hit=false
  if [ "$hit" = true ] && ! landed_by "$repo" "$branch" "$commit"; then
    unread "$id" "$k" landed "the pull request of commit $commit in $repo could not be read"
    return 1
  fi
  # The pull request is then only named: a clear of it must not close this hit.
  if [ "$rc" -eq 2 ]; then
    note="the list of its files is not complete${LANDED_PR:+; it landed through $LANDED_PR}"
    LANDED_PR='' LANDED_HEAD=''
  fi
  change "$id" "$HIT_JQ"'
    if any(.triggers[]; .k == $k and .seen == $seen) | not then .
    else (.triggers[] | select(.k == $k) | .seen) = $commit
      | if ($hit | not) or ($pr != "" and cleared($pr; $head; $k)) then .
        else ({commit: $commit} + (if $note == "" then {} else {text: $note[:200]} end)
            + (if $pr == "" then {} else {pr: $pr, head: $head} end) + $files) as $new
          | if $pr != "" and any(.hits[]; same_open) then (.hits[] | select(same_open)) += $new
            else add_hit($new) end end
    end' --argjson k "$k" --arg seen "$seen" --arg commit "$commit" --argjson hit "$hit" --arg pr "$LANDED_PR" \
    --arg head "$LANDED_HEAD" --arg note "$note" --argjson files "$files" --arg at "$(now_utc)" \
    || { not_saved "$id"; return 1; }
  [ "$(query 'any(.triggers[]; .k == $k and .seen == $commit)' --argjson k "$k" --arg commit "$commit")" = true ]
}

# What a hit keeps of the changed files that trigger k watches: five names, each
# cut to 200 bytes as the record holds it, and how many more. The whole list can be
# longer than one argument of a command may be.
watched_files() {  # <k>
  jq -c --argjson k "$1" "$KEPT_JQ"' [.[] | select(.k == $k) | .files[]] | kept' <<< "$FM_WATCHES_MATCHES"
}

walk() {  # <id> <k> <repo> <branch> <seen>
  local id=$1 k=$2 repo=$3 branch=$4 seen=$5 rc=0 commit
  local -a commits
  branch_tip "$repo" "$branch" || { unread "$id" "$k" tip "the tip of $branch in $repo could not be read"; return 0; }
  [ "$TIP" != "$seen" ] || return 0
  new_commits "$repo" "$seen" "$TIP" || rc=$?
  case "$rc" in
    0) ;;
    2)
      say_hourly "$id $k lost" "watch $id: $seen is no longer on $branch in $repo; \
read the branch, then drop trigger $k and add it again"
      return 0
      ;;
    *) unread "$id" "$k" commits "the new commits of $branch in $repo could not be read"; return 0 ;;
  esac
  read -r -d '' -a commits <<< "$COMMITS"
  for commit in "${commits[@]:0:5}"; do
    ! out_of_time || break
    walk_commit "$id" "$k" "$repo" "$branch" "$commit" "$seen" || return 0
    seen=$commit
    commits=("${commits[@]:1}")
  done
  [ "${#commits[@]}" -eq 0 ] \
    || say_hourly "$id $k left" "watch $id: ${#commits[@]} commits of $branch in $repo are left for the next run"
}

# Record that the pull request, at this head, needs a read. An open hit of the
# same pull request follows its head and is not told again.
pr_hit() {  # <id> <k> <pr-url> <head> <watched-files>
  change "$1" "$HIT_JQ"'
    if cleared($pr; $head; $k) or (any(.triggers[]; .k == $k) | not) then .
    elif any(.hits[]; same_open) then (.hits[] | select(same_open)) += {head: $head} + $files
    else add_hit({pr: $pr, head: $head} + $files) end' \
    --argjson k "$2" --arg pr "$3" --arg head "$4" --argjson files "$5" --arg at "$(now_utc)" \
    || { not_saved "$1"; return 1; }
}

# Compare each open pull request into the branch, once for each head: the ones
# done are lines "<id> <k> <url> <head>" in state/.watches-compared.
open_prs() {  # <id> <k> <repo> <branch>
  local id=$1 k=$2 repo=$3 branch=$4 number head url files rows waits
  get_once "repos/${repo#*/}/pulls?state=open&base=$branch&per_page=100" \
    '.[] | [.number, .head.sha] | @tsv' --paginate \
    || { unread "$id" "$k" pulls "the open pull requests into $branch in $repo could not be read"; return 0; }
  rows=$(cat "$GOT")
  while IFS=$'\t' read -r number head; do
    [ -n "$head" ] || continue
    url="https://$repo/pull/$number"
    ! grep -qsxF "$id $k $url $head" "$COMPARED" || continue
    ! out_of_time || { unread "$id" "$k" pull ""; return 0; }
    waits=$(query "$HIT_JQ must_wait" --argjson k "$k" --arg pr "$url" --arg head "$head" --arg at '')
    if [ "$waits" = true ]; then
      say_hourly "$id $k places" "watch $id: 20 pull requests wait for a read; \
later ones into $branch in $repo wait until hits are cleared"
      continue
    fi
    { fm_watches_pr_files "$repo" "$number" "$head" "$branch" "$WORK/files" \
      && compare_record "$branch" "$url" "$head" "$WORK/files"; } \
      || { unread "$id" "$k" pull "$FM_WATCHES_ERROR"; continue; }
    files=$(watched_files "$k")
    [ "$files" = "$NO_FILES" ] || pr_hit "$id" "$k" "$url" "$head" "$files" || continue
    printf '%s %s %s %s\n' "$id" "$k" "$url" "$head" >> "$COMPARED"
  done <<< "$rows"
}

head_of() {  # <id> <k> <pr-url>
  local repo=${3#https://} number=${3##*/}
  fm_watches_pr_read "${repo%/pull/*}" "$number" || { unread "$1" "$2" pull "$FM_WATCHES_ERROR"; return 0; }
  [ "$FM_WATCHES_PR_STATE" = closed ] || pr_hit "$1" "$2" "$3" "$FM_WATCHES_PR_HEAD" "$NO_FILES"
}

# Compare the files of a hash trigger, and save the hit together with what was
# seen. A file whose stored value is not the one compared any more is left as it
# is: another run was faster, or the trigger was dropped.
compare_files() {  # <id> <k>
  local id=$1 k=$2 changed
  look_at_files "$(query '.triggers[] | select(.k == $k) | .files | tojson' --argjson k "$k")"
  tell_unseen "$id" "$k"
  changed=$(jq -c 'map(select(.now != .seen and (.now | test("\\A([0-9a-f]{64}|absent|not-regular)\\z")))
    | del(.path))' <<< "$SEEN")
  [ "$changed" != '[]' ] || return 0
  change "$id" "$HIT_JQ"'
    ([.triggers[] | select(.k == $k) | .files][0]) as $files
    | [$changed[] | select($files[.i].seen == .seen) | .path = $files[.i].path] as $new
    | if $new == [] then .
      else reduce $new[] as $one (.; (.triggers[] | select(.k == $k) | .files[$one.i].seen) = $one.now)
        | add_hit(($new | map(.path) | kept) + {states: ($new[:5] | map(.now
            | if . == "absent" then "gone" elif . == "not-regular" then . else "changed" end))}) end' \
    --argjson k "$k" --argjson changed "$changed" --arg pr '' --arg head '' --arg at "$(now_utc)" || not_saved "$id"
}

# Look for the command or path of an exists trigger. Only that it appeared is a hit.
look_for() {  # <id> <k>
  local id=$1 k=$2 rc=0 there=true
  is_there "$(query '.triggers[] | select(.k == $k) | .name' --argjson k "$k")" || rc=$?
  [ "$rc" -ne 2 ] || { tell_unseen "$id" "$k"; return 0; }
  [ "$rc" -eq 0 ] || there=false
  [ "$(query '.triggers[] | select(.k == $k) | .there' --argjson k "$k")" != "$there" ] || return 0
  change "$id" "$HIT_JQ"'
    if any(.triggers[]; .k == $k and .there != $there) | not then .
    else (.triggers[] | select(.k == $k) | .there) = $there
      | if $there then add_hit(([.triggers[] | select(.k == $k) | .name] | kept) + {states: ["appeared"]})
        else . end end' \
    --argjson k "$k" --argjson there "$there" --arg pr '' --arg head '' --arg at "$(now_utc)" || not_saved "$id"
}

check_watch() {  # <id>
  local id=$1 rows k kind repo branch seen pr
  fm_watches_record_read "$WATCHES/$id.json" "$id" || {
    say_hourly "record $(fm_watches_quote "$id" 4096) $FM_WATCHES_ERROR" \
      "record $(fm_watches_quote "$WATCHES/$id.json" 4096) cannot be used: $FM_WATCHES_ERROR"
    return 0
  }
  REC=$FM_WATCHES_RECORD
  rows=$(query '.triggers[] | [.k, .kind, .repo // "-", .branch // "-", .seen // "-", .pr // "-"] | @tsv')
  while IFS=$'\t' read -r k kind repo branch seen pr; do
    PR_REPO=$repo
    case "$kind" in
      paths) walk "$id" "$k" "$repo" "$branch" "$seen"; open_prs "$id" "$k" "$repo" "$branch" ;;
      head) head_of "$id" "$k" "$pr" ;;
      hash) compare_files "$id" "$k" ;;
      exists) look_for "$id" "$k" ;;
    esac
  done <<< "$rows"
  follow_up "$id"
}

command_check() {
  local id before='' last=''
  local -a ids=() later=()
  # The forge gets the first 14 of the 30 seconds that the watcher gives a check,
  # files of this machine at most 5 more, and the backlog the time up to 24. The
  # tests shorten the first.
  FM_WATCHES_DEADLINE=$(($(date +%s) + ${FM_WATCHES_FORGE_SECONDS:-14}))
  CHECK_END=$(($(date +%s) + 24))
  [ -d "$WATCHES" ] || { say_hourly "folder missing" "data/watches is missing, so nothing was compared"; return 0; }
  fm_watches_ids "$DATA" || { say_hourly "folder $FM_WATCHES_ERROR" "$FM_WATCHES_ERROR"; return 0; }
  [ ! -f "$LAST" ] || read -r before 2>/dev/null < "$LAST"
  for id in ${FM_WATCHES_IDS[@]+"${FM_WATCHES_IDS[@]}"}; do
    if [[ "$id" > "$before" ]]; then ids+=("$id"); else later+=("$id"); fi
  done
  for id in ${ids[@]+"${ids[@]}"} ${later[@]+"${later[@]}"}; do
    check_watch "$id"
    if [ -z "$last" ] || { ! out_of_time && [ "$FILES_LEFT" -gt 0 ]; }; then last=$id; fi
  done
  [ "$last" = "$before" ] || printf '%s\n' "$last" > "$LAST" || say "state/.watches-last could not be written"
  [ -s "$COMPARED" ] || return 0
  { tail -n 1000 "$COMPARED" > "$COMPARED.tmp" && mv -f -- "$COMPARED.tmp" "$COMPARED"; } \
    || say "state/.watches-compared could not be written"
}

# --- the registered check ---------------------------------------------------

command_arm() {
  local shim="$STATE/watches.check.sh" tmp
  fm_watches_home_listed || fail "$FM_WATCHES_ERROR; not armed"
  tmp=$(umask 077; mktemp "$STATE/.watches-shim.XXXXXX") || fail "the state directory is unavailable"
  if printf '#!/usr/bin/env bash\nexport FM_HOME=%q\nexec %q check\n' "$FM_HOME" "$SCRIPT_DIR/fm-watches.sh" > "$tmp" \
    && chmod 0700 "$tmp" && mv -f -- "$tmp" "$shim" \
    && FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-register.sh" watches > /dev/null; then
    printf 'armed: state/watches.check.sh\n'
    return 0
  fi
  rm -f -- "$tmp"
  fail "state/watches.check.sh could not be registered; the watcher will report it as rejected"
}

command_disarm() {
  keeper_only "turning the check off"
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-unregister.sh" watches || exit 1
}

case "$COMMAND" in
  -h|--help|help) usage; exit 0 ;;
  add|edit|hit|clear|list|retire) shift ;;
  check|arm|disarm) [ "$#" -eq 1 ] || bad_usage "$COMMAND takes no arguments" ;;
  *) usage >&2; exit 2 ;;
esac
command -v jq > /dev/null 2>&1 || { printf 'fm-watches: jq is not on PATH; nothing was compared\n'; exit 1; }
WORK=$(umask 077; mktemp -d "${TMPDIR:-/tmp}/fm-watches.XXXXXX") || {
  printf 'fm-watches: no temporary folder could be made\n'
  exit 1
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
RC=0
case "$COMMAND" in
  add) command_add "$@" ;;
  edit) command_edit "$@" ;;
  hit) command_hit "$@" ;;
  clear) command_clear "$@" ;;
  list) command_list "$@" ;;
  retire) command_retire "$@" ;;
  check) command_check ;;
  arm) command_arm ;;
  disarm) command_disarm ;;
esac || RC=$?
FINISHED=1
exit "$RC"

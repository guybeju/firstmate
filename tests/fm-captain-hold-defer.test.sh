#!/usr/bin/env bash
# Behavior coverage for deferred captain calls.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
command -v tasks-axi >/dev/null || { echo 'tasks-axi required' >&2; exit 1; }
TMP_ROOT=$(fm_test_tmproot fm-captain-defer)
home="$TMP_ROOT/home"
mkdir -p "$home/data" "$home/state" "$home/config" "$home/projects"
fm_test_tasks_toml "$home/.tasks.toml"
printf '## In flight\n\n## Queued\n\n## Done\n' > "$home/data/backlog.md"
run_hold() {
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_CONFIG_OVERRIDE="$home/config" "$ROOT/bin/fm-captain-hold.sh" "$@"
}
show_task() { (cd "$home" && tasks-axi show "$1" --full); }
run_hold hold later --title 'Review the change' --reason 'Review is pending' >/dev/null
printf 'later\tlater\tLater\tdefer\n' | run_hold answers --source test >/dev/null
run_hold open later || fail 'undated deferral closed its call'
show_task later | grep -F 'later' >/dev/null || fail 'deferral answer missing'
run_hold hold dated --title 'Review the other change' --reason 'Review is pending' >/dev/null
printf 'dated\tlater\tLater\tdefer\t2099-01-01\n' | run_hold answers --source test >/dev/null
run_hold open dated || fail 'dated deferral closed its call'
show_task dated | grep -F '2099-01-01' >/dev/null || fail 'deferral date missing'
pass 'deferred answers stay open and replay safely'
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_UNDATED_HOLD_AGE_DAYS=0 "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "later") | .hold_bucket == "deferred"' >/dev/null || fail 'undated deferral is not projected as deferred'
run_hold revisit later >/dev/null
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_UNDATED_HOLD_AGE_DAYS=9999 "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "later") | .hold_bucket == "live"' >/dev/null || fail 'revisit did not restore the live call'
run_hold revisit dated >/dev/null
show_task dated | grep -F '  hold_until: 2099-01-01' >/dev/null && fail 'revisit retained the old date'
pass 'deferred calls remain visible and can be revisited'
run_hold hold returning --title 'Review a third change' --reason 'Review is pending' >/dev/null
printf 'later\tlater\tLater\tdefer\n' | run_hold answers --source test >/dev/null 2>&1 \
  && fail 'a replay after a revisit was reported as recorded'
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_UNDATED_HOLD_AGE_DAYS=9999 "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "later") | .hold_bucket == "live"' >/dev/null || fail 'replayed deferral undid an explicit revisit'
pass 'replay survives revisit'
printf 'returning\tlater with date\tLater with date\tdefer\t2099-03-01\n' | run_hold answers --source test >/dev/null
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_NOW=2099-02-28T12:00:00Z "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "returning") | .hold_bucket == "dated"' >/dev/null || fail 'dated call was not deferred before the date'
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_NOW=2099-03-01T12:00:00Z "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "returning") | .hold_bucket == "live"' >/dev/null || fail 'dated call did not return when due'
run_hold revisit returning >/dev/null
run_hold revisit returning >/dev/null || fail 'revisit replay failed'
run_hold open returning || fail 'revisited call did not remain open'
pass 'dated call returns when due and revisit is idempotent'
FM_CAPTAIN_HOLD_NOW=2020-01-01T00:00:00Z run_hold hold ancient --title 'Review the change' --reason 'Review is pending' >/dev/null
printf 'ancient\tlater\tLater\tdefer\n' | run_hold answers --source test >/dev/null
run_hold revisit ancient >/dev/null
snapshot=$(FM_HOME="$home" "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "ancient") | .hold_bucket == "live"' >/dev/null || fail 'revisited old deferral did not return to the live call'
pass 'revisiting an old deferral returns it to the live call'
run_hold hold no-mode-later --title 'Review the change' --reason 'Review remains pending' >/dev/null
printf 'no-mode-later\tlater\tLater\n' | run_hold answers --source test >/dev/null || fail 'later answer without a mode was refused'
run_hold open no-mode-later || fail 'later answer without a mode closed its call'
snapshot=$(FM_HOME="$home" "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "no-mode-later") | .hold_bucket == "deferred"' >/dev/null || fail 'later answer without a mode was not deferred'
pass 'a later answer sent without a mode stays deferred'
run_hold hold release-later --title 'Review another change' --reason 'Review remains pending' >/dev/null
printf 'release-later\tlater\tLater\trelease\n' | run_hold answers --source test >/dev/null || fail 'release-mode later answer was refused'
run_hold open release-later || fail 'release-mode later answer released its call'
snapshot=$(FM_HOME="$home" "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "release-later") | .hold_bucket == "deferred"' >/dev/null || fail 'release-mode later answer was not deferred'
pass 'a release-mode later answer cannot release the hold'

# --- helpers for the cases below --------------------------------------------

REASON=$'Dispatch the sample work now?\n選項：go | wait'
OTHER_REASON=$'Pick the release window?\n選項：go | wait'

bucket_of() {  # <home> <task-id>
  FM_HOME="$1" FM_SNAPSHOT_UNDATED_HOLD_AGE_DAYS=9999 "$ROOT/bin/fm-fleet-snapshot.sh" --json \
    | jq -r --arg id "$2" '.backlog.records[] | select(.id == $id) | .hold_bucket'
}
hold_until_of() {  # <home> <task-id>
  (cd "$1" && tasks-axi show "$2" --full) | sed -n 's/^  hold_until: //p' | tr -d '"'
}
ask_in() {  # <home> <task-id> [hold args...]
  local ask_home=$1 ask_id=$2
  shift 2
  run_hold_in "$ask_home" hold "$ask_id" --title "Sample call $ask_id" --reason "$REASON" "$@" >/dev/null
}
run_hold_in() {  # <home> <command args...>
  local in_home=$1
  shift
  FM_HOME="$in_home" FM_STATE_OVERRIDE="$in_home/state" FM_DATA_OVERRIDE="$in_home/data" \
    FM_CONFIG_OVERRIDE="$in_home/config" "$ROOT/bin/fm-captain-hold.sh" "$@"
}
# Feed one answer line; prints the intake's output and returns its status.
feed() {  # <home> <task-id> <answer> <mode> <date> [answer-id]
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$2" "$3" "$3" "$4" "$5" "${6:-}" \
    | run_hold_in "$1" answers --source "the test channel"
}
expect_line() {  # <expected-first-line> <message> <feed args...>
  local expected=$1 message=$2 out
  shift 2
  out=$(feed "$@" 2>/dev/null || true)
  [ "$(printf '%s\n' "$out" | head -1)" = "$expected" ] \
    || fail "$message: expected '$expected', got '$out'"
}
assert_bucket() {  # <expected> <home> <task-id> <message>
  local got
  got=$(bucket_of "$2" "$3")
  [ "$got" = "$1" ] || fail "$4: expected $1, got $got"
}

# --- no command besides answers puts a call off ----------------------------

ask_in "$home" no-pending
printf 'an agent decided this\n' > "$home/words.txt"
before=$(show_task no-pending)
rc=0
run_hold pending no-pending --decision-file "$home/words.txt" --mode defer >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "pending was not refused as an unknown command (rc=$rc)"
[ "$(show_task no-pending)" = "$before" ] || fail 'the refused pending command changed the task'
assert_bucket live "$home" no-pending 'the refused pending command put the call off'
pass 'pending is an unknown command and changes nothing'

# --- one answer, its id, and what a resend may do ---------------------------

ask_in "$home" resend
expect_line 'recorded: resend' 'a first "wait" was not recorded' "$home" resend wait defer '' w-1
assert_bucket deferred "$home" resend 'a recorded deferral is not shown as deferred'
expect_line 'recorded: resend' 'a resend of the answer in force was not confirmed' "$home" resend wait defer '' w-1
run_hold revisit resend >/dev/null
expect_line 'skipped: resend (changed since this answer)' 'a resend after a revisit was applied again' \
  "$home" resend wait defer '' w-1
assert_bucket live "$home" resend 'a resend after a revisit deferred the call again'
expect_line 'recorded: resend' 'the same words under a new id were not applied' "$home" resend wait defer '' w-2
assert_bucket deferred "$home" resend 'the same words under a new id did not defer the call'
run_hold revisit resend >/dev/null
printf 'resend\twait\twait\tdefer\n' | run_hold answers --source "no-id channel" >/dev/null \
  || fail 'an answer without an id was not recorded'
run_hold revisit resend >/dev/null
out=$(printf 'resend\twait\twait\tdefer\n' | run_hold answers --source "no-id channel" || true)
[ "$(printf '%s\n' "$out" | head -1)" = 'skipped: resend (changed since this answer)' ] \
  || fail "a repeat without an id that is no longer in force was reported as recorded: $out"
assert_bucket live "$home" resend 'a repeat without an id deferred a revisited call'
pass 'a new answer id defers again and a resend after a revisit does not'

ask_in "$home" dates
for line in '2099-01-01 w-a' '2099-02-01 w-b' '2099-01-01 w-c'; do
  expect_line 'recorded: dates' "the answer $line was not recorded" "$home" dates wait defer ${line% *} ${line#* }
done
[ "$(hold_until_of "$home" dates)" = 2099-01-01 ] \
  || fail "going back to the first date with a new answer left $(hold_until_of "$home" dates)"
expect_line 'skipped: dates (changed since this answer)' 'a resend of a replaced date was confirmed' \
  "$home" dates wait defer 2099-02-01 w-b
[ "$(hold_until_of "$home" dates)" = 2099-01-01 ] || fail 'a resend of a replaced date changed the date'
pass 'each new answer sets its own date, and a resend of a replaced one is skipped'

expect_line 'skipped: dates (answer id w-c was already used for another answer)' \
  'an id reused for other words was confirmed' "$home" dates later defer '' w-c
expect_line 'skipped: dates (answer id w-c was already used for another answer)' \
  'an id reused for another date was confirmed' "$home" dates wait defer 2099-03-01 w-c
[ "$(hold_until_of "$home" dates)" = 2099-01-01 ] || fail 'a reused answer id changed the call'
pass 'an answer id used again for another answer is skipped'

ask_in "$home" ids
long_id=$(printf '%0128d' 0)
for bad in 'bad id' 'id;x' "${long_id}0"; do
  out=$(feed "$home" ids wait defer '' "$bad" || printf 'rc=%s\n' "$?")
  case "$out" in
    'refused: ids (answer id must be 1 to 128 characters from A-Z a-z 0-9 . _ -)'*'rc=1') : ;;
    *) fail "the answer id '$bad' was not refused: $out" ;;
  esac
done
assert_bucket live "$home" ids 'a refused answer id still deferred the call'
expect_line 'recorded: ids' 'a 128-character answer id was refused' "$home" ids wait defer '' "$long_id"
pass 'an answer id that cannot be written to the record is refused'

# --- a date that cannot bring the call back --------------------------------

ask_in "$home" past
today=$(date -u +%Y-%m-%d)
for day in 2020-01-01 "$today" 2099-02-30; do
  out=$(feed "$home" past wait defer "$day" "w-$day" || true)
  case "$out" in
    "skipped: past (the date must be later than today (UTC): $day)"*|"skipped: past (not a calendar date: $day)"*) : ;;
    *) fail "the date $day was not skipped with a reason: $out" ;;
  esac
done
assert_bucket live "$home" past 'a refused date still put the call off'
FM_CAPTAIN_HOLD_NOW=2098-12-30T00:00:00Z feed "$home" past wait defer 2099-01-01 w-late >/dev/null \
  || fail 'a date after today was refused'
out=$(FM_CAPTAIN_HOLD_NOW=2099-06-01T00:00:00Z feed "$home" past wait defer 2099-01-01 w-late || true)
[ "$(printf '%s\n' "$out" | head -1)" = 'skipped: past (its date has come; the call is open again)' ] \
  || fail "a late resend was judged by its date instead of by its id: $out"
pass 'a date that is not in the future is skipped, and a resend is recognised before its date'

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
# The seventh field is sent only when a question SHA-256 is given.
feed() {  # <home> <task-id> <answer> <mode> <date> [answer-id] [question-sha256]
  printf '%s\t%s\t%s\t%s\t%s\t%s%s\n' "$2" "$3" "$3" "$4" "$5" "${6:-}" "${7+$'\t'$7}" \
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
  expect_line 'recorded: dates' "the answer $line was not recorded" "$home" dates wait defer "${line% *}" "${line#* }"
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
expect_line 'skipped: dates (answer id w-c was already used for another answer)' \
  'an id reused to release the call was accepted' "$home" dates go release '' w-c
expect_line 'skipped: dates (answer id w-c was already used for another answer)' \
  'an id reused to close the call was accepted' "$home" dates go 'done' '' w-c
run_hold open dates || fail 'a reused answer id ended the call'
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

# --- one refused line does not stop the others ------------------------------

ask_in "$home" first-line
ask_in "$home" second-line
rc=0
out=$(printf '%s\twait\twait\tdefer\t%s\t%s\n' first-line 2020-01-01 w-1 second-line 2099-01-01 w-2 \
  | run_hold answers --source 'the test channel') || rc=$?
[ "$rc" = 1 ] || fail "an intake with a refused line exited $rc"
case "$out" in
  'skipped: first-line ('*$'\nrecorded: second-line\nanswers: closed=0 recorded=1 skipped=1') : ;;
  *) fail "a refused line stopped the next one: $out" ;;
esac
for lock in "$home/state/.control-first-line.lock" "$home/state/.control-second-line.lock"; do
  if [ -e "$lock" ] || [ -L "$lock" ]; then fail "a deferral left its task locked: $lock"; fi
done
pass 'a refused deferral lets the next line through and leaves no lock'

# --- what a repeated or changed hold does to a deferral --------------------

ask_in "$home" repeat --on-answer release
expect_line 'recorded: repeat' 'the deferral was not recorded' "$home" repeat wait defer '' w-1
run_hold hold repeat --reason "$REASON" --on-answer release \
  --option 'go=release' --option 'wait=later:14d' >/dev/null
assert_bucket deferred "$home" repeat 'repeating the same question brought the call back'
expect_line 'recorded: repeat' 'the answer in force was not confirmed after a repeated hold' \
  "$home" repeat wait defer '' w-1
run_hold revisit repeat >/dev/null || fail 'a deferral kept through a repeated hold could not be revisited'
assert_bucket live "$home" repeat 'revisit did not bring back a deferral kept through a repeated hold'
pass 'repeating the same question keeps its deferral'

# The default age limit, on calls first held years ago.
assert_old_call_live() {  # <task-id> <message>
  local got
  got=$(FM_HOME="$home" "$ROOT/bin/fm-fleet-snapshot.sh" --json \
    | jq -r --arg id "$1" '.backlog.records[] | select(.id == $id) | .hold_bucket')
  [ "$got" = live ] || fail "$2: expected live, got $got"
}
FM_CAPTAIN_HOLD_NOW=2020-01-01T00:00:00Z ask_in "$home" old-revisited --on-answer release
expect_line 'recorded: old-revisited' 'the deferral was not recorded' "$home" old-revisited wait defer '' w-1
run_hold revisit old-revisited >/dev/null
run_hold hold old-revisited --reason "$REASON" --on-answer close >/dev/null
assert_old_call_live old-revisited 'repeating the question aged a call the captain had just revisited'
pass 'repeating the question keeps a revisited call open'

ask_in "$home" new-question
expect_line 'recorded: new-question' 'the deferral was not recorded' "$home" new-question wait defer '' w-1
run_hold hold new-question --reason "$OTHER_REASON" >/dev/null
assert_bucket live "$home" new-question 'a different question started as deferred'
expect_line 'skipped: new-question (changed since this answer)' 'a late resend answered the new question' \
  "$home" new-question wait defer '' w-1
assert_bucket live "$home" new-question 'a late resend of the old answer deferred the new question'
expect_line 'recorded: new-question' 'the new question could not be put off' "$home" new-question wait defer '' w-2
assert_bucket deferred "$home" new-question 'the new question was not put off by its own answer'
FM_CAPTAIN_HOLD_NOW=2020-01-01T00:00:00Z ask_in "$home" old-question
expect_line 'recorded: old-question' 'the deferral was not recorded' "$home" old-question wait defer '' w-1
run_hold hold old-question --reason "$OTHER_REASON" >/dev/null
assert_old_call_live old-question 'a new question took the age of the one that was put off'
pass 'a different question is open until its own answer, and an old answer cannot put it off'

ask_in "$home" new-hold --on-answer release
expect_line 'recorded: new-hold' 'the deferral was not recorded' "$home" new-hold wait defer '' w-1
feed "$home" new-hold go release '' >/dev/null || fail 'go did not release the deferred call'
run_hold hold new-hold --reason "$REASON" >/dev/null
assert_bucket live "$home" new-hold 'a hold after a release started as deferred'
expect_line 'skipped: new-hold (changed since this answer)' 'a late resend answered the new hold' \
  "$home" new-hold wait defer '' w-1
assert_bucket live "$home" new-hold 'a late resend of the old answer deferred the new hold'
ask_in "$home" lifted
expect_line 'recorded: lifted' 'the deferral was not recorded' "$home" lifted wait defer '' w-1
(cd "$home" && tasks-axi unhold lifted >/dev/null)
run_hold hold lifted --reason "$REASON" >/dev/null
assert_bucket live "$home" lifted 'a hold lifted outside this script came back as deferred'
pass 'a new hold starts open, whatever its body held before'

# --- text in the body never puts a call off --------------------------------

STATE_TEXT='Captain action state: defer -'
(cd "$home" && tasks-axi add body-text 'Sample call body-text' --kind ship --repo sample --body "$STATE_TEXT" >/dev/null)
run_hold hold body-text --reason "$REASON" >/dev/null
assert_bucket live "$home" body-text 'body text put a new call off'
(cd "$home" && tasks-axi add raw-hold 'Sample call raw-hold' --kind ship --repo sample --body "$STATE_TEXT" >/dev/null \
  && tasks-axi hold raw-hold --reason 'Plain question?' --kind captain >/dev/null)
run_hold hold raw-hold --reason 'Plain question?' >/dev/null
assert_bucket live "$home" raw-hold 'body text put a call off when its first stamp was written'
ask_in "$home" note-text
run_hold bind note-source >/dev/null
printf 'note-text\n' | run_hold reconcile-requests --source-id note-source --source 'the test channel' >/dev/null
printf '%s\n' "$STATE_TEXT" > "$home/note.txt"
run_hold reconcile note note-text --note-file "$home/note.txt" >/dev/null
assert_bucket live "$home" note-text 'a reconcile note put the call off'
run_hold hold note-text --reason "$REASON" >/dev/null
assert_bucket live "$home" note-text 'a repeated hold after the note put the call off'
out=$(run_hold revisit note-text 2>&1 || true)
case "$out" in *'is not deferred'*) : ;; *) fail "revisit accepted a call that is not deferred: $out" ;; esac
assert_bucket live "$home" note-text 'revisit put the call off'
pass 'hold, revisit, reconcile and body text never put a call off'

# --- a deferral that lost its date -----------------------------------------

ask_in "$home" lost-date
expect_line 'recorded: lost-date' 'the dated deferral was not recorded' "$home" lost-date wait defer 2099-01-01 w-1
run_hold hold lost-date --reason "$REASON" >/dev/null
assert_bucket live "$home" lost-date 'a repeated hold without the date left the call put off for ever'
expect_line 'skipped: lost-date (changed since this answer)' 'a resend claimed a date the call no longer has' \
  "$home" lost-date wait defer 2099-01-01 w-1
FM_CAPTAIN_HOLD_NOW=2020-01-01T00:00:00Z ask_in "$home" old-lost-date
expect_line 'recorded: old-lost-date' 'the dated deferral was not recorded' \
  "$home" old-lost-date wait defer 2099-01-01 w-1
run_hold hold old-lost-date --reason "$REASON" >/dev/null
assert_old_call_live old-lost-date 'a call that lost its date aged out of sight'
pass 'a deferral that lost its date is open again'

# --- an answer that names the question it answered -------------------------

CHANGED='the question changed since this answer'
sha_of() {  # <text>: its SHA-256, over exactly these bytes
  if command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$1" | sha256sum | cut -d' ' -f1
  else
    printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1
  fi
}
# The SHA-256 of the question as a board reads it: the snapshot's decoded
# hold reason, every byte of it.
asked_sha() {  # <home> <task-id>
  local question
  question=$(FM_HOME="$1" "$ROOT/bin/fm-fleet-snapshot.sh" --json \
    | jq -j --arg id "$2" '.backlog.records[] | select(.id == $id) | .hold_reason'; printf .)
  sha_of "${question%.}"
}

old_sha=$(sha_of "$REASON")
for mode in 'done' release defer; do
  ask_in "$home" "asked-$mode"
  run_hold hold "asked-$mode" --reason "$OTHER_REASON" >/dev/null
  before=$(show_task "asked-$mode")
  if [ "$mode" = defer ]; then day=2099-01-01 answer_id=w-1; else day='' answer_id=''; fi
  expect_line "skipped: asked-$mode ($CHANGED)" "a $mode answer to the old question was applied" \
    "$home" "asked-$mode" go "$mode" "$day" "$answer_id" "$old_sha"
  [ "$(show_task "asked-$mode")" = "$before" ] || fail "a $mode answer to the old question changed the task"
  assert_bucket live "$home" "asked-$mode" "a $mode answer to the old question moved the call"
done
pass 'an answer to a question that changed since is applied by no mode'

ask_in "$home" no-sha
run_hold hold no-sha --reason "$OTHER_REASON" >/dev/null
expect_line 'closed: no-sha' 'an answer without a question SHA-256 is not applied as before' "$home" no-sha go 'done' ''
pass 'an answer without a question SHA-256 is applied as before'

ask_in "$home" bad-sha
for bad in '' "$(printf '%064d' 0 | tr 0 A)" abc "${old_sha}0" "$old_sha"$'\t'extra; do
  out=$(feed "$home" bad-sha go 'done' '' '' "$bad" || printf 'rc=%s\n' "$?")
  case "$out" in
    'refused: bad-sha (question sha256 must be 64 lowercase hexadecimal characters)'*'rc=1') : ;;
    *) fail "the question SHA-256 '$bad' was not refused: $out" ;;
  esac
done
run_hold open bad-sha || fail 'a refused question SHA-256 closed the call'
pass 'a question SHA-256 that is not 64 lowercase hexadecimal characters is refused'

# Every byte counts, line breaks at the end included, in every encoding a
# hold reason is stored in.
long=$(printf '這一段說明很長，用來超過摘要的上限。%.0s' $(seq 30))
exact_case() {  # <task-id> <reason> <mode> <expected-line>
  local sha day='' answer_id=''
  ask_in "$home" "$1" --reason "$2"
  sha=$(asked_sha "$home" "$1")
  [ "$sha" = "$(sha_of "$2")" ] || fail "the board does not read the question of $1 byte for byte"
  [ "$3" != defer ] || { day=2099-01-01; answer_id="w-$1"; }
  expect_line "$4" "the answer to the question of $1, as the board read it, was not applied" \
    "$home" "$1" go "$3" "$day" "$answer_id" "$sha"
}
exact_case bytes-lines $'要合併嗎？（第一批）\n說明第二行\n選項：合併 | 先不要' 'done' 'closed: bytes-lines'
breaks=$'Ends with two line breaks?\n\n'
exact_case bytes-breaks "$breaks" defer 'recorded: bytes-breaks'
exact_case bytes-long "$long"$'\n第二行 (long)\n選項：是 | 否' release 'closed: bytes-long'
plain='Plain question, not encoded? 選項：是 | 否'
(cd "$home" && tasks-axi add bytes-plain 'Sample call bytes-plain' --kind ship --repo sample >/dev/null \
  && tasks-axi hold bytes-plain --reason "$plain" --kind captain >/dev/null)
[ "$(asked_sha "$home" bytes-plain)" = "$(sha_of "$plain")" ] || fail 'the board does not read a plain reason byte for byte'
expect_line 'closed: bytes-plain' 'the answer to a plain reason was not applied' \
  "$home" bytes-plain go 'done' '' '' "$(sha_of "$plain")"
pass 'the question SHA-256 is taken over the question exactly as the board reads it'

# A call put off keeps its question, byte for byte: through a resend, a
# revisit and a date that has come, the answer to it still applies.
expect_line 'recorded: bytes-breaks' 'a resend of the deferral was not confirmed' \
  "$home" bytes-breaks go defer 2099-01-01 w-bytes-breaks "$(sha_of "$breaks")"
run_hold revisit bytes-breaks >/dev/null
[ "$(asked_sha "$home" bytes-breaks)" = "$(sha_of "$breaks")" ] || fail 'a revisit changed the question the board reads'
expect_line 'closed: bytes-breaks' 'the answer to a revisited question was not applied' \
  "$home" bytes-breaks yes 'done' '' '' "$(sha_of "$breaks")"
ask_in "$home" bytes-due --reason "$breaks"
expect_line 'recorded: bytes-due' 'the deferral was not recorded' \
  "$home" bytes-due wait defer 2099-01-01 w-due "$(sha_of "$breaks")"
[ "$(FM_SNAPSHOT_NOW=2099-06-01T00:00:00Z asked_sha "$home" bytes-due)" = "$(sha_of "$breaks")" ] \
  || fail 'a date that has come changed the question the board reads'
FM_CAPTAIN_HOLD_NOW=2099-06-01T00:00:00Z expect_line 'closed: bytes-due' \
  'the answer to a question whose date has come was not applied' \
  "$home" bytes-due yes 'done' '' '' "$(sha_of "$breaks")"
pass 'a call put off keeps its question for the answer through a resend, a revisit and its date'

for mode in 'done' release; do
  ask_in "$home" "replay-$mode"
  sha=$(asked_sha "$home" "replay-$mode")
  expect_line "closed: replay-$mode" "the $mode answer was not applied" "$home" "replay-$mode" go "$mode" '' '' "$sha"
  expect_line "closed: replay-$mode" "a resend of the applied $mode answer was not confirmed" \
    "$home" "replay-$mode" go "$mode" '' '' "$sha"
done
pass 'a resend of an applied close or release is confirmed before its question is compared'

ask_in "$home" rehold
sha=$(asked_sha "$home" rehold)
expect_line 'closed: rehold' 'the release was not applied' "$home" rehold go release '' '' "$sha"
run_hold hold rehold --reason "$OTHER_REASON" >/dev/null
expect_line "skipped: rehold ($CHANGED)" 'a resent release answered the question asked since' \
  "$home" rehold go release '' '' "$sha"
run_hold open rehold || fail 'a resent release released the question asked since'
pass 'a resent release does not release a new question on the same task'

ask_in "$home" raw-swap
sha=$(asked_sha "$home" raw-swap)
expect_line 'recorded: raw-swap' 'the deferral was not recorded' "$home" raw-swap wait defer '' w-1 "$sha"
expect_line 'recorded: raw-swap' 'a resend of the answer in force was not confirmed' \
  "$home" raw-swap wait defer '' w-1 "$sha"
(cd "$home" && tasks-axi hold raw-swap --reason 'Some other question?' --kind captain >/dev/null)
expect_line 'skipped: raw-swap (changed since this answer)' 'a resend confirmed a question replaced outside hold' \
  "$home" raw-swap wait defer '' w-1 "$sha"
pass 'a resent deferral is recorded only while its question is still asked'

ask_in "$home" direct
printf 'go\n' > "$home/direct.txt"
before=$(show_task direct)
rc=0
out=$(run_hold answer direct --decision-file "$home/direct.txt" --question-sha256 "$(sha_of "$OTHER_REASON")" 2>&1) \
  || rc=$?
[ "$rc" = 1 ] && [ "$out" = "fm-captain-hold: $CHANGED" ] \
  || fail "answer applied an answer to another question (rc=$rc): $out"
[ "$(show_task direct)" = "$before" ] || fail 'a refused answer to another question changed the task'
rc=0
out=$(run_hold answer direct --decision-file "$home/direct.txt" --question-sha256 "${old_sha^^}" 2>&1) || rc=$?
[ "$rc" = 1 ] && [ "$out" = 'fm-captain-hold: --question-sha256 must be 64 lowercase hexadecimal characters' ] \
  || fail "answer took a malformed question SHA-256 (rc=$rc): $out"
[ "$(show_task direct)" = "$before" ] || fail 'a malformed question SHA-256 changed the task'
run_hold answer direct --decision-file "$home/direct.txt" --question-sha256 "$(asked_sha "$home" direct)" >/dev/null \
  || fail 'answer refused the answer to the question asked now'
pass 'answer compares the question itself, under the task lock'

# A call closed outside this script still gets its answer recorded, but only
# the answer to the question it asked.
ask_in "$home" closed-outside
(cd "$home" && tasks-axi "done" closed-outside >/dev/null)
printf 'go\n' > "$home/closed-outside.txt"
before=$(show_task closed-outside)
rc=0
out=$(run_hold answer closed-outside --decision-file "$home/closed-outside.txt" \
  --question-sha256 "$(sha_of "$OTHER_REASON")" 2>&1) || rc=$?
[ "$rc" = 1 ] && [ "$out" = "fm-captain-hold: $CHANGED" ] \
  || fail "answer recorded an answer to another question on a closed call (rc=$rc): $out"
[ "$(show_task closed-outside)" = "$before" ] || fail 'a refused answer changed the closed call'
run_hold answer closed-outside --decision-file "$home/closed-outside.txt" --question-sha256 "$old_sha" >/dev/null \
  || fail 'answer refused to record the answer to the question the closed call asked'
case "$(show_task closed-outside)" in
  *'Resolution mode: repaired'*) : ;;
  *) fail 'the answer to a call closed outside this script was not recorded' ;;
esac
pass 'a call closed outside this script records only the answer to its own question'

ask_in "$home" trailing
expect_line 'recorded: trailing' 'the deferral was not recorded' "$home" trailing wait defer '' w-1
run_hold hold trailing --reason "$REASON"$'\n' >/dev/null
assert_bucket live "$home" trailing 'a question that gained a line break kept the deferral of the old one'
pass 'hold tells the same question by the same bytes'

# --- a second mate tells its parent home -----------------------------------

parent="$TMP_ROOT/parent-home"
mate="$TMP_ROOT/mate-home"
for dir in "$parent" "$mate"; do
  mkdir -p "$dir/data" "$dir/state" "$dir/config" "$dir/projects"
  fm_test_tasks_toml "$dir/.tasks.toml"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$dir/data/backlog.md"
done
printf 'sample-mate\n' > "$mate/.fm-secondmate-home"
printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" > "$mate/.fm-secondmate-parent"
channel="$parent/state/sample-mate.status"
parent_line() {  # <nth-last>
  grep -F '[key=captain-hold-mate-call-1]' "$channel" | tail -n "$1" | head -1 | sed -E 's/ \[at=[0-9]+\]//'
}
parent_count() { grep -cF '[key=captain-hold-mate-call-1]' "$channel" || true; }
ask_in "$mate" mate-call
live_line=$(parent_line 1)
expect_line 'recorded: mate-call' 'the mate deferral was not recorded' "$mate" mate-call wait defer '' w-1
[ "$(parent_line 1)" = 'needs-decision [key=captain-hold-mate-call-1]: captain hold mate-call: deferred with no date through the test channel: wait' ] \
  || fail "the parent did not hear of the undated deferral: $(cat "$channel")"
[ "$(parent_count)" = 2 ] || fail "the deferral wrote more than one parent line: $(cat "$channel")"
feed "$mate" mate-call wait defer '' w-1 >/dev/null || fail 'the resend was not confirmed'
[ "$(parent_count)" = 2 ] || fail "a resend wrote another parent line: $(cat "$channel")"
run_hold_in "$mate" revisit mate-call >/dev/null
[ "$(parent_line 1)" = "$live_line" ] || fail "revisit did not tell the parent the call is open: $(cat "$channel")"
expect_line 'recorded: mate-call' 'the repeated deferral was not recorded' "$mate" mate-call wait defer '' w-2
[ "$(parent_count)" = 4 ] || fail "the same deferral after a revisit did not reach the parent: $(cat "$channel")"
expect_line 'recorded: mate-call' 'the dated deferral was not recorded' "$mate" mate-call wait defer 2099-01-01 w-3
[ "$(parent_line 1)" = 'needs-decision [key=captain-hold-mate-call-1] [until=2099-01-01]: captain hold mate-call: deferred until 2099-01-01 through the test channel: wait' ] \
  || fail "the parent did not hear the date of the deferral: $(cat "$channel")"
grep -F 'resolved [key=captain-hold-mate-call-1]' "$channel" >/dev/null && fail "a deferral closed the call in the parent: $(cat "$channel")"
pass 'a second mate tells its parent home of each deferral and each return, and never closes the call'

# --- each answer sent from chat is a new answer ----------------------------

fakebin=$(fm_fakebin "$home")
fm_fake_exit0 "$fakebin" treehouse no-mistakes gh gh-axi
cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  display-message)
    case "$*" in *cursor_y*) printf '1\n' ;; *) printf 'fakepane\n' ;; esac ;;
  capture-pane) printf '╭────╮\n│    │\n╰────╯\n' ;;
esac
SH
chmod +x "$fakebin/tmux"
fm_write_meta "$home/state/chat-worker.meta" "window=firstmate:fm-chat-worker" \
  "worktree=$home/projects/missing-chat-worker" "project=$home/projects/sample" \
  "harness=codex" "kind=ship" "mode=ship" "spawn_gen=fixture-chat-worker"
send_later() {
  env PATH="$fakebin:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" chat-worker --resolve-key chat-call later >/dev/null 2>&1
}
ask_in "$home" chat-call --origin chat-worker
send_later || fail 'a "later" sent from chat was refused'
assert_bucket deferred "$home" chat-call 'a "later" sent from chat did not put the call off'
run_hold revisit chat-call >/dev/null
send_later || fail 'a second "later" from chat was taken for a resend'
assert_bucket deferred "$home" chat-call 'a second "later" from chat did not put the call off again'
pass 'the same answer sent from chat twice is two answers'

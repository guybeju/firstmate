#!/usr/bin/env bash
# Tests for the attended-only release of a captain hold (bin/fm-captain-hold.sh)
# when the home has a parent: `answer --release`, a `release` line at the answer
# intake, and a release policy are refused while the captain is away in the top
# home, or when that cannot be known, and a closing answer is not.
#
# Every home here is a throwaway directory and every forge command is a fake.
# With names as arguments, only those test functions run.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

HOLD="$ROOT/bin/fm-captain-hold.sh"
TASK=sample-widget
PR_URL=https://github.com/o/r/pull/8
DAY_ONE=2026-09-16T08:00:00Z
TMP_ROOT=$(fm_test_tmproot fm-captain-hold-top-home)
command -v tasks-axi >/dev/null 2>&1 || fail "these tests hold real backlog tasks, and tasks-axi was not found"
command -v jq >/dev/null 2>&1 || fail "these tests read policies with the real jq, which was not found"

# The digest fake moves a file named away-after-digest into the top home's state
# as its away record: the captain leaves after the first read of the posture.
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN" "$TMP_ROOT/root/bin"
cat > "$FAKEBIN/shasum" <<'SH'
#!/usr/bin/env bash
[ ! -f "$FM_TEST_CASE/away-after-digest" ] \
  || mv "$FM_TEST_CASE/away-after-digest" "$FM_TEST_CASE/main/state/.afk-contract"
[ -z "$FM_TEST_SHASUM" ] || exec "$FM_TEST_SHASUM" "$@"
exec sha256sum
SH
printf '#!/bin/sh\nexit 1\n' > "$FAKEBIN/tmux"
printf '#!/bin/sh\nexit 1\n' > "$FAKEBIN/gh"
printf '#!/bin/sh\nexit 0\n' > "$FAKEBIN/no-mistakes"
printf '#!/bin/sh\nexit 0\n' > "$TMP_ROOT/root/bin/fm-guard.sh"
FM_TEST_SHASUM=$(command -v shasum || true)
export FM_TEST_SHASUM
chmod +x "$FAKEBIN"/* "$TMP_ROOT/root/bin/fm-guard.sh"

# in_home <home> <command> [args...]
in_home() {
  local home=$1
  shift
  PATH="$FAKEBIN:$PATH" FM_TEST_CASE="$CASE" FM_HOME="$home" FM_ROOT_OVERRIDE="$TMP_ROOT/root" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    FM_CONTRIBUTIONS_NOW="$DAY_ONE" FM_CAPTAIN_HOLD_NOW="${NOW:-$DAY_ONE}" "$@"
}

# One home is prepared through the real commands and copied for every case: a
# held task, and a policy that releases it because its PR merged.
CASE="$TMP_ROOT"
PREPARED="$TMP_ROOT/prepared"
mkdir -p "$PREPARED/state" "$PREPARED/data/$TASK" "$PREPARED/config"
fm_test_tasks_toml "$PREPARED/.tasks.toml"
printf '%s\n' '## In flight' '' '## Queued' '' '## Done' > "$PREPARED/data/backlog.md"
: > "$PREPARED/config/hold-pr-settle"
in_home "$PREPARED" "$HOLD" hold "$TASK" --title 'Ship the sample widget' \
  --reason 'captain go needed before shipping' --repo sample >/dev/null \
  || fail "could not hold the task of the prepared home"
in_home "$PREPARED" "$HOLD" pr-policy "$TASK" "$PR_URL" merged release >/dev/null \
  || fail "could not declare the policy of the prepared home"
jq -n --arg task "$TASK" --arg url "$PR_URL" --arg at "$DAY_ONE" '
  {schema:"fm-contributions.v1",task:$task,records:[{url:$url,kind:"pr",checked_at:$at,error:null,
    pending:[],seen:[],verdict:null,observation:{head:("a" * 40),state:"merged",draft:false,
      mergeable:"mergeable",review_decision:"APPROVED",can_merge:false,checks:[],reviews:[],events:[]}}]}' \
  > "$PREPARED/data/$TASK/contributions.json"

make_home() {  # <home>
  mkdir -p "$1/state" "$1/data" "$1/config"
  cp "$PREPARED/.tasks.toml" "$1/.tasks.toml"
  cp "$PREPARED/data/backlog.md" "$1/data/backlog.md"
}

# bind_home <home> <parent-home>, or bind_home <home> remote.
bind_home() {
  local home=$1 parent=$2
  printf 'sample-mate\n' > "$home/.fm-secondmate-home"
  if [ "$parent" = remote ]; then
    printf 'schema=fm-secondmate-parent.v1\nroute=remote\nparent_host=farbox\n'
  else
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent"
  fi > "$home/.fm-secondmate-parent"
}

# make_case <name>: a main home and one secondmate home below it.
make_case() {
  CASE="$TMP_ROOT/$1"
  MAIN="$CASE/main"
  MATE="$CASE/mate"
  make_home "$MAIN"
  make_home "$MATE"
  bind_home "$MATE" "$MAIN"
}

make_leaf() {
  LEAF="$CASE/leaf"
  make_home "$LEAF"
  bind_home "$LEAF" "$MATE"
}

add_policy() {  # <home>
  : > "$1/config/hold-pr-settle"
  cp -R "$PREPARED/data/$TASK" "$1/data/$TASK"
}

leave_home() {  # <home>
  FM_HOME="$1" "$ROOT/bin/fm-afk-contract.sh" enter --words 'watch the fleet' >/dev/null \
    || fail "could not write the away record of $1"
}

return_home() {  # <home>
  FM_HOME="$1" "$ROOT/bin/fm-afk-contract.sh" archive >/dev/null \
    || fail "could not archive the away record of $1"
}

# spoil <folder> <file-name> <damage>: put something that must not be believed
# in the file's place. The link leads to content that says quiet.
spoil() {
  local path="$1/$2"
  case "$3" in
    garbage) printf 'not-a-contract\n' > "$path" ;;
    dangling-link) ln -s "$CASE/nowhere" "$path" ;;
    link-to-quiet)
      if [ "$2" = .afk ]; then
        printf 'quiet\n' > "$path"
      else
        FM_AFK_MODE=quiet leave_home "${1%/state}"
      fi
      mv "$path" "$CASE/quiet$2"
      ln -s "$CASE/quiet$2" "$path"
      ;;
    folder) mkdir "$path" ;;
    *) fail "spoil: unknown damage '$3'" ;;
  esac
}

# run_command_release <home>: the captain's word through `answer --release`.
run_command_release() {
  printf 'Ship it.\n' > "$CASE/go.txt"
  RC=0
  in_home "$1" "$HOLD" answer "$TASK" --release --decision-file "$CASE/go.txt" \
    > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
}

# run_intake_release <home>: the same word as one line at the answer intake.
run_intake_release() {
  RC=0
  printf '%s\tgo\t\trelease\n' "$TASK" | in_home "$1" "$HOLD" answers --source 'board card' \
    > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
}

run_settle() {  # <home>
  RC=0
  in_home "$1" "$HOLD" settle-pr "$TASK" "$PR_URL" > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
}

assert_untouched() {  # <home> <what>
  cmp -s "$PREPARED/data/backlog.md" "$1/data/backlog.md" || fail "$2: the held task changed"
}

assert_released() {  # <home> <what>
  local open=0
  expect_code 0 "$RC" "$2: the release should succeed: $(cat "$CASE/stdout" "$CASE/stderr")"
  in_home "$1" "$HOLD" open "$TASK" || open=$?
  expect_code 1 "$open" "$2: the hold is still there"
}

# assert_command_refused <home> <what> <reason>
assert_command_refused() {
  run_command_release "$1"
  [ "$RC" -ne 0 ] || fail "$2: answer --release succeeded"
  assert_grep "$3" "$CASE/stderr" "$2: the refusal did not say why: $(cat "$CASE/stderr")"
  assert_grep "attended session" "$CASE/stderr" "$2: the refusal did not name the attended session"
  assert_untouched "$1" "$2, command"
}

# assert_refused <home> <what> <reason>: refused by the command, and by the
# intake as one `refused: <task> (<reason>)` line.
assert_refused() {
  local line
  assert_command_refused "$1" "$2" "$3"
  run_intake_release "$1"
  [ "$RC" -ne 0 ] || fail "$2: the intake released the hold"
  line=$(sed -n 1p "$CASE/stdout")
  case "$line" in
    "refused: $TASK ("*"$3"*")") ;;
    *) fail "$2: the intake's line is not a refusal with the reason: $line" ;;
  esac
  assert_untouched "$1" "$2, intake"
}

test_top_away_record_refuses() {
  make_case top-away-record
  make_leaf
  leave_home "$MAIN"
  assert_refused "$MATE" "top away" "the away-posture record of the top home $MAIN exists"
  assert_refused "$LEAF" "top away, two levels up" "the away-posture record of the top home $MAIN exists"
  pass "a release is refused while the captain is away in the top home, one level up or two"
}

test_top_away_flag_refuses() {
  make_case top-away-flag
  printf 'away\n' > "$MAIN/state/.afk"
  assert_refused "$MATE" "top flag" "the away flag of the top home $MAIN exists"
  printf '1790000000\n' > "$MAIN/state/.afk"
  assert_refused "$MATE" "top flag without a mode" "the away flag of the top home $MAIN exists"
  pass "a release is refused while only the away flag stands in the top home"
}

# The captain leaves after the first read, so only the read under the lock can
# refuse.
test_top_home_is_read_again_under_the_lock() {
  make_case leaves-before-the-lock
  leave_home "$MAIN"
  mv "$MAIN/state/.afk-contract" "$CASE/away-after-digest"
  assert_command_refused "$MATE" "leaves before the lock" \
    "the away-posture record of the top home $MAIN exists"
  assert_present "$MAIN/state/.afk-contract" "the decision was never read, so the first read refused"
  pass "a captain who leaves the top home between the two reads is seen"
}

test_top_present_or_quiet_releases() {
  make_case top-present
  run_command_release "$MATE"
  assert_released "$MATE" "top present, command"
  make_leaf
  run_intake_release "$LEAF"
  assert_released "$LEAF" "top present, intake"

  make_case top-quiet
  FM_AFK_MODE=quiet leave_home "$MAIN"
  printf 'quiet\n' > "$MAIN/state/.afk"
  run_command_release "$MATE"
  assert_released "$MATE" "top quiet"
  pass "a release goes on while the captain is present in the top home, quiet mode included"
}

test_unreadable_top_record_refuses() {
  local damage
  for damage in garbage dangling-link link-to-quiet folder; do
    make_case "top-record-$damage"
    spoil "$MAIN/state" .afk-contract "$damage"
    assert_refused "$MATE" "top record $damage" \
      "cannot be known because the away-posture record of the top home $MAIN cannot be read"
  done
  pass "a top home's record that is damaged, a link, or no regular file refuses"
}

test_top_flag_that_is_no_regular_file_refuses() {
  local damage
  for damage in dangling-link link-to-quiet folder; do
    make_case "top-flag-$damage"
    spoil "$MAIN/state" .afk "$damage"
    assert_refused "$MATE" "top flag $damage" \
      "cannot be known because the away flag of the top home $MAIN is not a regular file"
  done
  pass "a top home's away flag that is a link or no regular file refuses"
}

test_unreadable_top_state_folder_refuses() {
  local reason
  make_case top-state-missing
  reason="cannot be known because the away-posture record of the top home $MAIN cannot be read"
  mv "$MAIN/state" "$MAIN/state-elsewhere"
  assert_refused "$MATE" "top state missing" "$reason"
  mv "$MAIN/state-elsewhere" "$MAIN/state"
  # Root reads through any mode, so the closed folder has nothing to show there.
  if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$MAIN/state"
    run_command_release "$MATE"
    chmod 755 "$MAIN/state"
    [ "$RC" -ne 0 ] || fail "top state closed: answer --release succeeded"
    assert_grep "$reason" "$CASE/stderr" "top state closed: the refusal did not say why"
    assert_untouched "$MATE" "top state closed"
  fi
  pass "a top home whose state folder is missing or closed refuses"
}

test_broken_parent_binding_refuses() {
  local broken binding
  make_case parent-binding-broken
  binding="$MATE/.fm-secondmate-parent"
  broken="cannot be known because the parent binding of $MATE does not lead to a top home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\n' > "$binding"
  assert_refused "$MATE" "binding without a home" "$broken"
  assert_grep "secondmate provisioning" "$CASE/stdout" "the refusal did not say how a binding is repaired"
  printf 'schema=fm-secondmate-parent.v1\nroute=elsewhere\n' > "$binding"
  assert_refused "$MATE" "binding with an unknown route" "$broken"
  printf 'route=remote\nparent_host=farbox\n' > "$binding"
  assert_refused "$MATE" "remote binding without a schema" "$broken"
  bind_home "$MATE" "$CASE/no-such-home"
  assert_refused "$MATE" "parent home gone" "$broken"
  bind_home "$MATE" remote
  mv "$binding" "$CASE/linked-binding"
  ln -s "$CASE/linked-binding" "$binding"
  assert_refused "$MATE" "binding is a link" "$broken"
  mv "$binding" "$CASE/binding-lost"
  assert_refused "$MATE" "binding missing" \
    "cannot be known because the secondmate home $MATE has no parent binding"
  pass "a parent binding that is broken, leads nowhere, or is missing refuses"
}

test_parent_on_another_machine_releases() {
  make_case parent-remote
  bind_home "$MATE" remote
  make_leaf
  run_command_release "$MATE"
  assert_released "$MATE" "remote parent, command"
  run_intake_release "$LEAF"
  assert_released "$LEAF" "remote grandparent, intake"
  pass "a home whose parent is on another machine releases as before, one level up or two"
}

test_parent_on_another_machine_does_not_hide_what_is_here() {
  make_case parent-remote-away
  bind_home "$MATE" remote
  make_leaf
  leave_home "$MATE"
  assert_refused "$MATE" "remote parent, away here" "the away-posture record exists"
  assert_refused "$LEAF" "remote grandparent, local top away" \
    "the away-posture record of the top home $MATE exists"
  return_home "$MATE"
  printf 'away\n' > "$MATE/state/.afk"
  assert_refused "$MATE" "remote parent, flag here" "the away flag exists"
  assert_refused "$LEAF" "remote grandparent, flag in the local top" \
    "the away flag of the top home $MATE exists"
  mv "$MATE/state/.afk" "$CASE/flag-gone"
  spoil "$MATE/state" .afk-contract garbage
  assert_refused "$MATE" "remote parent, damaged here" "the away-posture record cannot be read"
  assert_refused "$LEAF" "remote grandparent, local top damaged" \
    "the away-posture record of the top home $MATE cannot be read"
  pass "away or damaged on this machine refuses, also below a parent on another machine"
}

# captain_present <home>: prints the exit status, the result, and the reason.
captain_present() {
  FM_HOME="$1" bash -c '
    . "$1/bin/fm-afk-contract.sh"
    status=0
    fm_afk_contract_captain_present "$2" "$2/state" || status=$?
    printf "%s %s %s\n" "$status" "$FM_AFK_CONTRACT_PRESENCE" "$FM_AFK_CONTRACT_PRESENCE_REASON"
  ' _ "$ROOT" "$1"
}

test_remote_is_not_present() {
  make_case remote-result
  assert_equals "0 present " "$(captain_present "$MATE")" "a present captain"
  bind_home "$MATE" remote
  make_leaf
  assert_equals "1 remote the parent home of $MATE is on another machine" "$(captain_present "$MATE")" \
    "a remote parent"
  assert_equals "1 remote the parent home of $MATE is on another machine" "$(captain_present "$LEAF")" \
    "a remote grandparent"
  pass "a parent on another machine is its own result and never exit status 0"
}

# release_with_result <result>: a release whose posture answer is exit status 1
# with that result, from a copy of bin/ in which only that function differs.
release_with_result() {
  local bin="$CASE/bin-$1"
  mkdir "$bin"
  ln -s "$ROOT"/bin/* "$bin/"
  mv "$bin/fm-afk-contract.sh" "$bin/real-afk-contract.sh"
  cat > "$bin/fm-afk-contract.sh" <<SH
. "$ROOT/bin/fm-afk-contract.sh"
fm_afk_contract_captain_present() {
  FM_AFK_CONTRACT_PRESENCE=$1
  FM_AFK_CONTRACT_PRESENCE_REASON='of a new result'
  FM_AFK_CONTRACT_TOP_HOME=\$1
  return 1
}
SH
  HOLD="$bin/fm-captain-hold.sh" run_command_release "$MAIN"
}

test_only_known_results_release() {
  local result
  make_case new-result
  for result in brand-new present; do
    release_with_result "$result"
    [ "$RC" -ne 0 ] || fail "exit status 1 with the result '$result' released the hold"
    assert_grep "cannot be known because of a new result" "$CASE/stderr" "$result: the refusal did not say why"
    assert_untouched "$MAIN" "result $result"
  done
  release_with_result remote
  assert_released "$MAIN" "result remote"
  pass "exit status 1 releases only with the result remote, and a result nobody knows refuses"
}

test_closing_answer_goes_on_while_top_is_away() {
  make_case closing-answer
  leave_home "$MAIN"
  printf 'away\n' > "$MAIN/state/.afk"
  printf '%s\tno\t\tdone\n' "$TASK" | in_home "$MATE" "$HOLD" answers --source 'board card' \
    > "$CASE/stdout" 2> "$CASE/stderr" || fail "the closing answer was refused: $(cat "$CASE/stdout" "$CASE/stderr")"
  assert_equals "closed: $TASK" "$(sed -n 1p "$CASE/stdout")" "the closing answer"
  pass "a closing answer does not depend on the captain being present in the top home"
}

test_main_home_reads_only_itself() {
  make_case main-itself
  leave_home "$MATE"
  run_command_release "$MAIN"
  assert_released "$MAIN" "main home, mate away"

  make_case main-itself-away
  leave_home "$MAIN"
  assert_refused "$MAIN" "main home away" "the away-posture record exists"
  return_home "$MAIN"
  printf 'away\n' > "$MAIN/state/.afk"
  assert_refused "$MAIN" "main home flag" "the away flag exists"
  printf 'quiet\n' > "$MAIN/state/.afk"
  run_command_release "$MAIN"
  assert_released "$MAIN" "main home quiet"
  pass "a home without a parent answers from its own record and flag alone"
}

test_own_files_that_are_no_regular_file_refuse() {
  local damage
  for damage in dangling-link link-to-quiet folder; do
    make_case "own-flag-$damage"
    spoil "$MAIN/state" .afk "$damage"
    assert_refused "$MAIN" "own flag $damage" "cannot be known because the away flag is not a regular file"
    make_case "own-record-$damage"
    spoil "$MAIN/state" .afk-contract "$damage"
    assert_refused "$MAIN" "own record $damage" \
      "cannot be known because the away-posture record cannot be read"
  done
  pass "the main home's own flag and record refuse when they are a link or no regular file"
}

# folder_listing <folder>: the folder itself and its entries with their times. A
# lock taken and released in it changes the folder's own time.
folder_listing() {
  ls -lad --time-style=full-iso "$1" "$1"/* "$1"/.[!.]* 2>/dev/null \
    || ls -ladT "$1" "$1"/* "$1"/.[!.]*
}

test_top_home_is_only_read() {
  local before
  make_case top-only-read
  leave_home "$MAIN"
  before=$(folder_listing "$MAIN/state")
  assert_contains "$before" .afk-contract "the listing does not show the record"
  assert_refused "$MATE" "top only read" "of the top home $MAIN exists"
  assert_equals "$before" "$(folder_listing "$MAIN/state")" "a refusal changed the top home's state folder"
  pass "the top home's state folder is unchanged after a refusal"
}

# assert_one_clean_line <what>: the intake's refusal is its first line and the
# summary its second, with no control character in either.
assert_one_clean_line() {
  assert_equals 2 "$(wc -l < "$CASE/stdout" | tr -d ' ')" "$1: the refusal is not one line"
  assert_equals 2 "$(LC_ALL=C tr -d '\040-\176\200-\377' < "$CASE/stdout" | wc -c | tr -d ' ')" \
    "$1: the refusal holds a control character"
  case "$(sed -n 1p "$CASE/stdout")" in
    "refused: $TASK ("*")") ;;
    *) fail "$1: not a refusal line: $(sed -n 1p "$CASE/stdout")" ;;
  esac
}

test_refusal_holds_no_control_characters() {
  local odd
  make_case odd-paths
  odd="$CASE/top"$'\t\033'"[31mhome"
  make_home "$odd"
  bind_home "$MATE" "$odd"
  leave_home "$odd"
  run_intake_release "$MATE"
  assert_one_clean_line "tab and escape in the top home's path"
  assert_grep "of the top home $CASE/top" "$CASE/stdout" "the refusal did not name the top home"

  odd="$CASE/mate"$'\n'"closed: $TASK"
  make_home "$odd"
  printf 'sample-mate\n' > "$odd/.fm-secondmate-home"
  run_intake_release "$odd"
  assert_one_clean_line "line break in this home's path"
  pass "a refusal stays one line without control characters whatever a path holds"
}

test_release_policy_waits_for_the_return() {
  make_case policy-top-away
  add_policy "$MATE"
  leave_home "$MAIN"
  run_settle "$MATE"
  assert_equals "0 " "$RC $(cat "$CASE/stdout" "$CASE/stderr")" "a policy that waits for the return is silent"
  assert_untouched "$MATE" "policy, top away"
  return_home "$MAIN"
  printf 'away\n' > "$MAIN/state/.afk"
  run_settle "$MATE"
  assert_equals "0 " "$RC $(cat "$CASE/stdout" "$CASE/stderr")" "a policy that waits for the flag is silent"
  assert_untouched "$MATE" "policy, top flag"
  mv "$MAIN/state/.afk" "$CASE/flag-gone"
  run_settle "$MATE"
  assert_released "$MATE" "policy after the return"
  pass "a release policy waits without a line while the top home is away and applies after the return"
}

# run_poll <home>: the contribution poll, which reads its final observation from
# the record and asks no forge.
run_poll() {
  RC=0
  in_home "$1" "$ROOT/bin/fm-contributions.sh" poll > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
  expect_code 0 "$RC" "the poll failed: $(cat "$CASE/stderr")"
}

test_release_policy_reports_what_cannot_be_known_once_a_day() {
  local line
  make_case policy-unknown
  add_policy "$MATE"
  mv "$MATE/.fm-secondmate-parent" "$CASE/binding-lost"
  run_poll "$MATE"
  assert_equals 1 "$(wc -l < "$CASE/stdout" | tr -d ' ')" "the first poll prints one line: $(cat "$CASE/stdout")"
  line=$(cat "$CASE/stdout")
  assert_contains "$line" "contributions: PR hold settlement failed for $TASK $PR_URL" "the line does not name the task"
  assert_contains "$line" "the secondmate home $MATE has no parent binding" "the line does not give the reason"
  assert_untouched "$MATE" "policy, binding missing"

  NOW=2026-09-17T07:59:59Z run_poll "$MATE"
  assert_equals "" "$(cat "$CASE/stdout")" "a poll within the same day reported again"
  NOW=2026-09-17T08:00:00Z run_poll "$MATE"
  assert_equals 1 "$(wc -l < "$CASE/stdout" | tr -d ' ')" "a poll one day later prints one line"
  assert_untouched "$MATE" "policy, second day"

  mv "$CASE/binding-lost" "$MATE/.fm-secondmate-parent"
  run_poll "$MATE"
  assert_equals "" "$(cat "$CASE/stdout")" "the settlement after the repair printed a line"
  assert_released "$MATE" "policy after the repair"
  assert_absent "$MATE/data/$TASK/hold-pr-policy.json" "the settled policy stayed"
  pass "a release policy stopped by what cannot be known says so once a day and applies after the repair"
}

if [ "$#" -gt 0 ]; then
  fm_test_run "$@"
else
  fm_test_run \
    test_top_away_record_refuses \
    test_top_away_flag_refuses \
    test_top_home_is_read_again_under_the_lock \
    test_top_present_or_quiet_releases \
    test_unreadable_top_record_refuses \
    test_top_flag_that_is_no_regular_file_refuses \
    test_unreadable_top_state_folder_refuses \
    test_broken_parent_binding_refuses \
    test_parent_on_another_machine_releases \
    test_parent_on_another_machine_does_not_hide_what_is_here \
    test_remote_is_not_present \
    test_only_known_results_release \
    test_closing_answer_goes_on_while_top_is_away \
    test_main_home_reads_only_itself \
    test_own_files_that_are_no_regular_file_refuse \
    test_top_home_is_only_read \
    test_refusal_holds_no_control_characters \
    test_release_policy_waits_for_the_return \
    test_release_policy_reports_what_cannot_be_known_once_a_day
fi

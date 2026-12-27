#!/usr/bin/env bash
# Tests for the attended-only ways to merge in bin/fm-pr-merge.sh when the
# merging home has a parent: --allow-red, --allow-missing, --allow-no-pipeline,
# GitHub --auto, and GitLab auto-merge are refused while the captain is away in
# the top home, or when that cannot be known, and every other merge is not.
#
# Every home here is a throwaway directory and every forge command is a fake.
# With names as arguments, only those test functions run.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_git_identity fmtest fmtest@example.invalid

PR_MERGE="$ROOT/bin/fm-pr-merge.sh"
TMP_ROOT=$(fm_test_tmproot fm-pr-merge-top-home)
command -v jq >/dev/null 2>&1 || fail "these tests read the fakes' JSON with the real jq, which was not found"

PR_URL=https://github.com/example/repo/pull/9
MR_URL=https://gitlab.example/group/project/-/merge_requests/7
HEAD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
# The ways the first gate can see in the arguments alone.
ARGUMENT_WAYS="allow-red allow-missing auto allow-no-pipeline gitlab-auto-merge"

# One task copy serves every case: its HEAD is on a remote-tracking ref, as a
# pushed task's is.
WORKTREE="$TMP_ROOT/wt"
fm_git_init_commit "$WORKTREE"
git -C "$WORKTREE" update-ref refs/remotes/origin/main "$(git -C "$WORKTREE" rev-parse HEAD)"

# The fakes log each call on one line and answer from files in $FM_TEST_CASE.
# A file named away-after-view is moved into the top home's state as its away
# record once the live state was read, which is the captain leaving mid-merge.
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/gh" <<'SH'
#!/usr/bin/env bash
printf 'gh %s\n' "${*//$'\n'/ }" >> "$FM_TEST_CASE/forge.log"
case "$*" in
  "pr view "*statusCheckRollup*)
    cat "$FM_TEST_CASE/pr.json"
    [ ! -f "$FM_TEST_CASE/away-after-view" ] \
      || mv "$FM_TEST_CASE/away-after-view" "$FM_TEST_CASE/main/state/.afk-contract"
    ;;
  "pr view "*headRefOid*) printf '%s\n' "$FM_TEST_HEAD" ;;
  "pr view "*isDraft*) cat "$FM_TEST_CASE/pr.json" ;;
  "api graphql"*) printf 'state=MERGED\nmerged=true\nqueued=false\nbase=main\n' ;;
  "api "*merge_queue*) ;;
  "api "*/rules/branches/*) printf '[]\n' ;;
  "api "*/branches/*) cat "$FM_TEST_CASE/branch.json" ;;
esac
SH
cat > "$FAKEBIN/gh-axi" <<'SH'
#!/usr/bin/env bash
printf 'gh-axi %s\n' "${*//$'\n'/ }" >> "$FM_TEST_CASE/forge.log"
SH
cat > "$FAKEBIN/glab" <<'SH'
#!/usr/bin/env bash
printf 'glab %s\n' "${*//$'\n'/ }" >> "$FM_TEST_CASE/forge.log"
case "$*" in
  "mr merge "*) : > "$FM_TEST_CASE/mr-merged" ;;
  "mr view "*)
    if [ -f "$FM_TEST_CASE/mr-merged" ]; then
      printf '{"state":"merged"}\n'
    else
      cat "$FM_TEST_CASE/mr.json"
      [ ! -f "$FM_TEST_CASE/away-after-view" ] \
        || mv "$FM_TEST_CASE/away-after-view" "$FM_TEST_CASE/main/state/.afk-contract"
    fi
    ;;
esac
SH
chmod +x "$FAKEBIN/gh" "$FAKEBIN/gh-axi" "$FAKEBIN/glab"

# make_home <home>: a home with an empty backlog and the task under test.
make_home() {
  local home=$1
  mkdir -p "$home/state" "$home/data" "$home/config"
  fm_test_tasks_toml "$home/.tasks.toml"
  printf '%s\n' '## In flight' '' '## Queued' '' '## Done' > "$home/data/backlog.md"
  fm_write_meta "$home/state/task-x1.meta" \
    "window=fm-task-x1" "worktree=$WORKTREE" "project=$TMP_ROOT/project" \
    "kind=ship" "mode=no-mistakes"
}

# bind_home <home> <parent-home>, or bind_home <home> remote.
bind_home() {
  local home=$1 parent=$2
  printf '%s\n' "${home##*/}" > "$home/.fm-secondmate-home"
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

# leave_home <home>: the captain goes away in that home.
leave_home() {
  FM_HOME="$1" "$ROOT/bin/fm-afk-contract.sh" enter --words 'merge what is green' >/dev/null \
    || fail "could not write the away record of $1"
}

write_pr() {  # <check conclusion> [<required check name>]
  local required=${2:-}
  printf '{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"%s","baseRefName":"main","statusCheckRollup":[{"__typename":"CheckRun","name":"ci","status":"COMPLETED","conclusion":"%s"}]}\n' \
    "$HEAD_SHA" "$1" > "$CASE/pr.json"
  if [ -n "$required" ]; then
    printf '{"name":"main","protected":true,"protection":{"enabled":true,"required_status_checks":{"enforcement_level":"non_admins","contexts":["%s"],"checks":[{"context":"%s","app_id":null}]}}}\n' \
      "$required" "$required"
  else
    printf '{"name":"main","protected":false,"protection":{"enabled":false,"required_status_checks":{"enforcement_level":"off","contexts":[],"checks":[]}}}\n'
  fi > "$CASE/branch.json"
}

write_mr() {  # <head pipeline: green or null> [<auto-merge already set: true or false>]
  local pipeline=null
  [ "$1" = null ] || pipeline="{\"sha\":\"$HEAD_SHA\",\"status\":\"success\"}"
  printf '{"iid":7,"state":"opened","detailed_merge_status":"mergeable","has_conflicts":false,"blocking_discussions_resolved":true,"sha":"%s","head_pipeline":%s,"merge_when_pipeline_succeeds":%s,"merge_after":null}\n' \
    "$HEAD_SHA" "$pipeline" "${2:-false}" > "$CASE/mr.json"
}

# run_merge <home> <url> [args...]: sets RC, leaves $CASE/stdout and stderr.
run_merge() {
  local home=$1
  shift
  : > "$CASE/forge.log"
  RC=0
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" HOME="$CASE/user-home" \
    FM_TEST_CASE="$CASE" FM_TEST_HEAD="$HEAD_SHA" PATH="$FAKEBIN:$PATH" \
    "$PR_MERGE" task-x1 "$@" > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
}

# run_way <home> <way>: a merge that uses that one attended-only way, on a pull
# or merge request that lands when the way is accepted. Sets LABEL to the name
# the refusal gives it.
run_way() {
  local home=$1 way=$2
  case "$way" in
    allow-red)
      LABEL=--allow-red
      write_pr FAILURE
      run_merge "$home" "$PR_URL" --allow-red ci
      ;;
    allow-missing)
      LABEL=--allow-missing
      write_pr SUCCESS later
      run_merge "$home" "$PR_URL" --allow-missing later
      ;;
    auto)
      LABEL=--auto
      write_pr SUCCESS
      run_merge "$home" "$PR_URL" --attended-override -- --auto --squash
      ;;
    allow-no-pipeline)
      LABEL=--allow-no-pipeline
      write_mr null
      run_merge "$home" "$MR_URL" --allow-no-pipeline
      ;;
    gitlab-auto-merge)
      LABEL='GitLab auto-merge'
      write_mr green
      run_merge "$home" "$MR_URL" -- --auto-merge
      ;;
    gitlab-auto-merge-set-before)
      LABEL='GitLab auto-merge'
      write_mr green true
      run_merge "$home" "$MR_URL"
      ;;
    *) fail "run_way: unknown way '$way'" ;;
  esac
}

merge_calls() {
  grep -E '^(gh pr merge|glab mr merge) ' "$CASE/forge.log" || true
}

assert_merged() {  # <what>
  expect_code 0 "$RC" "$1: the merge should succeed: $(cat "$CASE/stderr")"
  [ -n "$(merge_calls)" ] || fail "$1: no merge command ran"
}

# assert_refused <what> <reason>: the refusal names the way and the reason, and
# no merge command ran.
assert_refused() {
  local what=$1 reason=$2
  [ -z "$(merge_calls)" ] || fail "$what: a merge command ran: $(merge_calls)"
  expect_code 2 "$RC" "$what: the merge must be refused: $(cat "$CASE/stderr")"
  assert_grep "error: $LABEL is attended-only" "$CASE/stderr" "$what: the refusal did not name $LABEL"
  assert_grep "$reason" "$CASE/stderr" "$what: the refusal did not say why"
}

# assert_argument_ways_refused <home> <what> <reason>: each way the arguments
# show is refused before the forge is asked anything at all.
assert_argument_ways_refused() {
  local home=$1 what=$2 reason=$3 way
  for way in $ARGUMENT_WAYS; do
    run_way "$home" "$way"
    assert_refused "$what, $way" "$reason"
    [ ! -s "$CASE/forge.log" ] || fail "$what, $way: the forge was asked first: $(cat "$CASE/forge.log")"
  done
}

top_away_refuses() {  # <way>
  make_case "top-away-$1"
  leave_home "$MAIN"
  run_way "$MATE" "$1"
  assert_refused "top away, $1" "while the away-posture record of the top home $MAIN exists"
}

test_top_away_refuses_allow_red() {
  top_away_refuses allow-red
  pass "a secondmate's --allow-red is refused while the captain is away in the top home"
}

test_top_away_refuses_allow_missing() {
  top_away_refuses allow-missing
  pass "a secondmate's --allow-missing is refused while the captain is away in the top home"
}

test_top_away_refuses_allow_no_pipeline() {
  top_away_refuses allow-no-pipeline
  pass "a secondmate's --allow-no-pipeline is refused while the captain is away in the top home"
}

test_top_away_refuses_github_auto() {
  top_away_refuses auto
  pass "a secondmate's GitHub --auto is refused while the captain is away in the top home"
}

test_top_away_refuses_gitlab_auto_merge() {
  top_away_refuses gitlab-auto-merge
  pass "a secondmate's GitLab auto-merge flag is refused while the captain is away in the top home"
}

test_top_away_refuses_gitlab_auto_merge_set_before() {
  top_away_refuses gitlab-auto-merge-set-before
  pass "a merge request with auto-merge already set is refused while the captain is away in the top home"
}

# The captain leaves after the first gate, so only the last read can refuse.
test_top_away_is_read_again_before_the_merge_command() {
  local way
  for way in $ARGUMENT_WAYS; do
    make_case "leaves-mid-merge-$way"
    leave_home "$MAIN"
    mv "$MAIN/state/.afk-contract" "$CASE/away-after-view"
    run_way "$MATE" "$way"
    assert_present "$MAIN/state/.afk-contract" "leaves mid-merge, $way: the live state was never read"
    assert_refused "leaves mid-merge, $way" "while the away-posture record of the top home $MAIN exists"
  done
  pass "a captain who leaves the top home between the first gate and the merge command is seen"
}

test_two_levels_down_reads_the_top_home() {
  local leaf
  make_case two-levels
  leaf="$CASE/leaf"
  make_home "$leaf"
  bind_home "$leaf" "$MATE"
  leave_home "$MAIN"
  assert_argument_ways_refused "$leaf" "two levels down" \
    "while the away-posture record of the top home $MAIN exists"
  pass "a home two levels down reads the record of the top home, not of its direct parent"
}

# spoil_record <home> <damage>: put a record that must not be believed in place.
spoil_record() {
  local record="$1/state/.afk-contract"
  case "$2" in
    garbage) printf 'not-a-contract\n' > "$record" ;;
    quiet-line-only) printf 'mode: quiet\n' > "$record" ;;
    dangling-link) ln -s "$CASE/nowhere" "$record" ;;
    link-to-a-quiet-record)
      FM_AFK_MODE=quiet leave_home "$1"
      mv "$record" "$CASE/quiet-record"
      ln -s "$CASE/quiet-record" "$record"
      ;;
    folder) mkdir "$record" ;;
    *) fail "spoil_record: unknown damage '$2'" ;;
  esac
}

top_record_refuses() {  # <damage>
  make_case "top-record-$1"
  spoil_record "$MAIN" "$1"
  assert_argument_ways_refused "$MATE" "top record $1" \
    "cannot be known because the away-posture record of the top home $MAIN cannot be read"
}

test_damaged_top_record_refuses() {
  top_record_refuses garbage
  top_record_refuses quiet-line-only
  pass "a damaged record in the top home refuses, one that says quiet included"
}

test_dangling_link_as_top_record_refuses() {
  top_record_refuses dangling-link
  pass "a dangling link in place of the top home's record refuses"
}

test_link_as_top_record_refuses() {
  top_record_refuses link-to-a-quiet-record
  pass "a link in place of the top home's record refuses, whatever it points to"
}

test_folder_as_top_record_refuses() {
  top_record_refuses folder
  pass "a top home's record that is not a regular file refuses"
}

own_record_refuses() {  # <damage>
  make_case "own-record-$1"
  spoil_record "$MATE" "$1"
  assert_argument_ways_refused "$MATE" "own record $1" \
    "cannot be known because the away-posture record cannot be read"
}

test_own_record_that_is_no_regular_file_refuses() {
  own_record_refuses dangling-link
  own_record_refuses link-to-a-quiet-record
  own_record_refuses folder
  pass "this home's own record refuses the five ways when it is a link or not a regular file"
}

test_missing_top_state_folder_refuses() {
  make_case top-state-missing
  mv "$MAIN/state" "$MAIN/state-elsewhere"
  assert_argument_ways_refused "$MATE" "top state missing" \
    "cannot be known because the away-posture record of the top home $MAIN cannot be read"
  pass "a top home without a state folder refuses"
}

# Root reads through any mode, so this case has nothing to show there.
test_closed_top_state_folder_refuses() {
  if [ "$(id -u)" -ne 0 ]; then
    make_case top-state-closed
    chmod 000 "$MAIN/state"
    run_way "$MATE" allow-red
    chmod 755 "$MAIN/state"
    assert_refused "top state closed" \
      "cannot be known because the away-posture record of the top home $MAIN cannot be read"
  fi
  pass "a top home whose state folder may not be searched refuses"
}

test_broken_parent_binding_refuses() {
  local reason
  make_case parent-binding-broken
  reason="cannot be known because the parent binding of $MATE does not lead to a top home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\n' > "$MATE/.fm-secondmate-parent"
  assert_argument_ways_refused "$MATE" "malformed binding" "$reason"
  bind_home "$MATE" "$CASE/no-such-home"
  assert_argument_ways_refused "$MATE" "parent home gone" "$reason"
  pass "a malformed parent binding, and one that names no home, refuse"
}

test_secondmate_without_a_binding_refuses() {
  make_case parent-binding-missing
  mv "$MATE/.fm-secondmate-parent" "$CASE/binding-lost"
  assert_argument_ways_refused "$MATE" "binding missing" \
    "cannot be known because the secondmate home $MATE has no parent binding"
  pass "a secondmate home that lost its parent binding refuses"
}

test_parent_on_another_machine_refuses() {
  local leaf
  make_case parent-remote
  bind_home "$MATE" remote
  assert_argument_ways_refused "$MATE" "remote parent" \
    "cannot be known because the parent home of $MATE is on another machine"
  leaf="$CASE/leaf"
  make_home "$leaf"
  bind_home "$leaf" "$MATE"
  run_way "$leaf" allow-red
  assert_refused "remote grandparent" \
    "cannot be known because the parent home of $MATE is on another machine"
  pass "a parent on another machine refuses, one level up or two"
}

# folder_listing <folder>: the folder itself and its entries with their times. A
# lock taken and released in it changes the folder's own time.
folder_listing() {
  ls -lad --time-style=full-iso "$1" "$1"/* "$1"/.[!.]* 2>/dev/null \
    || ls -ladT "$1" "$1"/* "$1"/.[!.]*
}

test_top_home_is_only_read() {
  local before after
  make_case top-only-read
  leave_home "$MAIN"
  before=$(folder_listing "$MAIN/state")
  assert_argument_ways_refused "$MATE" "top only read" "of the top home $MAIN exists"
  after=$(folder_listing "$MAIN/state")
  assert_contains "$before" .afk-contract "the listing does not show the record"
  assert_equals "$before" "$after" "a refusal changed the top home's state folder"
  pass "the top home's state folder is unchanged after a refusal"
}

test_top_present_accepts_every_way() {
  local way
  for way in $ARGUMENT_WAYS gitlab-auto-merge-set-before; do
    make_case "top-present-$way"
    run_way "$MATE" "$way"
    assert_merged "top present, $way"
  done
  pass "a secondmate's attended-only ways are accepted while the captain is present in the top home"
}

test_top_quiet_accepts_every_way() {
  local way
  for way in $ARGUMENT_WAYS gitlab-auto-merge-set-before; do
    make_case "top-quiet-$way"
    FM_AFK_MODE=quiet leave_home "$MAIN"
    run_way "$MATE" "$way"
    assert_merged "top quiet, $way"
  done
  pass "a quiet record in the top home is a present captain"
}

test_main_home_reads_only_its_own_record() {
  local way
  for way in $ARGUMENT_WAYS; do
    make_case "main-itself-$way"
    leave_home "$MATE"
    run_way "$MAIN" "$way"
    assert_merged "main home, $way"
  done
  make_case main-itself-away
  leave_home "$MAIN"
  assert_argument_ways_refused "$MAIN" "main home away" "while the away-posture record exists"
  pass "a home without a parent answers from its own record alone"
}

# assert_plain_merge <what>: a green merge that uses none of the five lands
# with exactly the forge calls and the attended authority it always had.
assert_plain_merge() {
  local what=$1
  write_pr SUCCESS
  run_merge "$MATE" "$PR_URL"
  assert_merged "$what, GitHub"
  assert_equals "gh pr view $PR_URL --json headRefOid -q .headRefOid
gh pr view $PR_URL --json state,isDraft,mergeable,mergeStateStatus,headRefOid,baseRefName,statusCheckRollup
gh api repos/example/repo/branches/main
gh api --paginate repos/example/repo/rules/branches/main
gh pr merge 9 --repo example/repo --match-head-commit $HEAD_SHA --squash
gh api graphql" "$(sed 's/^gh api graphql.*/gh api graphql/' "$CASE/forge.log")" \
    "$what, GitHub: the forge calls changed"
  assert_equals attended "$(sed -n 6p "$MATE/state/task-x1.merge-authority")" \
    "$what, GitHub: the merge authority is not attended"
}

test_plain_green_merge_is_unchanged_while_top_is_away() {
  make_case plain-green-github
  leave_home "$MAIN"
  assert_plain_merge "top away"

  make_case plain-green-gitlab
  leave_home "$MAIN"
  write_mr green
  run_merge "$MATE" "$MR_URL"
  assert_merged "top away, GitLab"
  assert_equals "glab mr merge 7 -R https://gitlab.example/group/project --sha $HEAD_SHA --yes" \
    "$(merge_calls)" "top away, GitLab: the merge command changed"
  pass "a secondmate's plain green merge goes on as before while the captain is away in the top home"
}

test_plain_green_merge_asks_nothing_wider() {
  make_case plain-green-remote
  bind_home "$MATE" remote
  assert_plain_merge "remote parent"
  make_case plain-green-linked-record
  spoil_record "$MATE" dangling-link
  assert_plain_merge "own record a dangling link"
  pass "a plain green merge does not depend on what only the attended-only ways ask"
}

# The home that cannot be found may keep a watch on this pull request.
test_plain_green_merge_refuses_a_broken_binding() {
  make_case plain-green-broken-binding
  printf 'not-a-binding\n' > "$MATE/.fm-secondmate-parent"
  run_merge "$MATE" "$PR_URL"
  [ "$RC" -ne 0 ] || fail "broken binding: the merge was not refused"
  assert_no_grep "gh pr merge" "$CASE/forge.log" "broken binding: a merge command ran"
  assert_grep "the watches of this machine cannot be listed: cannot resolve the root Firstmate home" \
    "$CASE/stderr" "broken binding: the refusal does not say why"
  pass "a plain green merge refuses when the way to the homes above it is broken"
}

if [ "$#" -gt 0 ]; then
  fm_test_run "$@"
else
  fm_test_run \
    test_top_away_refuses_allow_red \
    test_top_away_refuses_allow_missing \
    test_top_away_refuses_allow_no_pipeline \
    test_top_away_refuses_github_auto \
    test_top_away_refuses_gitlab_auto_merge \
    test_top_away_refuses_gitlab_auto_merge_set_before \
    test_top_away_is_read_again_before_the_merge_command \
    test_two_levels_down_reads_the_top_home \
    test_damaged_top_record_refuses \
    test_dangling_link_as_top_record_refuses \
    test_link_as_top_record_refuses \
    test_folder_as_top_record_refuses \
    test_own_record_that_is_no_regular_file_refuses \
    test_missing_top_state_folder_refuses \
    test_closed_top_state_folder_refuses \
    test_broken_parent_binding_refuses \
    test_secondmate_without_a_binding_refuses \
    test_parent_on_another_machine_refuses \
    test_top_home_is_only_read \
    test_top_present_accepts_every_way \
    test_top_quiet_accepts_every_way \
    test_main_home_reads_only_its_own_record \
    test_plain_green_merge_is_unchanged_while_top_is_away \
    test_plain_green_merge_asks_nothing_wider \
    test_plain_green_merge_refuses_a_broken_binding
fi

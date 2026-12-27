#!/usr/bin/env bash
# Tests for bin/fm-pr-merge.sh --no-task: the merge of a pull request that no
# task record names, such as one that a cloud session opened.
#
# Every refusal is one step away from test_the_control_case_merges: the case is
# made by the same make_case, one thing is changed, and the refusal is asserted by
# its own words together with a forge that got no merge command.
#
# Every home here is a throwaway directory and every forge command is a fake.
# With names as arguments, only those test functions run.
#
# The checks that config/expected-checks names are tested here on both ways to
# merge, with a task and without one.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_git_identity fmtest fmtest@example.invalid

PR_MERGE="$ROOT/bin/fm-pr-merge.sh"
TMP_ROOT=$(fm_test_tmproot fm-pr-merge-no-task)
command -v jq >/dev/null 2>&1 || fail "these tests read the fakes' JSON with the real jq, which was not found"
command -v tasks-axi >/dev/null 2>&1 || fail "the held rows are read with the real tasks-axi, which was not found"

PR_URL=https://github.com/acme/widgets/pull/9
HEAD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
NEXT_SHA=cccccccccccccccccccccccccccccccccccccccc

# One task copy serves the merge with a task: its HEAD is on a remote-tracking
# ref, as a pushed task's is.
WORKTREE="$TMP_ROOT/wt"
fm_git_init_commit "$WORKTREE"
git -C "$WORKTREE" update-ref refs/remotes/origin/main "$(git -C "$WORKTREE" rev-parse HEAD)"

# --- the fake forge ----------------------------------------------------------

# The fakes log each call on one line and answer from files in $FM_TEST_CASE:
#   view.json      what `gh pr view` shows, isCrossRepository included
#   no-plan        when present, the forge's error text for a read of the branch rules
#   required.json  the checks that the base branch requires, a JSON list of names
#   outcome        what the read after the merge says
#   merge-fails    the merge command fails with this text
#   slow           the live view and the merge command each take a second,
#                  and the live view shows the merge afterwards
#   on-view/       moved over the case folder once the live view was read
#   on-view-away   becomes the main home's away record once the live view was read
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/gh" <<'SH'
#!/usr/bin/env bash
cd "$FM_TEST_CASE" || exit 9
printf 'gh %s\n' "${*//$'\n'/ }" >> forge.log
case "$*" in
  "pr view "*isCrossRepository*) [ ! -f fork-unreadable ] || exit 1; jq -r .isCrossRepository view.json ;;
  "pr view "*statusCheckRollup*)
    cat view.json
    [ ! -f slow ] || sleep 1
    [ ! -d on-view ] || cp -R on-view/. .
    [ ! -f on-view-away ] || mv on-view-away main/state/.afk-contract
    ;;
  "pr view "*headRefOid*) jq -r .headRefOid view.json ;;
  "pr view "*isDraft*) cat view.json ;;
  "pr merge "*)
    cp main/data/merges-without-task.jsonl log-at-merge 2>/dev/null
    [ ! -f slow ] || sleep 1
    if [ -f merge-fails ]; then
      cat merge-fails >&2
      exit 1
    fi
    [ ! -f slow ] || { jq '.state = "MERGED"' view.json > view.next && mv view.next view.json; }
    ;;
  "api graphql"*) cat outcome ;;
  "api "*merge_queue*) [ ! -f queue ] || cat queue ;;
  "api "*/rules/branches/*)
    [ ! -f no-plan ] || { cat no-plan >&2; exit 1; }
    printf '[]\n'
    ;;
  "api "*/branches/*)
    jq -c '{name: "main", protected: (. != []), protection: {enabled: (. != []),
      required_status_checks: {enforcement_level: (if . == [] then "off" else "everyone" end),
        contexts: ., checks: map({context: ., app_id: null})}}}' required.json
    ;;
  "api "*/check-runs*) printf '%s\n' '{"total_count":0,"check_runs":[]}' ;;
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
  "mr view "*) cat "$FM_TEST_CASE/mr.json" ;;
esac
SH
chmod +x "$FAKEBIN/gh" "$FAKEBIN/gh-axi" "$FAKEBIN/glab"

# view <jq edit>: change what the pull request looks like.
view() {
  jq "$1" "$CASE/view.json" > "$CASE/view.next" || fail "the edit of the view is not valid: $1"
  mv "$CASE/view.next" "$CASE/view.json"
}

# --- homes and records -------------------------------------------------------

# make_home <home>: a home with an empty backlog, one other task and one project.
make_home() {
  local home=$1
  mkdir -p "$home/state" "$home/data" "$home/config" "$home/projects"
  fm_test_tasks_toml "$home/.tasks.toml"
  backlog "$home"
  printf '# Projects\n\n- widgets [direct-PR] - test (added 2026-01-01)\n' > "$home/data/projects.md"
  clone "$home/projects/widgets" https://github.com/acme/widgets.git
  task "$home" other-t1 "pr=https://github.com/acme/widgets/pull/8"
}

clone() {  # <folder> <origin>
  git init -q -b main "$1"
  git -C "$1" remote add origin "$2"
}

backlog() {  # <home> [<queued row line>...]
  local home=$1
  shift
  printf '%s\n' '## In flight' '' '## Queued' "$@" '' '## Done' > "$home/data/backlog.md"
}

# held <text> [<reason>]: a queued row of main that is held for the captain.
held() {
  backlog "$MAIN" "- [ ] row-1 - $1 (kind: ship) (since 2026-01-01) (hold: ${2:-decide}) (hold-kind: captain)" \
    "${@:3}"
}

task() {  # <home> <id> [<meta line>...]
  local home=$1 id=$2
  shift 2
  fm_write_meta "$home/state/$id.meta" "window=fm-$id" "worktree=$WORKTREE" \
    "project=$home/projects/widgets" "kind=ship" "mode=no-mistakes" "$@"
}

reports() {  # <home> <id> <status line>...
  local home=$1 id=$2
  shift 2
  printf '%s\n' "$@" > "$home/state/$id.status"
}

below() {  # <home> <parent home, or remote>: bind it, without a registry line
  printf '%s\n' "${1##*/}" > "$1/.fm-secondmate-home"
  if [ "$2" = remote ]; then
    printf 'schema=fm-secondmate-parent.v1\nroute=remote\nparent_host=farbox\n'
  else
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$2"
  fi > "$1/.fm-secondmate-parent"
}

# make_case <name>: a main home with one secondmate home, and a green pull request
# that neither of them has a record of.
make_case() {
  CASE="$TMP_ROOT/$1"
  MAIN="$CASE/main"
  MATE="$CASE/mate"
  LOG="$MAIN/data/merges-without-task.jsonl"
  make_home "$MAIN"
  make_home "$MATE"
  below "$MATE" "$MAIN"
  printf -- '- mate - test (home: %s; scope: test; projects: none; added 2026-01-01)\n' \
    "$MATE" > "$MAIN/data/secondmates.md"
  jq -n --arg head "$HEAD_SHA" '{state: "OPEN", isDraft: false, mergeable: "MERGEABLE",
    mergeStateStatus: "CLEAN", headRefOid: $head, baseRefName: "main", isCrossRepository: false,
    statusCheckRollup: [{__typename: "CheckRun", name: "ci", status: "COMPLETED", conclusion: "SUCCESS"}]}' \
    > "$CASE/view.json"
  printf '[]\n' > "$CASE/required.json"
  printf 'state=MERGED\nmerged=true\nqueued=false\nbase=main\n' > "$CASE/outcome"
}

# leave_home <home>: the captain goes away in that home.
leave_home() {
  FM_HOME="$1" "$ROOT/bin/fm-afk-contract.sh" enter --words 'merge what is green' >/dev/null \
    || fail "could not write the away record of $1"
}

# --- running and judging -----------------------------------------------------

run_from() {  # <home> <argument>...
  local home=$1
  shift
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" HOME="$CASE/user-home" \
    FM_PR_GITHUB_MERGEABLE_RETRY_DELAY=0 FM_TEST_CASE="$CASE" PATH="$FAKEBIN:$PATH" \
    "$PR_MERGE" "$@"
}

run_args() {  # <argument>...: run in main; sets RC, OUT and ERR
  : > "$CASE/forge.log"
  RC=0
  run_from "$MAIN" "$@" > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
  OUT=$(cat "$CASE/stdout")
  ERR=$(cat "$CASE/stderr")
}

# merge [<argument>...]: merge the pull request at its head without a task.
merge() {
  run_args --no-task "$PR_URL" --expected-head "$HEAD_SHA" "$@"
}

merge_calls() {
  grep -E '^(gh pr merge|glab mr merge) ' "$CASE/forge.log" || true
}

# refused <what> <text>...: the merge stopped with these texts, no merge command
# ran, and nothing says that the merge was allowed.
refused() {
  local what=$1 text
  shift
  [ -z "$(merge_calls)" ] || fail "$what: a merge command ran: $(merge_calls)"
  [ "$RC" -ne 0 ] || fail "$what: the merge was not refused: $ERR"
  for text in "$@"; do
    assert_contains "$ERR" "$text" "$what: the refusal does not say it"
  done
  [ ! -s "$LOG" ] || fail "$what: a refused merge left a line: $(cat "$LOG")"
}

merged() {  # <what> [<method flag>]
  [ "$RC" -eq 0 ] || fail "$1: the merge should succeed: $ERR"
  assert_equals "gh pr merge 9 --repo acme/widgets --match-head-commit $HEAD_SHA ${2:---squash}" \
    "$(merge_calls)" "$1: the merge command is another one"
}

unasked() {  # <what>
  [ ! -s "$CASE/forge.log" ] || fail "$1: the forge was asked first: $(cat "$CASE/forge.log")"
}

state_files() {
  find "$MAIN/state" "$MATE/state" | LC_ALL=C sort
}

# --- the control case --------------------------------------------------------

test_the_control_case_merges() {
  local before
  make_case control
  before=$(state_files)
  merge
  merged "control"
  assert_equals "gh pr view $PR_URL --json isCrossRepository --jq .isCrossRepository
gh pr view $PR_URL --json state,isDraft,mergeable,mergeStateStatus,headRefOid,baseRefName,statusCheckRollup
gh api repos/acme/widgets/branches/main
gh api --paginate repos/acme/widgets/rules/branches/main
gh pr merge 9 --repo acme/widgets --match-head-commit $HEAD_SHA --squash
gh api graphql" "$(sed 's/^gh api graphql.*/gh api graphql/' "$CASE/forge.log")" "the forge calls are other ones"
  assert_contains "$ERR" "every unwaived check green at head $HEAD_SHA" "the checks are not told"
  assert_equals "verified: $PR_URL is merged (state=MERGED, merged=true, isInMergeQueue=false)" "$OUT" \
    "the merge was not read back"
  assert_equals "$before" "$(state_files)" "a file was left in state/ or taken from it"
  assert_equals 1 "$(wc -l < "$LOG" | tr -d ' ')" "there is not one line for one merge"
  assert_equals "{\"pr\":\"$PR_URL\",\"head\":\"$HEAD_SHA\",\"method\":\"squash\",\"checks\":\"green\",\"attended\":true}" \
    "$(jq -c 'del(.time)' "$LOG")" "the line says something else"
  jq -e '.time | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")' "$LOG" >/dev/null || fail "the line has no time"
  cmp -s "$LOG" "$CASE/log-at-merge" || fail "the line was not there before the merge command"
  pass "a pull request without a task merges, is read back, and leaves one line and nothing in state/"
}

test_a_merge_commit_can_be_asked_for() {
  make_case method
  merge -- --merge
  merged "--merge" --merge
  assert_equals merge "$(jq -r .method "$LOG")" "the line has another method"
  make_case method-squash
  merge -- --squash
  merged "--squash"
  pass "--squash and --merge are the two methods, and the line names the one used"
}

# --- 1: the form -------------------------------------------------------------

# not_taken <option> [<value>]: --no-task refuses this option by its name.
not_taken() {
  merge "$@"
  refused "$1" "error: --no-task does not take $1"
  unasked "$1"
}

test_options_that_waive_or_change_something_are_refused() {
  make_case options
  not_taken --attended-override
  not_taken --allow-red ci
  not_taken --allow-missing ci
  not_taken --allow-no-pipeline
  not_taken --allow-watch main/w1
  not_taken --update-branch
  pass "--no-task refuses --attended-override, every --allow option and --update-branch by name"
}

test_only_a_method_goes_to_the_forge() {
  local args
  make_case forge-args
  for args in --rebase --auto --admin --delete-branch -d "--squash --merge" "--squash --subject=x" "--method squash"; do
    # shellcheck disable=SC2086 # each word is one argument
    merge -- $args
    refused "$args" "error: --no-task takes only --squash or --merge for the forge, one of them, not: $args"
    unasked "$args"
  done
  pass "--no-task passes the forge one of --squash and --merge and nothing else"
}

test_the_head_is_required() {
  make_case no-head
  run_args --no-task "$PR_URL"
  refused "no expected head" "error: --no-task requires --expected-head <full-sha>"
  unasked "no expected head"
  run_args --no-task "$PR_URL" --expected-head "${HEAD_SHA:0:12}"
  refused "short head" "error: --expected-head requires a full lowercase commit sha"
  pass "--no-task needs the full head that was agreed to"
}

test_only_github_is_taken() {
  make_case forge
  printf '{"state":"opened","detailed_merge_status":"mergeable","has_conflicts":false,"blocking_discussions_resolved":true,"sha":"%s","head_pipeline":{"sha":"%s","status":"success"}}\n' \
    "$HEAD_SHA" "$HEAD_SHA" > "$CASE/mr.json"
  run_args --no-task https://gitlab.example/acme/widgets/-/merge_requests/9 --expected-head "$HEAD_SHA"
  refused "GitLab" "error: --no-task merges only GitHub pull requests, not one on gitlab"
  unasked "GitLab"
  run_args --no-task https://forge.example/acme/widgets/pulls/9 --expected-head "$HEAD_SHA"
  refused "Forgejo" "error: --no-task merges only GitHub pull requests, not one on forgejo"
  pass "--no-task refuses another forge by its name"
}

# --- 2: attended only --------------------------------------------------------

test_the_whole_option_is_attended_only() {
  local reason="error: --no-task is attended-only"
  make_case away-own
  leave_home "$MAIN"
  merge
  refused "away in this home" "$reason" "only a pull request with a task record may be merged"
  unasked "away in this home"
  make_case away-top
  leave_home "$MAIN"
  LOG="$MATE/data/merges-without-task.jsonl"
  RC=0
  ERR=$(run_from "$MATE" --no-task "$PR_URL" --expected-head "$HEAD_SHA" 2>&1 >/dev/null) || RC=$?
  : >> "$CASE/forge.log"
  refused "away in the top home only" "$reason" "only a pull request with a task record may be merged"
  unasked "away in the top home only"
  make_case away-unreadable
  ln -s "$CASE/nowhere" "$MAIN/state/.afk-contract"
  merge
  refused "away record is a link" "$reason" "cannot be known"
  pass "--no-task is refused while the captain is away here or in the top home, or when that cannot be known"
}

test_presence_is_read_again_before_the_merge() {
  make_case leaves
  leave_home "$MAIN"
  mv "$MAIN/state/.afk-contract" "$CASE/on-view-away"
  merge
  assert_present "$MAIN/state/.afk-contract" "the live view was never read"
  refused "leaves after the live checks" "error: --no-task is attended-only"
  pass "a captain who leaves after the live checks is seen before the merge command"
}

test_the_supervision_branch_is_refused() {
  make_case branch
  FM_SUPERVISION_ACTOR=branch merge
  refused "supervision branch" "PR merge (fm-pr-merge)"
  unasked "supervision branch"
  pass "the supervision branch stays refused"
}

# --- 3: a registered project -------------------------------------------------

NOT_REGISTERED="error: PR merge refused - github.com/acme/widgets is not the repository of a project registered in this home"

test_the_repository_must_be_a_registered_project() {
  make_case not-registered
  printf '# Projects\n\n- widgets-old [direct-PR] - test (added 2026-01-01)\n' > "$MAIN/data/projects.md"
  clone "$MAIN/projects/widgets-old" https://github.com/acme/widgets-old.git
  merge
  refused "clone without a row" "$NOT_REGISTERED"
  assert_not_contains "$ERR" "not compared" "a project is named that was compared"
  unasked "clone without a row"
  make_case other-origin
  git -C "$MAIN/projects/widgets" remote set-url origin https://github.com/acme/widgets-two.git
  merge
  refused "row with another origin" "$NOT_REGISTERED"
  pass "a repository that no registered project has as its origin is refused"
}

test_a_registry_that_cannot_be_read_refuses() {
  local reason
  make_case no-registry
  reason="error: PR merge refused - the project registry $MAIN/data/projects.md is missing or cannot be read"
  mv "$MAIN/data/projects.md" "$CASE/gone"
  merge
  refused "no registry" "$reason"
  mkdir "$MAIN/data/projects.md"
  merge
  refused "a folder in place of the registry" "$reason"
  pass "a project registry that is missing or cannot be read refuses"
}

test_projects_that_cannot_be_compared_are_named() {
  make_case no-origin
  git -C "$MAIN/projects/widgets" remote remove origin
  printf -- '- far away [direct-PR] - never cloned here (added 2026-01-01)\n' >> "$MAIN/data/projects.md"
  # A plain folder is not the clone that it lies in.
  printf -- '- plain - a folder (added 2026-01-01)\n' >> "$MAIN/data/projects.md"
  mkdir "$MAIN/projects/plain"
  clone "$MAIN" https://github.com/acme/widgets.git
  merge
  refused "nothing to compare with" "$NOT_REGISTERED" \
    "not compared, for want of a clone with an origin: widgets, far away, plain"
  make_case no-origin-of-another
  printf '# Projects\n\n- no-remote - a\n- not-cloned - b\n- widgets - c\n' > "$MAIN/data/projects.md"
  git init -q -b main "$MAIN/projects/no-remote"
  merge
  merged "other projects without an origin or a clone"
  pass "a project without an origin or a clone stops no other project, and is named when none matches"
}

test_only_the_origin_of_a_clone_counts() {
  make_case fork-origin
  git -C "$MAIN/projects/widgets" remote set-url origin https://github.com/captain/widgets.git
  git -C "$MAIN/projects/widgets" remote add upstream https://github.com/acme/widgets.git
  merge
  refused "the upstream of a clone" "$NOT_REGISTERED"
  make_case origin-with-upstream
  git -C "$MAIN/projects/widgets" remote set-url origin git@github.com:Acme/Widgets.git
  git -C "$MAIN/projects/widgets" remote add upstream https://github.com/other/widgets.git
  merge
  merged "the origin of a clone that has an upstream"
  pass "of a clone with a fork and an upstream only the origin counts, in either way to write it and in any capitals"
}

test_the_home_s_own_checkout_counts_under_its_folder_name() {
  make_case own-checkout
  mv "$MAIN/projects/widgets" "$CASE/gone"
  clone "$MAIN" https://github.com/acme/widgets.git
  printf -- '- main [direct-PR] - the home itself (added 2026-01-01)\n' > "$MAIN/data/projects.md"
  merge
  merged "own checkout with a row"
  make_case own-checkout-no-row
  mv "$MAIN/projects/widgets" "$CASE/gone"
  clone "$MAIN" https://github.com/acme/widgets.git
  merge
  refused "own checkout without a row" "$NOT_REGISTERED"
  pass "the home's own checkout is a project when the registry has a row with its folder name"
}

# --- 4: task records ---------------------------------------------------------

test_a_task_record_that_names_it_refuses() {
  make_case recorded
  task "$MAIN" mine-t2 "pr=$PR_URL"
  merge
  refused "recorded in this home" \
    "error: PR merge refused - task mine-t2 of the home $MAIN names $PR_URL; merge it under that task: fm-pr-merge.sh mine-t2 $PR_URL"
  unasked "recorded in this home"
  make_case recorded-elsewhere
  task "$MATE" theirs-t3 "pr=https://github.com/Acme/Widgets/pull/9"
  merge
  refused "recorded in another home, in other capitals" "task theirs-t3 of the home $MATE names $PR_URL"
  : > "$MAIN/config/watch-block-off"
  merge
  refused "recorded in another home, watches switched off" "task theirs-t3 of the home $MATE names $PR_URL"
  pass "a task record of any home on this machine that names the pull request refuses"
}

test_a_ready_report_that_nobody_recorded_refuses() {
  make_case reported
  reports "$MATE" other-t1 "working: x" "done [at=1]: PR $PR_URL checks green" "resolved [key=x]: y"
  merge
  refused "reported, not recorded" "task other-t1 of the home $MATE names $PR_URL"
  pass "a pull request that a task reports as ready and nobody recorded refuses"
}

test_other_pull_requests_and_other_lines_do_not_refuse() {
  make_case near
  task "$MAIN" near-t2 "pr=${PR_URL}5"
  task "$MAIN" near-t3 "pr=https://github.com/acme/widgets-two/pull/9"
  reports "$MAIN" near-t2 "done: PR ${PR_URL}1"
  # What the registration scan does not read as a report is none here either.
  reports "$MAIN" near-t3 "done: PR $PR_URL" "working: more to do"
  task "$MAIN" scout-t4
  printf 'kind=scout\n' >> "$MAIN/state/scout-t4.meta"
  reports "$MAIN" scout-t4 "done: PR $PR_URL"
  merge
  merged "records of other pull requests"
  pass "/pull/9 is not found in /pull/95, and a line that is no ready report does not refuse"
}

test_a_record_or_home_that_cannot_be_read_refuses() {
  make_case record-link
  mv "$MATE/state/other-t1.meta" "$CASE/real"
  ln -s "$CASE/real" "$MATE/state/other-t1.meta"
  merge
  refused "record is a link" "error: PR merge refused - the task record $MATE/state/other-t1.meta cannot be read"
  make_case status-link
  : > "$CASE/real"
  ln -s "$CASE/real" "$MATE/state/other-t1.status"
  merge
  refused "status log is a link" "error: PR merge refused - the status log $MATE/state/other-t1.status cannot be read"
  make_case state-gone
  mv "$MATE/state" "$CASE/gone"
  merge
  refused "state folder missing" "error: PR merge refused - the task records in $MATE/state cannot be read"
  make_case home-gone
  : > "$MAIN/config/watch-block-off"
  mv "$MATE" "$CASE/gone"
  merge
  refused "registered home missing" \
    "error: PR merge refused - the task records of this machine cannot be read" "registered local Firstmate home is unavailable: $MATE"
  pass "a home, a task record or a status log that cannot be read refuses"
}

test_a_home_on_another_machine_is_named() {
  make_case remote
  printf -- '- far - test (host: elsewhere; root: /srv/far; home: /srv/far; scope: test; projects: none; added 2026-01-01)\n' \
    >> "$MAIN/data/secondmates.md"
  merge
  merged "remote home"
  assert_contains "$ERR" "note: task records of homes on other machines are not read from here: far;" \
    "the remote home is not named"
  pass "a home on another machine is named in one line, and the merge goes on"
}

# --- 5: rows held for the captain --------------------------------------------

held_refuses() {  # <what>
  merge
  refused "$1" "error: PR merge refused - the backlog row row-1 is held for the captain and names $PR_URL"
  unasked "$1"
}

test_a_row_held_for_the_captain_refuses() {
  local long encoded
  make_case held
  held "Merge $PR_URL"
  held_refuses "in the title"
  held "Merge it" "may $PR_URL go in?"
  held_refuses "in the reason"
  # The reason as bin/fm-captain-hold.sh stores one with a line break in it.
  # shellcheck source=bin/fm-hold-reason-lib.sh
  encoded=$(. "$ROOT/bin/fm-hold-reason-lib.sh" && fm_hold_reason_encode "May this go in (now)?"$'\n'"$PR_URL")
  held "Merge it" "$encoded"
  held_refuses "in an encoded reason"
  long=$(printf 'x%.0s' {1..2000})
  held "Merge it" decide "  $long" "  see $PR_URL"
  held_refuses "at the end of a long note"
  held "Merge $PR_URL"
  sed 's/(hold-kind: captain)/& (hold-until: 2026-01-02)/' "$MAIN/data/backlog.md" > "$CASE/next"
  mv "$CASE/next" "$MAIN/data/backlog.md"
  held_refuses "held until a day that has passed"
  pass "a row held for the captain that names the pull request refuses, wherever the row names it"
}

test_rows_that_are_not_a_held_question_do_not_refuse() {
  make_case not-held
  held "Merge ${PR_URL}5"
  merge
  merged "a held row about /pull/95"
  make_case released
  backlog "$MAIN" "- [ ] row-1 - Merge $PR_URL (kind: ship) (since 2026-01-01)" \
    "- [ ] row-2 - Merge $PR_URL (kind: ship) (since 2026-01-01) (hold: later) (hold-kind: external)"
  printf '%s\n' "- [x] row-3 - Merge $PR_URL (kind: ship) (since 2026-01-01) (hold: decide) (hold-kind: captain) (closed 2026-01-02)" \
    >> "$MAIN/data/backlog.md"
  merge
  merged "rows that are not held for the captain, or done"
  pass "a row about /pull/95, a row that is not held for the captain and a closed one do not refuse"
}

test_a_backlog_that_cannot_be_read_refuses() {
  make_case backlog-gone
  mv "$MAIN/data/backlog.md" "$CASE/gone"
  merge
  refused "no backlog" "error: PR merge refused - the backlog of this home cannot be read"
  make_case backlog-link
  mv "$MAIN/data/backlog.md" "$CASE/real"
  ln -s "$CASE/nowhere" "$MAIN/data/backlog.md"
  merge
  refused "backlog is a dangling link" "error: PR merge refused - the backlog of this home cannot be read"
  make_case backlog-tool
  # A tool that answers without a list is no answer.
  mkdir "$CASE/bin"
  printf '#!/usr/bin/env bash\necho nothing\n' > "$CASE/bin/tasks-axi"
  chmod +x "$CASE/bin/tasks-axi"
  PATH="$CASE/bin:$PATH" merge
  refused "an answer that is no list" "error: PR merge refused - the backlog of this home cannot be read"
  pass "a backlog that is missing, a dangling link or not listed in full refuses"
}

# --- 6: forks ----------------------------------------------------------------

test_a_fork_is_refused() {
  make_case fork
  view '.isCrossRepository = true'
  merge
  refused "fork" "error: PR merge refused - $PR_URL comes from a fork"
  make_case fork-unknown
  : > "$CASE/fork-unreadable"
  merge
  refused "fork unknown" "error: PR merge refused - whether $PR_URL comes from a fork cannot be read"
  pass "a pull request from a fork is refused, and so is one of which that cannot be read"
}

# --- 7: the live checks, once each -------------------------------------------

test_the_live_checks_hold() {
  local head="error: refusing to merge $PR_URL"
  make_case red
  view '.statusCheckRollup[0].conclusion = "FAILURE"'
  merge
  refused "red check" "$head" "check 'ci' is not green"
  make_case pending
  view '.statusCheckRollup[0] |= (.status = "IN_PROGRESS" | .conclusion = "")'
  merge
  refused "pending check" "$head" "check 'ci' is not green"
  make_case draft
  view '.isDraft = true'
  merge
  refused "draft" "$head" "the pull request is a draft"
  make_case closed
  view '.state = "CLOSED"'
  merge
  refused "closed" "$head" 'state is "CLOSED", not open'
  make_case conflict
  view '.mergeable = "CONFLICTING"'
  merge
  refused "conflict" "$head" 'mergeable is "CONFLICTING", not MERGEABLE'
  make_case moved
  view ".headRefOid = \"$NEXT_SHA\""
  merge
  refused "moved head" "$head" "the live head is \"$NEXT_SHA\", not the expected head $HEAD_SHA"
  make_case required
  printf '["build"]\n' > "$CASE/required.json"
  merge
  refused "required check never reported" "$head" "required check 'build' has not reported at head $HEAD_SHA"
  make_case behind
  view '.mergeStateStatus = "BEHIND"'
  merge
  refused "behind its base" "error: $PR_URL is behind its base"
  pass "a red, pending or missing check, a draft, a closed, conflicting, moved or behind pull request refuses"
}

test_a_watch_that_is_not_cleared_refuses() {
  make_case watch
  mkdir "$MATE/data/watches"
  jq -cn --arg pr "$PR_URL" '{v: 1, id: "w1", title: "Title", then: "Look again", next_k: 2, next_n: 1,
    triggers: [{k: 1, kind: "head", pr: $pr}], hits: [], clears: []}' > "$MATE/data/watches/w1.json"
  chmod 0600 "$MATE/data/watches/w1.json"
  merge
  refused "watch" "error: refusing to merge $PR_URL" "watch mate/w1, trigger 1, is not cleared at head $HEAD_SHA"
  pass "a standing watch that is not cleared refuses"
}

test_a_state_that_github_still_computes_is_read_again() {
  make_case computing
  mkdir "$CASE/on-view"
  cp "$CASE/view.json" "$CASE/on-view/view.json"
  view '.mergeable = "UNKNOWN"'
  merge
  merged "UNKNOWN, then MERGEABLE"
  pass "a mergeability that GitHub still computes is read again"
}

# --- 8: no checks ------------------------------------------------------------

test_an_empty_list_of_checks_is_told() {
  make_case no-checks
  view '.statusCheckRollup = []'
  merge
  merged "no checks"
  assert_contains "$ERR" "verified: $PR_URL is open and mergeable at head $HEAD_SHA; no checks ran" "it is not told"
  assert_not_contains "$ERR" "green" "it says that something is green"
  assert_equals "no checks ran" "$(jq -r .checks "$LOG")" "the line says something else"
  make_case no-checks-required
  view '.statusCheckRollup = []'
  printf '["build"]\n' > "$CASE/required.json"
  merge
  refused "no checks, one required" "required check 'build' has not reported at head $HEAD_SHA"
  pass "without any check the output and the line say so, and a required check still refuses"
}

# --- 9: the line for each merge ----------------------------------------------

test_a_merge_that_cannot_be_written_down_refuses() {
  local reason="error: PR merge refused - the merge without a task could not be written down in"
  make_case log-folder
  mkdir "$LOG"
  merge
  [ -z "$(merge_calls)" ] || fail "a folder in place of the log: a merge command ran"
  expect_code 1 "$RC" "a folder in place of the log"
  assert_contains "$ERR" "$reason \"$LOG\"" "a folder in place of the log is not told"
  make_case log-link
  ln -s "$CASE/elsewhere" "$LOG"
  merge
  refused "a link in place of the log" "$reason \"$LOG\""
  assert_absent "$CASE/elsewhere" "the line went through the link"
  pass "a merge that cannot be written down is not done"
}

# --- 10: what is left behind -------------------------------------------------

test_nothing_is_left_in_state() {
  local before
  make_case left-refused
  view '.isDraft = true'
  before=$(state_files)
  merge
  refused "draft" "the pull request is a draft"
  assert_equals "$before" "$(state_files)" "a refused merge left something in state/"
  make_case left-failed
  printf 'GraphQL: Head branch was modified\n' > "$CASE/merge-fails"
  printf 'state=OPEN\nmerged=false\nqueued=false\nbase=main\n' > "$CASE/outcome"
  before=$(state_files)
  merge
  expect_code 1 "$RC" "a merge command that fails"
  assert_contains "$ERR" "GraphQL: Head branch was modified" "the forge's words are not told"
  assert_contains "$ERR" "state=OPEN, merged=false" "the state after it is not told"
  assert_equals "$before" "$(state_files)" "a failed merge left something in state/"
  pass "no file is left in state/ by a refused or a failed merge"
}

test_two_runs_do_not_both_reach_the_forge() {
  make_case twice
  : > "$CASE/slow"
  : > "$CASE/forge.log"
  run_from "$MAIN" --no-task "$PR_URL" --expected-head "$HEAD_SHA" > "$CASE/out-1" 2>&1 &
  run_from "$MATE" --no-task https://github.com/ACME/widgets/pull/9 --expected-head "$HEAD_SHA" > "$CASE/out-2" 2>&1 &
  wait
  assert_equals 1 "$(merge_calls | wc -l | tr -d ' ')" "the forge did not get one merge command"
  assert_contains "$(cat "$CASE/out-1" "$CASE/out-2")" 'state is "MERGED", not open' \
    "the second run did not see the first one's merge"
  pass "of two runs for one pull request, from two homes, one reaches the forge"
}

# --- what the forge says afterwards ------------------------------------------

test_a_merge_that_did_not_land_is_not_reported_as_landed() {
  make_case not-landed
  printf 'state=OPEN\nmerged=false\nqueued=false\nbase=main\n' > "$CASE/outcome"
  printf 'merge_method=SQUASH\n' > "$CASE/queue"
  merge
  expect_code 1 "$RC" "a merge that did not land"
  assert_contains "$ERR" "base branch main requires the merge queue, which --no-task does not use" "the queue is not told"
  assert_not_contains "$ERR" "--attended-override" "a way is named that --no-task refuses"
  make_case unknown
  printf 'nothing\n' > "$CASE/outcome"
  merge
  expect_code 1 "$RC" "an outcome that cannot be read"
  assert_contains "$ERR" "could not read the GitHub pull request outcome after the merge attempt" "it is not told"
  assert_contains "$ERR" "nothing watches it, so read it back on GitHub" "the next step is not told"
  assert_not_contains "$ERR" "remain recorded" "it says that something was recorded"
  pass "a merge that did not land, or cannot be read back, is told as such"
}

# --- 11: a merge with a task -------------------------------------------------

test_a_merge_with_a_task_is_as_before() {
  make_case with-task
  view '.statusCheckRollup = []'
  held "Merge $PR_URL"
  printf '# none\n' > "$MAIN/data/projects.md"
  task "$MAIN" task-x1
  run_args task-x1 "$PR_URL"
  merged "with a task"
  assert_equals "gh pr view $PR_URL --json headRefOid -q .headRefOid
gh pr view $PR_URL --json state,isDraft,mergeable,mergeStateStatus,headRefOid,baseRefName,statusCheckRollup
gh api repos/acme/widgets/branches/main
gh api --paginate repos/acme/widgets/rules/branches/main
gh pr merge 9 --repo acme/widgets --match-head-commit $HEAD_SHA --squash
gh api graphql" "$(sed 's/^gh api graphql.*/gh api graphql/' "$CASE/forge.log")" "the forge calls changed"
  assert_contains "$ERR" "with every unwaived required check reported and every unwaived check green at head $HEAD_SHA" \
    "the words for an empty list changed"
  assert_grep "pr=$PR_URL" "$MAIN/state/task-x1.meta" "the pull request was not recorded"
  assert_present "$MAIN/state/task-x1.check.sh" "the merge watch was not armed"
  assert_absent "$LOG" "a merge with a task left a line for one without"
  pass "a merge with a task asks, records and says what it did before"
}

# --- the checks that config/expected-checks names, on both ways ---------------

expects() {  # <line>...: what main, the top home, has in the file
  printf '%s\n' "$@" > "$MAIN/config/expected-checks"
}

make_way() {  # <task, or no-task> <case>
  WAY=$1
  make_case "$2-$1"
  [ "$WAY" = no-task ] || task "$MAIN" task-x1
}

merge_way() {  # [<argument>...]
  if [ "$WAY" = task ]; then
    run_args task-x1 "$PR_URL" "$@"
  else
    merge "$@"
  fi
}

test_an_expected_check_that_has_not_reported_refuses() {
  local way
  for way in task no-task; do
    make_way "$way" expected
    expects '# what has to report' '' 'github.com/Acme/Widgets Back end'
    view '.statusCheckRollup = []'
    merge_way
    refused "$way, no check ran" "required check 'Back end' has not reported at head $HEAD_SHA"
    echo 'gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)' > "$CASE/no-plan"
    merge_way
    refused "$way, a plan without branch protection" "required check 'Back end' has not reported at head $HEAD_SHA"
    view '.statusCheckRollup = [{__typename: "CheckRun", name: "back end", status: "COMPLETED", conclusion: "SUCCESS"}]'
    merge_way
    refused "$way, a name in other capitals" "required check 'Back end' has not reported at head $HEAD_SHA"
  done
  pass "a check that is expected for the repository and has not reported refuses, with a task and without"
}

test_an_expected_check_that_reported_is_judged() {
  local way
  for way in task no-task; do
    make_way "$way" expected-reported
    expects 'github.com/acme/widgets Back end' 'github.com/acme/widgets ci'
    view '.statusCheckRollup += [.statusCheckRollup[0] | .name = "Back end"]'
    merge_way
    merged "$way, reported and green"
    make_way "$way" expected-red
    expects 'github.com/acme/widgets Back end'
    view '.statusCheckRollup += [.statusCheckRollup[0] | .name = "Back end" | .conclusion = "FAILURE"]'
    merge_way
    refused "$way, reported and red" "check 'Back end' is not green"
    view '.statusCheckRollup[1] |= (.status = "IN_PROGRESS" | .conclusion = "")'
    merge_way
    refused "$way, still running" "check 'Back end' is not green"
  done
  pass "an expected check that reported merges when it is green, and refuses when it is red or still runs"
}

test_a_repository_without_an_expected_check_is_as_before() {
  local way
  for way in task no-task; do
    make_way "$way" expected-elsewhere
    expects 'github.com/acme/widgets-two Back end' 'git.example/acme/widgets Back end'
    view '.statusCheckRollup = []'
    merge_way
    merged "$way, lines of other repositories"
    [ "$way" = task ] || assert_contains "$ERR" "no checks ran" "an empty list is not told"
  done
  pass "a line about another repository changes nothing"
}

test_the_expected_checks_of_the_top_home_count_in_every_home() {
  make_case expected-top
  view '.statusCheckRollup = []'
  printf 'github.com/acme/widgets Back end\n' > "$MATE/config/expected-checks"
  merge
  merged "a file in a home below"
  expects 'github.com/acme/widgets Front end'
  : > "$CASE/forge.log"
  LOG="$MATE/data/merges-without-task.jsonl"
  RC=0
  ERR=$(run_from "$MATE" --no-task "$PR_URL" --expected-head "$HEAD_SHA" 2>&1 >/dev/null) || RC=$?
  refused "from a home below" "required check 'Front end' has not reported at head $HEAD_SHA"
  assert_not_contains "$ERR" "Back end" "the file of the home below was read"
  pass "every home reads the expected checks of the top home, and no other file"
}

test_a_damaged_file_of_expected_checks_refuses() {
  local way line file
  for way in task no-task; do
    make_way "$way" expected-damaged
    file="$MAIN/config/expected-checks"
    for line in 'github.com/acme/widgets' 'acme/widgets ci' 'github.com/acme/widgets/x ci' \
      'github.com/acme/widgets  ci' 'github.com/acme/widgets ci ' ' github.com/other/thing ci' $'github.com/other/thing\tci'; do
      expects '# a comment' "$line"
      merge_way
      refused "$way, line '$line'" "error: PR merge refused - line 2 of the expected checks \"$file\" is not \"<host>/<owner>/<repo> <check name>\""
    done
    mv "$file" "$CASE/real"
    ln -s "$CASE/nowhere" "$file"
    merge_way
    refused "$way, a link" "error: PR merge refused - the expected checks \"$file\" cannot be read"
    make_way "$way" expected-folder
    mkdir "$MAIN/config/expected-checks"
    merge_way
    refused "$way, a folder" "error: PR merge refused - the expected checks \"$MAIN/config/expected-checks\" cannot be read"
    make_way "$way" expected-config
    mv "$MAIN/config" "$CASE/real"
    : > "$MAIN/config"
    merge_way
    refused "$way, no config folder but a file" "error: PR merge refused - the expected checks \"$MAIN/config/expected-checks\" cannot be read"
  done
  pass "a file of expected checks that is damaged or cannot be read refuses, whatever repository the bad line names"
}

test_allow_missing_lets_one_expected_check_through() {
  make_way task expected-waived
  view '.statusCheckRollup = []'
  expects 'github.com/acme/widgets Back end'
  merge_way --allow-missing "Back end"
  merged "the one that is waived"
  make_way task expected-waived-one
  view '.statusCheckRollup = []'
  expects 'github.com/acme/widgets Back end' 'github.com/acme/widgets lint'
  merge_way --allow-missing "Back end"
  refused "another one is missing too" "required check 'lint' has not reported at head $HEAD_SHA"
  assert_not_contains "$ERR" "required check 'Back end'" "the waived check still refuses"
  pass "with a task, --allow-missing lets exactly the named expected check through"
}

if [ "$#" -gt 0 ]; then
  fm_test_run "$@"
else
  fm_test_run \
    test_the_control_case_merges \
    test_a_merge_commit_can_be_asked_for \
    test_options_that_waive_or_change_something_are_refused \
    test_only_a_method_goes_to_the_forge \
    test_the_head_is_required \
    test_only_github_is_taken \
    test_the_whole_option_is_attended_only \
    test_presence_is_read_again_before_the_merge \
    test_the_supervision_branch_is_refused \
    test_the_repository_must_be_a_registered_project \
    test_a_registry_that_cannot_be_read_refuses \
    test_projects_that_cannot_be_compared_are_named \
    test_only_the_origin_of_a_clone_counts \
    test_the_home_s_own_checkout_counts_under_its_folder_name \
    test_a_task_record_that_names_it_refuses \
    test_a_ready_report_that_nobody_recorded_refuses \
    test_other_pull_requests_and_other_lines_do_not_refuse \
    test_a_record_or_home_that_cannot_be_read_refuses \
    test_a_home_on_another_machine_is_named \
    test_a_row_held_for_the_captain_refuses \
    test_rows_that_are_not_a_held_question_do_not_refuse \
    test_a_backlog_that_cannot_be_read_refuses \
    test_a_fork_is_refused \
    test_the_live_checks_hold \
    test_a_watch_that_is_not_cleared_refuses \
    test_a_state_that_github_still_computes_is_read_again \
    test_an_empty_list_of_checks_is_told \
    test_a_merge_that_cannot_be_written_down_refuses \
    test_nothing_is_left_in_state \
    test_two_runs_do_not_both_reach_the_forge \
    test_a_merge_that_did_not_land_is_not_reported_as_landed \
    test_a_merge_with_a_task_is_as_before \
    test_an_expected_check_that_has_not_reported_refuses \
    test_an_expected_check_that_reported_is_judged \
    test_a_repository_without_an_expected_check_is_as_before \
    test_the_expected_checks_of_the_top_home_count_in_every_home \
    test_a_damaged_file_of_expected_checks_refuses \
    test_allow_missing_lets_one_expected_check_through
fi

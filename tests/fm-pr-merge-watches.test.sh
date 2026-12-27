#!/usr/bin/env bash
# Tests for standing watches in bin/fm-pr-merge.sh: a merge is refused while a
# watch covers the pull request and the home that keeps the watch has not cleared
# the pull request's current head, or when that cannot be known.
#
# Every home here is a throwaway directory and every forge command is a fake.
# With names as arguments, only those test functions run.
# shellcheck disable=SC2016 # single quotes hold jq programs and literal record text
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_git_identity fmtest fmtest@example.invalid

PR_MERGE="$ROOT/bin/fm-pr-merge.sh"
TMP_ROOT=$(fm_test_tmproot fm-pr-merge-watches)
command -v jq >/dev/null 2>&1 || fail "these tests read the fakes' JSON with the real jq, which was not found"

REPO=github.com/acme/widgets
PR_URL=https://github.com/acme/widgets/pull/9
MR_URL=https://gitlab.example/group/project/-/merge_requests/7
HEAD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
OLD_SHA=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
NEXT_SHA=cccccccccccccccccccccccccccccccccccccccc

# One task copy serves every case: its HEAD is on a remote-tracking ref, as a
# pushed task's is.
WORKTREE="$TMP_ROOT/wt"
fm_git_init_commit "$WORKTREE"
git -C "$WORKTREE" update-ref refs/remotes/origin/main "$(git -C "$WORKTREE" rev-parse HEAD)"

# --- the fake forge ----------------------------------------------------------

# The fakes log each call on one line and answer from files in $FM_TEST_CASE:
#   view.json    what `gh pr view` shows, rest.json what the REST API shows
#   pages        the list of changed files, one JSON array for each page
#   page-fails   the list ends with an error after its first page
#   on-files/    moved over the case folder once the list was read
#   on-update/   moved over the case folder by a branch update
#   on-files-away  becomes the top home's away record once the list was read
# `gh pr merge` refuses a head that is not the one in rest.json, as GitHub does.
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/gh" <<'SH'
#!/usr/bin/env bash
cd "$FM_TEST_CASE" || exit 9
printf 'gh %s\n' "${*//$'\n'/ }" >> forge.log
case "$*" in
  "pr view "*statusCheckRollup*) cat view.json ;;
  "pr view "*headRefOid*) jq -r .headRefOid view.json ;;
  "pr view "*isDraft*) cat view.json ;;
  "pr merge "*)
    cp main/data/watch-overrides.jsonl overrides-at-merge 2>/dev/null
    case " $* " in
      *" --match-head-commit $(jq -r .head.sha rest.json) "*) ;;
      *) echo 'error: head out of date' >&2; exit 1 ;;
    esac
    ;;
  "api graphql"*) printf 'state=MERGED\nmerged=true\nqueued=false\nbase=main\n' ;;
  "api --method PUT "*/update-branch*) cp -R on-update/. . ;;
  "api --method GET --hostname github.com repos/"*"/files?per_page=100 --jq "*" --paginate")
    if [ -f page-fails ]; then
      head -n 1 pages | jq -c "$8"
      echo 'gh: Bad Gateway (HTTP 502)' >&2
      exit 1
    fi
    jq -c "$8" pages
    [ ! -d on-files ] || cp -R on-files/. .
    [ ! -f on-files-away ] || mv on-files-away main/state/.afk-contract
    ;;
  "api --method GET --hostname github.com repos/"*" --jq "*) jq -r "$8" rest.json ;;
  "api "*merge_queue*) ;;
  "api "*/rules/branches/*) printf '[]\n' ;;
  "api "*/branches/*)
    printf '{"name":"main","protected":false,"protection":{"enabled":false,"required_status_checks":{"enforcement_level":"off","contexts":[],"checks":[]}}}\n'
    ;;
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
    fi
    ;;
esac
SH
chmod +x "$FAKEBIN/gh" "$FAKEBIN/gh-axi" "$FAKEBIN/glab"

# write_pr <folder> <head> <merge state> [<base>]: the pull request's two views.
write_pr() {
  printf '{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"%s","headRefOid":"%s","baseRefName":"%s","statusCheckRollup":[{"__typename":"CheckRun","name":"ci","status":"COMPLETED","conclusion":"SUCCESS"}]}\n' \
    "$3" "$2" "${4:-main}" > "$1/view.json"
  write_rest "$1" "$2" "${4:-main}" 1
}

write_rest() {  # <folder> <head> <base> <number of changed files>
  printf '{"number":9,"state":"open","merged":false,"head":{"sha":"%s"},"base":{"ref":"%s"},"changed_files":%s}\n' \
    "$2" "$3" "$4" > "$1/rest.json"
}

# changes <file>...: the pull request changes these files.
changes() {
  jq -cn '$ARGS.positional | map({filename: ., status: "modified"})' --args "$@" > "$CASE/pages"
  write_rest "$CASE" "$HEAD_SHA" main "$#"
}

# --- homes and records -------------------------------------------------------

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

below() {  # <home> <parent home, or remote>: bind it, without a registry line
  printf '%s\n' "${1##*/}" > "$1/.fm-secondmate-home"
  if [ "$2" = remote ]; then
    printf 'schema=fm-secondmate-parent.v1\nroute=remote\nparent_host=farbox\n'
  else
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$2"
  fi > "$1/.fm-secondmate-parent"
}

listed() {  # <home> <parent home>: bind it, and put it in the parent's registry
  below "$1" "$2"
  printf -- '- %s - test (home: %s; scope: test; projects: none; added 2026-01-01)\n' \
    "${1##*/}" "$1" >> "$2/data/secondmates.md"
}

# make_case <name>: a main home with two secondmate homes, mate and security, and
# a green pull request that changes one file.
make_case() {
  CASE="$TMP_ROOT/$1"
  MAIN="$CASE/main"
  MATE="$CASE/mate"
  SECURITY="$CASE/security"
  make_home "$MAIN"
  make_home "$MATE"
  make_home "$SECURITY"
  listed "$MATE" "$MAIN"
  listed "$SECURITY" "$MAIN"
  write_pr "$CASE" "$HEAD_SHA" CLEAN
  changes .github/workflows/ci.yml
}

# watch <home> <id> [<jq edit>]: a record on .github/ of the pull request's base.
watch() {
  mkdir -p "$1/data/watches"
  jq -cn --arg id "$2" --arg pr "$PR_URL" --arg head "$HEAD_SHA" --arg old "$OLD_SHA" '
    def clear($at; $k): {pr: $pr, head: $at, k: $k, verdict: "read", by: "x", at: "now", text: "x"};
    def on($paths): .triggers[0].paths = $paths;
    def head_only: .triggers = [{k: 1, kind: "head", pr: $pr}];
    {v: 1, id: $id, title: "Title", then: "Look again", next_k: 9, next_n: 90,
     triggers: [{k: 1, kind: "paths", repo: "github.com/acme/widgets", branch: "main",
                 paths: [".github/"], seen: ("1" * 40)}], hits: [], clears: []}
    | '"${3:-.}" > "$1/data/watches/$2.json" || fail "the record edit is not valid: ${3:-.}"
  chmod 0600 "$1/data/watches/$2.json"
}

# leave_home <home>: the captain goes away in that home.
leave_home() {
  FM_HOME="$1" "$ROOT/bin/fm-afk-contract.sh" enter --words 'merge what is green' >/dev/null \
    || fail "could not write the away record of $1"
}

# --- running and judging -----------------------------------------------------

# run_merge <home> [args...]: merge the pull request; sets RC and ERR.
run_merge() {
  local home=$1
  shift
  run_url "$home" "$PR_URL" "$@"
}

run_url() {  # <home> <url> [args...]
  local home=$1
  shift
  : > "$CASE/forge.log"
  RC=0
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" HOME="$CASE/user-home" \
    FM_PR_GITHUB_MERGEABLE_RETRY_DELAY=1 FM_TEST_CASE="$CASE" PATH="$FAKEBIN:$PATH" \
    "$PR_MERGE" task-x1 "$@" > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
  ERR=$(cat "$CASE/stderr")
}

merge_calls() {
  grep -E '^(gh pr merge|glab mr merge) ' "$CASE/forge.log" || true
}

# refused <what> <text>...: the merge stopped with these texts, and no merge
# command ran.
refused() {
  local what=$1 text
  shift
  [ -z "$(merge_calls)" ] || fail "$what: a merge command ran: $(merge_calls)"
  [ "$RC" -ne 0 ] || fail "$what: the merge was not refused: $ERR"
  for text in "$@"; do
    assert_contains "$ERR" "$text" "$what: the refusal does not say it"
  done
}

not_cleared() {  # <what> <home>/<watch> [<trigger>]
  refused "$1" "error: refusing to merge $PR_URL" \
    "watch $2, trigger ${3:-1}, is not cleared at head $HEAD_SHA"
}

merged() {  # <what>
  [ "$RC" -eq 0 ] || fail "$1: the merge should succeed: $ERR"
  assert_equals "gh pr merge 9 --repo acme/widgets --match-head-commit $HEAD_SHA --squash" \
    "$(merge_calls)" "$1: the merge command is another one"
}

# asked_as_today <what>: the forge calls of a merge that no watch is about.
asked_as_today() {
  assert_equals "gh pr view $PR_URL --json headRefOid -q .headRefOid
gh pr view $PR_URL --json state,isDraft,mergeable,mergeStateStatus,headRefOid,baseRefName,statusCheckRollup
gh api repos/acme/widgets/branches/main
gh api --paginate repos/acme/widgets/rules/branches/main
gh pr merge 9 --repo acme/widgets --match-head-commit $HEAD_SHA --squash
gh api graphql" "$(sed 's/^gh api graphql.*/gh api graphql/' "$CASE/forge.log")" "$1: the forge calls changed"
}

# --- finding the homes and records -------------------------------------------

test_a_home_that_cannot_be_found_refuses() {
  make_case homes-missing
  mv "$SECURITY" "$CASE/elsewhere"
  run_merge "$MATE"
  refused "registered home missing" \
    "error: PR merge refused - the watches of this machine cannot be listed: registered local Firstmate home is unavailable: $SECURITY"
  run_merge "$MAIN"
  refused "registered home missing, main" "the watches of this machine cannot be listed: "
  make_case homes-registry
  printf -- '- broken\n' >> "$MAIN/data/secondmates.md"
  run_merge "$MATE"
  refused "registry line malformed" \
    "the watches of this machine cannot be listed: malformed local Firstmate registry entry in $MAIN/data/secondmates.md"
  make_case homes-parent
  printf 'not-a-binding\n' > "$MATE/.fm-secondmate-parent"
  run_merge "$MATE"
  refused "parent file malformed" \
    "the watches of this machine cannot be listed: cannot resolve the root Firstmate home"
  pass "a missing home, a malformed registry and a malformed parent file refuse every merge"
}

test_a_home_that_lost_its_parent_file_refuses() {
  local leaf
  make_case lost-parent
  watch "$MAIN" ci
  mv "$MATE/.fm-secondmate-parent" "$CASE/gone"
  run_merge "$MATE"
  refused "parent file lost" \
    "error: PR merge refused - the watches of this machine cannot be listed: the secondmate home \"$MATE\" lost its parent file .fm-secondmate-parent" \
    "its parent home writes that file back by seeding the home again (bin/fm-home-seed.sh, "
  : > "$MATE/config/watch-block-off"
  run_merge "$MATE"
  refused "off file in a home that is no top home" "lost its parent file"
  assert_not_contains "$ERR" "the watch block is off" "a home without its parent file switched the block off"
  leaf="$CASE/leaf"
  make_home "$leaf"
  listed "$leaf" "$MATE"
  run_merge "$leaf"
  refused "parent file lost one level up" "the secondmate home \"$MATE\" lost its parent file"
  pass "a home whose way to the top home is lost refuses, and an off file there counts for nothing"
}

test_a_folder_that_cannot_be_listed_refuses() {
  make_case folder
  mkdir "$CASE/other"
  ln -s "$CASE/other" "$SECURITY/data/watches"
  run_merge "$MATE"
  refused "linked folder" "error: PR merge refused - the folder \"$SECURITY/data/watches\" cannot be read"
  # Root reads through any mode, so the second half has nothing to show there.
  if [ "$(id -u)" -ne 0 ]; then
    make_case folder-closed
    mkdir "$SECURITY/data/watches"
    chmod 000 "$SECURITY/data/watches"
    run_merge "$MATE"
    chmod 755 "$SECURITY/data/watches"
    refused "closed folder" "the folder \"$SECURITY/data/watches\" cannot be read"
  fi
  pass "a watch folder that cannot be listed refuses"
}

# spoiled <what> <reason>: after the record of security/w1 was spoiled.
spoiled() {
  run_merge "$MATE"
  refused "$1" "error: PR merge refused - watch record \"$SECURITY/data/watches/w1.json\" cannot be used: $2; its home can check it with: bin/fm-watches.sh list"
}

test_a_record_that_cannot_be_used_refuses_every_merge() {
  local file
  make_case record
  file="$SECURITY/data/watches/w1.json"
  other_repo='.triggers[0].repo = "github.com/acme/other"'
  watch "$SECURITY" w1 "$other_repo"
  chmod 0644 "$file"
  spoiled "mode 0644" "not a private file"
  watch "$SECURITY" w1 "$other_repo"
  ln "$file" "$CASE/second-name"
  spoiled "two hard links" "not a private file"
  mv "$file" "$CASE/real"
  ln -s "$CASE/real" "$file"
  spoiled "a link" "not a private file"
  mv "$file" "$CASE/link"
  watch "$SECURITY" w1 "$other_repo"
  head -c 66000 /dev/zero | tr '\0' ' ' >> "$file"
  spoiled "over 64 KiB" "too large"
  printf '{' > "$file"
  spoiled "not JSON" "not valid JSON"
  watch "$SECURITY" w1 "$other_repo | .triggers[0].kind = \"unknown\""
  spoiled "unknown kind" "unknown field value"
  watch "$SECURITY" w1 "$other_repo | .v = 2"
  spoiled "newer version" "written by a newer version"
  pass "a record that cannot be used refuses every merge, whatever it is about, and is named"
}

test_records_of_other_homes_are_read() {
  make_case other-homes
  watch "$SECURITY" ci
  run_merge "$MATE"
  not_cleared "record of a sibling" security/ci
  run_merge "$MAIN"
  not_cleared "record of a home below" security/ci
  mv "$SECURITY/data/watches" "$MAIN/data/watches"
  run_merge "$MATE"
  not_cleared "record of the top home" main/ci
  pass "a watch kept in any home of this machine refuses, from whichever home the merge runs"
}

test_s1_own_records_are_read_in_a_home_nobody_lists() {
  local stray
  make_case unlisted
  stray="$CASE/stray"
  make_home "$stray"
  below "$stray" "$MAIN"
  watch "$stray" ci
  run_merge "$stray"
  not_cleared "own record of an unlisted home" stray/ci
  mv "$stray/data/watches" "$SECURITY/data/watches"
  run_merge "$stray"
  not_cleared "another home's record, from an unlisted home" security/ci
  pass "S1: a home its parent does not list reads its own records and those of the others"
}

# --- what is an open hit -----------------------------------------------------

test_a_watched_change_refuses() {
  make_case changed
  watch "$SECURITY" ci
  run_merge "$MATE"
  not_cleared "changed file" security/ci
  assert_contains "$ERR" 'changed: ".github/workflows/ci.yml"' "the changed file is not named"
  changes docs/a .github/x docs/b
  jq -c '.[1] = {filename: "docs/x", previous_filename: ".github/x", status: "renamed"}' "$CASE/pages" > "$CASE/next"
  mv "$CASE/next" "$CASE/pages"
  run_merge "$MATE"
  not_cleared "file moved out" security/ci
  assert_contains "$ERR" 'changed: ".github/x"' "the old name of a moved file is not named"
  changes .github/y
  jq -c '.[0] += {previous_filename: "docs/y", status: "renamed"}' "$CASE/pages" > "$CASE/next"
  mv "$CASE/next" "$CASE/pages"
  run_merge "$MATE"
  not_cleared "file moved in" security/ci
  printf '%s\n' '[{"filename":"docs/a"}]' '[{"filename":".github/z","status":"removed"}]' > "$CASE/pages"
  write_rest "$CASE" "$HEAD_SHA" main 2
  run_merge "$MATE"
  not_cleared "file on the second page" security/ci
  pass "a changed, moved or deleted watched file refuses, on any page of the list"
}

# GitHub lists a submodule, and a link, as one entry with the folder's own name.
test_s2_an_entry_in_place_of_a_folder_refuses() {
  local entry
  make_case s2
  watch "$SECURITY" ci 'on([".github/", "vendor/lib/"])'
  for entry in \
    '{"filename":".github","status":"added","patch":"@@ -0,0 +1 @@\n+text"}' \
    '{"filename":"vendor/lib","status":"modified","patch":"@@ -1 +1 @@\n-Subproject commit 1111\n+Subproject commit 2222"}' \
    '{"filename":"vendor/lib","status":"added","patch":"@@ -0,0 +1 @@\n+../elsewhere\n\\ No newline at end of file"}'; do
    printf '[%s]\n' "$entry" > "$CASE/pages"
    write_rest "$CASE" "$HEAD_SHA" main 1
    run_merge "$MATE"
    not_cleared "entry $entry" security/ci
  done
  changes .githubx vendor/library docs/.github
  run_merge "$MATE"
  merged "names that only look alike"
  pass "S2: a plain file, a submodule or a link in place of a watched folder refuses"
}

test_the_repo_is_compared_without_regard_to_capitals() {
  make_case capitals
  watch "$SECURITY" ci
  run_url "$MATE" https://github.com/ACME/Widgets/pull/9
  refused "capitals in the address" "watch security/ci, trigger 1, is not cleared at head $HEAD_SHA"
  pass "a repository written with other capitals is the same repository"
}

test_a_list_of_files_that_is_not_whole_refuses() {
  local short="error: PR merge refused - the changed files of $PR_URL could not be read in full"
  make_case list
  watch "$SECURITY" ci
  watch "$MAIN" also 'on(["docs/"])'
  changes src/a
  write_rest "$CASE" "$HEAD_SHA" main 2
  run_merge "$MATE"
  refused "one entry fewer" "$short (1 of 2), and 2 watches cover this branch"
  changes src/a
  : > "$CASE/page-fails"
  run_merge "$MATE"
  refused "a page fails" "$short, and 2 watches cover this branch"
  mv "$CASE/page-fails" "$CASE/page-failed"
  mkdir "$CASE/on-files"
  write_rest "$CASE/on-files" "$NEXT_SHA" main 1
  run_merge "$MATE"
  refused "head changes during the read" "$short, and 2 watches cover this branch"
  write_rest "$CASE/on-files" "$HEAD_SHA" other 1
  changes src/a
  run_merge "$MATE"
  refused "base changes during the read" "$short, and 2 watches cover this branch"
  pass "a list cut short, a failed page, and a head or base that moves refuse, never read as no match"
}

test_auto_merge_refuses_under_a_watch() {
  local text="auto-merge is refused"
  make_case auto
  watch "$SECURITY" ci
  changes src/a
  run_merge "$MATE" --attended-override -- --auto --squash
  refused "auto on a watched branch" "$text"
  run_merge "$MATE" --allow-watch security/ci --attended-override -- --auto --squash
  refused "auto with the flag" "$text"
  watch "$SECURITY" ci 'head_only | .clears = [clear($head; [1])]'
  run_merge "$MATE" --attended-override -- --auto --squash
  refused "auto on a pull request that a watch names" "$text"
  watch "$SECURITY" ci '.triggers[0].branch = "other"'
  run_merge "$MATE" --attended-override -- --auto --squash
  [ "$RC" -eq 0 ] || fail "auto without a watch: the merge should succeed: $ERR"
  pass "auto-merge is refused on a watched branch or a named pull request, cleared or not"
}

test_a_named_pull_request_needs_a_clear() {
  make_case named
  watch "$SECURITY" gate 'head_only'
  run_merge "$MATE"
  not_cleared "head trigger" security/gate
  assert_not_contains "$(cat "$CASE/forge.log")" "/files" "the files were read for a head trigger"
  watch "$SECURITY" gate '.triggers = [{k: 3, kind: "person", text: "x"}]
    | .hits = [{n: 1, k: 3, at: "now", row: null, text: "x", pr: $pr}]'
  run_merge "$MATE"
  not_cleared "hit that a person recorded" security/gate 3
  pass "a pull request named by a head trigger or a recorded hit refuses until it is cleared"
}

test_s16_a_missing_or_closed_hit_does_not_let_through() {
  make_case s16
  watch "$SECURITY" ci '.hits = [range(1; 21) | {n: ., k: 1, at: "now", row: null, head: $old,
    pr: "https://github.com/acme/widgets/pull/\(100 + .)"}]'
  run_merge "$MATE"
  not_cleared "twenty hits of others and none for this one" security/ci
  watch "$SECURITY" ci '.hits = [{n: 1, k: 1, at: "now", row: null, head: $head, pr: $pr,
    closed: {verdict: "read", by: "x", at: "now", text: "x"}}]'
  run_merge "$MATE"
  not_cleared "a closed hit without a clear" security/ci
  pass "S16: the merge decides from triggers and clears, never from a hit that is missing or closed"
}

# A record that watches files and commands of its own machine: a changed file, one
# that cannot be read, a pipe that would hold whoever opens it, and a tool.
watch_files() {  # <home> <id> [<jq edit>]
  printf 'x\n' > "$CASE/changed"
  printf 'x\n' > "$CASE/closed"
  chmod 000 "$CASE/closed"
  [ -p "$CASE/pipe" ] || mkfifo "$CASE/pipe"
  watch "$1" "$2" '.triggers = [
      {k: 1, kind: "hash", files: [("changed", "closed", "pipe", "gone") | {path: ("'"$CASE"'/" + .), seen: ("a" * 64)}]},
      {k: 2, kind: "exists", name: "gh", there: false}, {k: 3, kind: "exists", name: "'"$CASE"'/changed", there: false}]
    | '"${3:-.}"
}

test_a_watch_on_files_opens_nothing_and_refuses_nothing() {
  local home start
  make_case files
  for home in "$SECURITY" "$MATE"; do
    watch_files "$home" tools
    start=$SECONDS
    run_merge "$MATE"
    merged "watch on files in $home"
    asked_as_today "watch on files in $home"
    [ $((SECONDS - start)) -lt 20 ] || fail "a pipe named in a record held the merge"
    assert_not_contains "$ERR$(cat "$CASE/stdout")" "$CASE/changed" "a path of a record was printed"
    assert_equals '["aaaaaaaa","aaaaaaaa","aaaaaaaa","aaaaaaaa"]' \
      "$(jq -c '[.triggers[0].files[].seen[:8]]' "$home/data/watches/tools.json")" "the merge changed the record"
  done
  pass "S15: a merge opens no file that a record names, and such a watch by itself refuses nothing"
}

test_a_recorded_hit_of_a_watch_on_files_refuses() {
  local k
  for k in 1 2; do
    make_case "files-hit-$k"
    watch_files "$SECURITY" tools ".hits = [{n: 1, k: $k, at: \"now\", row: null, text: \"x\", pr: \$pr}]"
    run_merge "$MATE"
    not_cleared "recorded hit of trigger $k" security/tools "$k"
    watch_files "$SECURITY" tools ".hits = [{n: 1, k: $k, at: \"now\", row: null, text: \"x\", pr: \$pr,
      closed: {verdict: \"read\", by: \"x\", at: \"now\", text: \"x\"}}]"
    run_merge "$MATE"
    not_cleared "closed hit without a clear" security/tools "$k"
    watch_files "$SECURITY" tools ".hits = [{n: 1, k: $k, at: \"now\", row: null, text: \"x\", pr: \$pr}]
      | .clears = [clear(\$head; [$k])]"
    run_merge "$MATE"
    merged "cleared hit of trigger $k"
  done
  pass "a hit of a watch on files that names the pull request refuses it until it is cleared"
}

test_changes_that_no_watch_is_about_merge() {
  make_case elsewhere
  watch "$SECURITY" ci '.triggers[0].branch = "release"'
  watch "$SECURITY" other '.triggers[0].repo = "github.com/acme/other"'
  watch "$SECURITY" gate '.triggers = [{k: 1, kind: "head", pr: "https://github.com/acme/widgets/pull/90"}]'
  run_merge "$MATE"
  merged "other branch, repository and pull request"
  asked_as_today "records about something else"
  watch "$SECURITY" ci 'on(["ab*ba", "docs/"])'
  changes aba src/docs/x
  run_merge "$MATE"
  merged "files that are not watched"
  pass "a change that no watch is about merges, and asks the forge nothing more"
}

test_a_machine_without_records_merges_as_today() {
  make_case no-records
  run_merge "$MATE"
  merged "no records"
  asked_as_today "no records"
  assert_not_contains "$ERR" "note: " "no records: something more was printed"
  pass "a machine without records makes the same forge calls as before, and no note is printed"
}

# --- what a clear covers -----------------------------------------------------

test_a_clear_covers_one_pull_request_head_and_trigger() {
  make_case clears
  watch "$SECURITY" ci '.clears = [clear($old; [1])]'
  run_merge "$MATE"
  not_cleared "clear for an older head" security/ci
  assert_contains "$ERR" "last clear for this pull request: $OLD_SHA (https://$REPO/compare/$OLD_SHA...$HEAD_SHA)" \
    "the way from the last clear to this head is not shown"
  watch "$SECURITY" ci '.clears = [clear($head; [1]) | .pr = "https://github.com/acme/widgets/pull/90"]'
  run_merge "$MATE"
  not_cleared "clear for another pull request" security/ci
  watch "$SECURITY" ci '.triggers += [{k: 2, kind: "head", pr: $pr}] | .clears = [clear($head; [2])]'
  run_merge "$MATE"
  not_cleared "clear for another trigger" security/ci
  assert_not_contains "$ERR" "last clear" "a clear of another trigger is shown as if it were of this one"
  watch "$SECURITY" ci '.triggers += [.triggers[0] | .k = 7] | .clears = [clear($head; [1])]'
  run_merge "$MATE"
  not_cleared "trigger added after the clear" security/ci 7
  assert_not_contains "$ERR" "trigger 1," "the cleared trigger is refused too"
  pass "a clear covers only its own pull request, head and triggers"
}

test_a_cleared_head_merges_and_is_pinned() {
  make_case cleared
  watch "$SECURITY" ci '.clears = [clear($head; [1])]'
  run_merge "$MATE"
  merged "cleared at this head"
  mkdir "$CASE/on-files"
  write_rest "$CASE/on-files" "$NEXT_SHA" main 1
  # The list is whole, and the head moves only after the pull request was read.
  printf '#!/usr/bin/env bash\n"%s/gh" "$@"\nrc=$?\ncase "$*" in "api --method GET "*/pulls/9\\ --jq*) cp "%s/moved.json" "%s/rest.json" ;; esac\nexit "$rc"\n' \
    "$FAKEBIN" "$CASE" "$CASE" > "$CASE/gh"
  mv "$CASE/on-files/rest.json" "$CASE/moved.json"
  chmod +x "$CASE/gh"
  FAKEBIN="$CASE:$FAKEBIN" run_merge "$MATE"
  [ "$RC" -ne 0 ] || fail "a push after the comparison was merged"
  assert_equals "gh pr merge 9 --repo acme/widgets --match-head-commit $HEAD_SHA --squash" \
    "$(merge_calls)" "push after the comparison: the forge did not get the compared head"
  pass "a cleared head merges, and the forge gets exactly that head"
}

# behind: the pull request is behind its base, and an update makes a new head.
behind() {
  write_pr "$CASE" "$HEAD_SHA" BEHIND
  mkdir -p "$CASE/on-update"
  write_pr "$CASE/on-update" "$NEXT_SHA" CLEAN
}

test_update_branch_needs_a_new_clear() {
  make_case update-cleared
  watch "$SECURITY" ci '.clears = [clear($head; [1])]'
  behind
  run_merge "$MATE" --update-branch
  refused "update of a cleared pull request" "the live head is \"$NEXT_SHA\", not the expected head $HEAD_SHA" \
    "note: updating the branch makes a new head"
  assert_contains "$(cat "$CASE/forge.log")" "/update-branch" "the branch was not updated"
  make_case update-open
  watch "$SECURITY" ci
  behind
  run_merge "$MATE" --update-branch
  not_cleared "update of an open hit" security/ci
  assert_not_contains "$(cat "$CASE/forge.log")" "/update-branch" "the branch was updated before the refusal"
  pass "a branch update ends the clear, and an open hit refuses before the update"
}

test_the_new_head_of_an_update_is_compared_again() {
  make_case update-compared
  watch "$SECURITY" ci
  changes src/a
  behind
  printf '[{"filename":".github/new"}]\n' > "$CASE/on-update/pages"
  run_merge "$MATE" --update-branch
  refused "watched file after the update" "watch security/ci, trigger 1, is not cleared at head $NEXT_SHA"
  make_case update-clean
  watch "$SECURITY" ci
  changes src/a
  behind
  run_merge "$MATE" --update-branch
  [ "$RC" -eq 0 ] || fail "an update that touches nothing watched should merge: $ERR"
  assert_contains "$(merge_calls)" "--match-head-commit $NEXT_SHA" "the new head was not merged"
  pass "the head that an update makes is compared before it is merged"
}

# --- what the refusal says ---------------------------------------------------

test_s3_file_names_are_printed_as_ascii_and_cut() {
  local long
  make_case s3
  watch "$SECURITY" ci
  long=$(printf '%0300d' 0)
  # U+202E, U+0085, U+2028, an escape code and U+1F600, as bytes. The names are
  # listed in order, so the "!" puts this one first.
  changes $'.github/!\342\200\256evil\302\205\342\200\250\033[31m\360\237\230\200' ".github/$long" \
    .github/3 .github/4 .github/5 .github/6 .github/7
  run_merge "$MATE"
  not_cleared "names from outside" security/ci
  assert_contains "$ERR" '".github/!\u202eevil\u0085\u2028\u001b[31m\ud83d\ude00"' "the name is not written in ASCII"
  assert_not_contains "$ERR" "$(printf '%0193d' 0)" "a long name was not cut"
  assert_contains "$ERR" " and 2 more" "more than five names are not counted"
  assert_not_contains "$ERR" ".github/7" "more than five names are printed"
  assert_equals "" "$(sed -n '/^error: refusing/,$p' <<< "$ERR" | LC_ALL=C tr -d '\n\040-\176')" \
    "the refusal holds other bytes than printable ASCII"
  pass "S3: file names are printed as ASCII, at most 200 characters and five of them"
}

test_s4_the_refusal_does_not_hand_over_the_key() {
  make_case s4
  watch "$SECURITY" ci
  run_merge "$MATE"
  not_cleared "refusal" security/ci
  assert_contains "$ERR" "kept in \"$SECURITY\"; ask that home to read this change" "the keeping home is not named"
  assert_contains "$ERR" "--allow-watch security/ci is only for the captain's own word that names this pull request and this watch" \
    "the line on --allow-watch does not say whose word it needs"
  assert_not_contains "$ERR" "fm-watches.sh" "the refusal hands over a command"
  assert_not_contains "$ERR" "watch-block-off" "the refusal names the off file"
  printf '{' > "$SECURITY/data/watches/ci.json"
  run_merge "$MATE"
  refused "unreadable record" "cannot be used"
  assert_not_contains "$ERR" "watch-block-off" "the refusal of an unreadable record names the off file"
  pass "S4: the refusal asks for a read, and names neither the clear command nor the off file"
}

test_text_of_a_record_is_never_run_opened_or_printed() {
  local bad text
  make_case hostile
  mkdir "$CASE/user-home"
  text='$(touch ~/ran) `touch ~/ran`; ../../x'
  watch "$SECURITY" ci '.title = "'"$text"'" | .then = .title | .triggers[0].text = .title
    | .triggers[0].paths = ["$(touch ran)/", "`id`*x"]'
  run_merge "$MATE"
  merged "record with shell text"
  assert_not_contains "$ERR$(cat "$CASE/stdout")" "touch" "text of a record was printed"
  changes '$(touch ran)/x'
  run_merge "$MATE"
  not_cleared "watched path with shell text" security/ci
  assert_not_contains "$ERR" "../../x" "text of a record was printed"
  for bad in '.title = "a\u001b[31mSECRET"' '.triggers[0].text = "a\u202eSECRET"' \
    '.triggers[0].paths = ["../SECRET"]' '.triggers[0].paths = ["*" * 60 + "SECRET"]' \
    '.triggers[0].pr = "$(touch ran)SECRET"' '.id = "../SECRET"'; do
    watch "$SECURITY" ci "$bad"
    run_merge "$MATE"
    refused "record with $bad" "cannot be used: unknown field value"
    assert_not_contains "$ERR" SECRET "a value of a refused record was printed"
    assert_not_contains "$ERR" $'\033' "a control code was printed"
  done
  assert_absent "$CASE/user-home/ran" "text of a record was run"
  assert_absent "$PWD/ran" "a watched path was run"
  pass "text of a record runs nothing, opens nothing and is not printed"
}

test_homes_that_cannot_be_seen_are_named() {
  make_case remote-below
  printf -- '- far - test (host: elsewhere; root: /srv/far; home: /srv/far; scope: test; projects: none; added 2026-01-01)\n' \
    >> "$MAIN/data/secondmates.md"
  run_merge "$MATE"
  merged "remote home below"
  assert_contains "$ERR" "note: watches of homes on other machines are not read from here: far;" "the remote home is not named"
  make_case remote-above
  below "$MATE" remote
  run_merge "$MATE"
  merged "remote parent"
  assert_contains "$ERR" "not read from here: the parent home on another machine" "the remote parent is not named"
  watch "$MATE" ci
  run_merge "$MATE"
  not_cleared "own record below a remote parent" mate/ci
  pass "a home on another machine is named in one line, and the merge goes on"
}

# --- letting one watch through -----------------------------------------------

test_allow_watch_is_refused_while_away() {
  local reason="error: --allow-watch is attended-only"
  make_case allow-away-own
  watch "$SECURITY" ci
  leave_home "$MATE"
  run_merge "$MATE" --allow-watch security/ci
  refused "away in this home" "$reason" "a watch must be cleared by the home that keeps it"
  make_case allow-away-top
  watch "$SECURITY" ci
  leave_home "$MAIN"
  run_merge "$MATE" --allow-watch security/ci
  refused "away in the top home only" "$reason" "a watch must be cleared by the home that keeps it"
  [ ! -s "$CASE/forge.log" ] || fail "the forge was asked before the captain's presence"
  make_case allow-away-unreadable
  watch "$SECURITY" ci
  ln -s "$CASE/nowhere" "$MAIN/state/.afk-contract"
  run_merge "$MATE" --allow-watch security/ci
  refused "away record is a link" "$reason" "cannot be known"
  make_case allow-remote
  below "$MATE" remote
  watch "$MATE" ci
  run_merge "$MATE" --allow-watch mate/ci
  refused "parent on another machine" "$reason" "is on another machine"
  assert_absent "$MATE/data/watch-overrides.jsonl" "a refused override left a line"
  pass "--allow-watch is refused while the captain is away, or when that cannot be known"
}

test_s9_presence_is_read_again_before_the_merge() {
  make_case allow-leaves
  watch "$SECURITY" ci
  leave_home "$MAIN"
  mv "$MAIN/state/.afk-contract" "$CASE/on-files-away"
  run_merge "$MATE" --allow-watch security/ci
  assert_present "$MAIN/state/.afk-contract" "the list of files was never read"
  refused "leaves after the comparison" "error: --allow-watch is attended-only"
  assert_absent "$MATE/data/watch-overrides.jsonl" "a refused override left a line"
  pass "S9: a captain who leaves after the comparison is seen before the merge command"
}

test_allow_watch_lets_one_watch_through_and_leaves_it_open() {
  local before
  make_case allow
  watch "$SECURITY" ci
  before=$(cat "$SECURITY/data/watches/ci.json")
  run_merge "$MAIN" --allow-watch security/ci
  merged "the captain is present"
  assert_equals "$before" "$(cat "$SECURITY/data/watches/ci.json")" "the override changed the record"
  assert_equals "task-x1 $PR_URL $HEAD_SHA security/ci" \
    "$(jq -r '"\(.task) \(.pr) \(.head) \(.watch)"' "$CASE/overrides-at-merge")" \
    "the override was not on record when the merge command ran"
  assert_equals '["head","pr","task","time","watch"]' "$(jq -c keys "$MAIN/data/watch-overrides.jsonl")" "the line has other fields"
  run_merge "$MAIN"
  not_cleared "the next merge without the flag" security/ci
  watch "$SECURITY" ci '.clears = [clear($head; [1])]'
  run_merge "$MAIN" --allow-watch security/ci
  merged "a flag that is not needed"
  assert_equals 1 "$(grep -c '' "$MAIN/data/watch-overrides.jsonl")" "a flag that waived nothing left a line"
  pass "--allow-watch lets one watch through, writes it down first and leaves the watch open"
}

test_an_override_that_cannot_be_written_down_refuses() {
  make_case allow-no-log
  watch "$SECURITY" ci
  mkdir "$MATE/data/watch-overrides.jsonl"
  run_merge "$MATE" --allow-watch security/ci
  refused "the log is a folder" "error: PR merge refused - the use of --allow-watch could not be written down"
  make_case allow-linked-log
  watch "$SECURITY" ci
  ln -s "$CASE/target" "$MATE/data/watch-overrides.jsonl"
  run_merge "$MATE" --allow-watch security/ci
  refused "the log is a link" "could not be written down"
  assert_absent "$CASE/target" "the line was written through a link"
  pass "an override that cannot be written down refuses"
}

test_allow_watch_covers_exactly_one_watch() {
  local twin
  make_case allow-two
  watch "$SECURITY" ci
  watch "$SECURITY" ci-too
  watch "$MAIN" ci
  run_merge "$MATE" --allow-watch security/ci
  not_cleared "a second watch" security/ci-too
  not_cleared "the same id in another home" main/ci
  assert_not_contains "$ERR" "watch security/ci, " "the waived watch is still refused"
  make_case allow-twin
  twin="$CASE/deep/security"
  make_home "$twin"
  listed "$twin" "$MATE"
  watch "$SECURITY" ci
  watch "$twin" ci
  run_merge "$MATE" --allow-watch security/ci
  not_cleared "two homes with one name" security/ci
  assert_contains "$ERR" "--allow-watch security/ci names watches of 2 homes, so it waives none" "the two homes are not told"
  pass "--allow-watch covers one watch of one home"
}

test_allow_watch_has_one_strict_form() {
  local value
  make_case allow-form
  watch "$SECURITY" ci
  run_merge "$MATE" --allow-watch security/ci --allow-watch main/ci
  refused "given twice" "error: --allow-watch may be specified only once"
  run_merge "$MATE" --allow-watch=security/ci
  refused "joined value" "error: --allow-watch requires a separate <home>/<watch-id> argument"
  for value in '' ci security/ /ci security/ci/x '*/ci' 'security/*' ../ci 'security/CI'; do
    run_merge "$MATE" --allow-watch "$value"
    refused "value '$value'" "error: --allow-watch requires <home>/<watch-id>"
  done
  run_merge "$MATE" --allow-watch
  refused "no value" "error: --allow-watch requires <home>/<watch-id>"
  pass "--allow-watch is given once, as <home>/<watch-id>"
}

test_allow_watch_waives_nothing_else() {
  make_case allow-unreadable
  watch "$SECURITY" ci
  watch "$SECURITY" w1
  chmod 0644 "$SECURITY/data/watches/w1.json"
  run_merge "$MATE" --allow-watch security/ci
  refused "unreadable record beside it" "cannot be used: not a private file"
  run_merge "$MATE" --allow-watch security/w1
  refused "the unreadable record itself" "cannot be used: not a private file"
  make_case allow-short-list
  watch "$SECURITY" ci
  write_rest "$CASE" "$HEAD_SHA" main 2
  run_merge "$MATE" --allow-watch security/ci
  refused "list cut short" "could not be read in full (1 of 2)"
  make_case allow-red-check
  watch "$SECURITY" ci
  jq -c '.statusCheckRollup[0].conclusion = "FAILURE"' "$CASE/view.json" > "$CASE/next"
  mv "$CASE/next" "$CASE/view.json"
  run_merge "$MATE" --allow-watch security/ci
  refused "red check" "check 'ci' is not green"
  assert_absent "$MATE/data/watch-overrides.jsonl" "a refused merge left a line"
  pass "--allow-watch never waives something unreadable or a red check"
}

test_allow_watch_never_releases_a_captain_hold() {
  command -v tasks-axi >/dev/null 2>&1 || { pass "skip: tasks-axi not found"; return 0; }
  make_case allow-held
  watch "$SECURITY" ci
  FM_HOME="$MATE" "$ROOT/bin/fm-tasks-axi.sh" add task-x1 "Held task" > "$CASE/add" 2>&1 \
    || fail "could not add the task: $(cat "$CASE/add")"
  FM_HOME="$MATE" "$ROOT/bin/fm-captain-hold.sh" hold task-x1 --reason "approval pending" > "$CASE/hold" 2>&1 \
    || fail "could not hold the task: $(cat "$CASE/hold")"
  run_merge "$MATE" --allow-watch security/ci
  refused "captain hold" "task task-x1 is still held for the captain"
  pass "--allow-watch never releases a captain hold"
}

# --- the off file ------------------------------------------------------------

test_only_the_top_home_switches_the_block_off() {
  local note
  make_case off
  watch "$SECURITY" ci
  : > "$MATE/config/watch-block-off"
  : > "$SECURITY/config/watch-block-off"
  run_merge "$MATE"
  not_cleared "off file in secondmate homes" security/ci
  : > "$MAIN/config/watch-block-off"
  note="note: the watch block is off (\"$MAIN/config/watch-block-off\")"
  run_merge "$MATE"
  merged "off file in the top home"
  assert_contains "$ERR" "$note" "the note is missing"
  asked_as_today "off file in the top home"
  printf '{' > "$SECURITY/data/watches/ci.json"
  run_merge "$MAIN"
  merged "off file with a broken record"
  assert_contains "$ERR" "$note" "the note is not printed each time"
  pass "the off file counts only in the top home, skips the whole block and is told each time"
}

# --- other forges and the way up ---------------------------------------------

test_another_forge_refuses_only_what_cannot_be_read() {
  make_case gitlab
  printf '{"iid":7,"state":"opened","detailed_merge_status":"mergeable","has_conflicts":false,"blocking_discussions_resolved":true,"sha":"%s","head_pipeline":{"sha":"%s","status":"success"},"merge_when_pipeline_succeeds":false,"merge_after":null}\n' \
    "$HEAD_SHA" "$HEAD_SHA" > "$CASE/mr.json"
  watch "$SECURITY" ci
  chmod 0644 "$SECURITY/data/watches/ci.json"
  run_url "$MATE" "$MR_URL"
  refused "GitLab with an unusable record" "cannot be used: not a private file"
  chmod 0600 "$SECURITY/data/watches/ci.json"
  run_url "$MATE" "$MR_URL"
  [ "$RC" -eq 0 ] || fail "GitLab: the merge should succeed: $ERR"
  assert_equals "glab mr merge 7 -R https://gitlab.example/group/project --sha $HEAD_SHA --yes" \
    "$(merge_calls)" "GitLab: the merge command changed"
  pass "a merge on another forge is refused only for what cannot be read"
}

# With the block off, a home with a damaged identity file still merges, so this is
# where a landed merge that cannot be reported to the parent has to say so.
test_a_landed_merge_that_cannot_be_reported_says_so() {
  make_case unreported
  printf 'bad name\n' > "$MATE/.fm-secondmate-home"
  run_merge "$MATE"
  refused "damaged identity file" "the home marker of \"$MATE\" cannot be read"
  : > "$MAIN/config/watch-block-off"
  run_merge "$MATE"
  merged "damaged identity file, block off"
  assert_contains "$ERR" "merged $PR_URL but could not report it upward" "the lost report is not told"
  pass "a landed merge that cannot be reported upward says so"
}

if [ "$#" -gt 0 ]; then
  fm_test_run "$@"
else
  fm_test_run \
    test_a_home_that_cannot_be_found_refuses \
    test_a_home_that_lost_its_parent_file_refuses \
    test_a_folder_that_cannot_be_listed_refuses \
    test_a_record_that_cannot_be_used_refuses_every_merge \
    test_records_of_other_homes_are_read \
    test_s1_own_records_are_read_in_a_home_nobody_lists \
    test_a_watched_change_refuses \
    test_s2_an_entry_in_place_of_a_folder_refuses \
    test_the_repo_is_compared_without_regard_to_capitals \
    test_a_list_of_files_that_is_not_whole_refuses \
    test_auto_merge_refuses_under_a_watch \
    test_a_named_pull_request_needs_a_clear \
    test_s16_a_missing_or_closed_hit_does_not_let_through \
    test_a_watch_on_files_opens_nothing_and_refuses_nothing \
    test_a_recorded_hit_of_a_watch_on_files_refuses \
    test_changes_that_no_watch_is_about_merge \
    test_a_machine_without_records_merges_as_today \
    test_a_clear_covers_one_pull_request_head_and_trigger \
    test_a_cleared_head_merges_and_is_pinned \
    test_update_branch_needs_a_new_clear \
    test_the_new_head_of_an_update_is_compared_again \
    test_s3_file_names_are_printed_as_ascii_and_cut \
    test_s4_the_refusal_does_not_hand_over_the_key \
    test_text_of_a_record_is_never_run_opened_or_printed \
    test_homes_that_cannot_be_seen_are_named \
    test_allow_watch_is_refused_while_away \
    test_s9_presence_is_read_again_before_the_merge \
    test_allow_watch_lets_one_watch_through_and_leaves_it_open \
    test_an_override_that_cannot_be_written_down_refuses \
    test_allow_watch_covers_exactly_one_watch \
    test_allow_watch_has_one_strict_form \
    test_allow_watch_waives_nothing_else \
    test_allow_watch_never_releases_a_captain_hold \
    test_only_the_top_home_switches_the_block_off \
    test_another_forge_refuses_only_what_cannot_be_read \
    test_a_landed_merge_that_cannot_be_reported_says_so
fi

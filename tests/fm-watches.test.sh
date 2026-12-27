#!/usr/bin/env bash
# Behavioral coverage for standing watches: bin/fm-watches.sh and the shared
# reader bin/fm-watches-lib.sh. Every home is a throwaway one, and the forge is a
# fake gh that answers from a model file, records each call, and refuses any call
# that is not a GET on github.com.
# shellcheck disable=SC2016 # single quotes hold jq programs and child scripts
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-watches)
WATCHES="$ROOT/bin/fm-watches.sh"
REPO=github.com/acme/widgets
REAL_DATE=$(command -v date)
FAKEBIN=$(fm_fakebin "$TMP_ROOT/fake")
ln -s /bin/bash "$FAKEBIN/claude"
export GH_DIR="$TMP_ROOT/gh"
mkdir -p "$GH_DIR"

# --- the fake forge ----------------------------------------------------------

# model.json: {tip, page, commits: [{sha, parents, files, cut}], pulls: [{number,
# state, merged_at, merge_commit_sha, base, repo, head, names, files, cut, moves}]}
# with commits in the order they reach the branch. `cut` leaves the last file out
# of the list only; `moves` changes the head once the list was read; a call whose
# path matches the expression in $GH_DIR/fails ends with the text in $GH_DIR/says,
# and one that matches $GH_DIR/hangs gets no answer in time.
cat > "$FAKEBIN/gh" <<'SH'
#!/usr/bin/env bash
set -u
printf '%s\n' "${*//$'\n'/ }" | tee -a "$GH_DIR/all" >> "$GH_DIR/log"
if [ "$1 $2 $3 $4 $5" != "api --method GET --hostname github.com" ] || [ "$7" != --jq ]; then
  printf 'BAD %s\n' "$*" >> "$GH_DIR/all"
  exit 9
fi
path=$6 filter=$8 paginate=${9:-}
hits() { [ -s "$GH_DIR/$1" ] && printf '%s\n' "$path" | grep -qE -f "$GH_DIR/$1"; }
! hits hangs || exec sleep 60
if hits fails; then
  cat "$GH_DIR/says" >&2
  exit 1
fi
pages=$(jq -c --arg path "$path" '
  def pages($size): . as $all | if length == 0 then []
    else range(0; length; $size) | $all[. : . + $size] end;
  def listed: if .cut then .files[:-1] else .files end;
  def total($field): map(.[$field]) | add // 0;
  def view: {number, state: (if .state == "open" then "open" else "closed" end),
    merged: (.merged_at != null), merged_at, merge_commit_sha, changed_files: (.files | length),
    head: {sha: .head}, base: {ref: .base, repo: {full_name: .repo}}};
  . as $m | ($m.page // 100) as $size
  | ($path | split("?")) as [$bare, $q] | ($bare | split("/")) as $p
  | if $p[3] == "git" then {object: {sha: $m.tip}}
    elif $p[3] == "compare" then ($p[4] | split("...")) as [$from, $to]
      | ($m.commits | map(.sha) | index($from)) as $at
      | ($m.commits | .[(if $at == null then 0 else $at + 1 end):]) as $new
      | $new | pages($size)
      | {status: (if $at == null then "diverged" else "ahead" end), total_commits: ($new | length),
         commits: map({sha, parents: (.parents | map({sha: .}))})}
    elif $p[3] == "commits" and $p[5] == "pulls" then $p[4] as $sha
      | [$m.pulls[] | select(.merge_commit_sha == $sha or any(.names[]?; . == $sha)) | view]
    elif $p[3] == "commits" then $p[4] as $sha
      | $m.commits[] | select(.sha == $sha) | . as $c | listed | pages($size)
      | {sha: $sha, files: ., stats: {additions: ($c.files | total("additions")), deletions: ($c.files | total("deletions"))}}
    elif $p[3] == "pulls" and $p[4] == null then ($q | capture("base=(?<b>[^&]*)").b) as $base
      | [$m.pulls[] | select(.state == "open" and .base == $base) | view] | pages($size)
    elif $p[3] == "pulls" and $p[5] == "files" then
      $m.pulls[] | select(.number == ($p[4] | tonumber)) | listed | pages($size)
    elif $p[3] == "pulls" then $m.pulls[] | select(.number == ($p[4] | tonumber)) | view
    else empty end' "$GH_DIR/model.json") || exit 1
[ -n "$pages" ] || { echo '{"message":"Not Found"}'; echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
[ "$paginate" = --paginate ] || pages=$(printf '%s\n' "$pages" | head -n 1)
case "$path" in
  *files*)
    jq '(.pulls[] | select(.moves) | .head) |= "f" * 40' "$GH_DIR/model.json" > "$GH_DIR/next"
    mv "$GH_DIR/next" "$GH_DIR/model.json"
    ;;
esac
printf '%s\n' "$pages" | jq -rc "$filter"
SH
chmod +x "$FAKEBIN/gh"

sha() { printf '%040x' "$1"; }

model() {  # <jq-edit> [jq-args...]
  local edit=$1
  shift
  { jq "$@" "$edit" "$GH_DIR/model.json" > "$GH_DIR/next" && mv "$GH_DIR/next" "$GH_DIR/model.json"; } \
    || fail "the fake forge's model could not be changed: $edit"
}

forge_new() {  # the branch starts at commit 1
  : > "$GH_DIR/fails"
  : > "$GH_DIR/hangs"
  : > "$GH_DIR/log"
  echo 'gh: Bad Gateway (HTTP 502)' > "$GH_DIR/says"
  jq -n --arg one "$(sha 1)" '{tip: $one, commits: [{sha: $one, parents: [], files: []}], pulls: []}' > "$GH_DIR/model.json"
}

names_json() { jq -cn '$ARGS.positional | map({filename: ., additions: 1, deletions: 0})' --args "$@"; }

land() {  # <n> <parents: "1" or "1 7"> <file>...: a commit that becomes the tip
  local n=$1 parents=$2 parent list='[]'
  shift 2
  for parent in $parents; do list=$(jq -c --arg p "$(sha "$parent")" '. + [$p]' <<< "$list"); done
  model '.tip = $sha | .commits += [{sha: $sha, parents: $parents, files: $files}]' \
    --arg sha "$(sha "$n")" --argjson parents "$list" --argjson files "$(names_json "$@")"
}

pull() {  # <number> <open|merged|closed> <head n> <merge commit n or 0> <file>...
  local number=$1 state=$2 head=$3 merge=$4
  shift 4
  model '.pulls += [{number: $number, state: (if $state == "open" then "open" else "closed" end),
      merged_at: (if $state == "merged" then "2026-01-01T00:00:00Z" else null end),
      merge_commit_sha: $merge, base: "main", repo: "acme/widgets", head: $head, files: $files}]' \
    --argjson number "$number" --arg state "$state" --arg head "$(sha "$head")" \
    --arg merge "$(sha "$merge")" --argjson files "$(names_json "$@")"
}

# --- homes and commands ------------------------------------------------------

# A home whose test is not about rows keeps its backlog by hand: that is quicker.
new_home() {  # <name> [by-hand]: prints a fresh home
  local home="$TMP_ROOT/homes/$1"
  mkdir -p "$home/data" "$home/state" "$home/config"
  fm_test_tasks_toml "$home/.tasks.toml"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$home/data/backlog.md"
  [ -z "${2:-}" ] || printf 'manual\n' > "$home/config/backlog-backend"
  printf '%s\n' "$home"
}

below() {  # <child> <parent> <id>: bind child to parent, without a registry line
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$2" > "$1/.fm-secondmate-parent"
  printf '%s\n' "$3" > "$1/.fm-secondmate-home"
}

listed() {  # <child> <parent> <id>
  below "$@"
  printf -- '- %s - test (home: %s; scope: test; projects: none; added 2026-01-01)\n' "$3" "$1" >> "$2/data/secondmates.md"
}

w() {  # <home> <args...>: run the script; sets OUT and RC
  local home=$1
  shift
  RC=0
  OUT=$(FM_HOME="$home" PATH="$FAKEBIN:$PATH" "$WATCHES" "$@" 2>&1) || RC=$?
}

ok() {  # <home> <args...>
  w "$@"
  [ "$RC" -eq 0 ] || fail "fm-watches ${*:2} failed ($RC): $OUT"
}

refused() {  # <text> <home> <args...>: refuses with <text>, and changes no record
  local text=$1 before after
  shift
  before=$(all_records "$1")
  "${RUN:-w}" "$@"
  after=$(all_records "$1")
  [ "$RC" -ne 0 ] || fail "fm-watches ${*:2} was not refused: $OUT"
  assert_contains "$OUT" "$text" "fm-watches ${*:2} gave another reason"
  assert_equals "$before" "$after" "a refused fm-watches $2 changed a record"
}

all_records() { find "$1/data/watches" -name '*.json' -exec cat {} + 2>/dev/null; }

# Run as the session that holds the home's lock: a shell named like a harness.
keeper() {  # <home> <args...>
  local home=$1
  shift
  RC=0
  OUT=$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID FM_HOME="$home" PATH="$FAKEBIN:$PATH" "$FAKEBIN/claude" -c '
    printf "%s\n" "$$" > "$FM_HOME/state/.lock"
    "$@"
    exit $?' claude "$WATCHES" "$@" 2>&1) || RC=$?
}

keeper_ok() {
  keeper "$@"
  [ "$RC" -eq 0 ] || fail "fm-watches ${*:2} failed for the keeper ($RC): $OUT"
}

check() {  # <home>: sets OUT to standard output alone, as the watcher reads it
  OUT=$(FM_HOME="$1" PATH="$FAKEBIN:$PATH" "$WATCHES" check 2>/dev/null) || true
}

# The same, with a clock that is <seconds> ahead.
check_later() {  # <home> <seconds>
  mkdir -p "$1/bin"
  printf '#!/bin/bash\n[ "$*" = +%%s ] || exec %q "$@"\necho $(($(%q +%%s) + %s))\n' \
    "$REAL_DATE" "$REAL_DATE" "$2" > "$1/bin/date"
  chmod +x "$1/bin/date"
  OUT=$(FM_HOME="$1" PATH="$1/bin:$FAKEBIN:$PATH" "$WATCHES" check 2>/dev/null) || true
}

silent() {  # <home> <why>
  check "$1"
  [ -z "$OUT" ] || fail "$2: $OUT"
}

lib() {  # <home> <expression> [args...]: run one library expression
  local home=$1 expression=$2
  shift 2
  RC=0
  OUT=$(FM_HOME="$home" PATH="$FAKEBIN:$PATH" bash -c 'set -u; . "$0"; '"$expression" \
    "$ROOT/bin/fm-watches-lib.sh" "$@" 2>&1) || RC=$?
}

record() {  # <id> [jq-edit]: a valid record with one trigger of each kind
  jq -cn --arg id "$1" --arg one "$(sha 1)" '{v: 1, id: $id, title: "Title", then: "Look again",
    next_k: 4, next_n: 1, triggers: [
      {k: 1, kind: "paths", repo: "github.com/acme/widgets", branch: "main", paths: [".github/"], seen: $one},
      {k: 2, kind: "head", pr: "https://github.com/acme/other/pull/5"},
      {k: 3, kind: "person", text: "The vendor changed its terms"}], hits: [], clears: []}
    | '"${2:-.}"
}

put() {  # <home> <id> [jq-edit]
  mkdir -p "$1/data/watches"
  record "$2" "${3:-.}" > "$1/data/watches/$2.json"
  chmod 0600 "$1/data/watches/$2.json"
}

put_paths() { put "$1" "$2" "del(.triggers[1,2]) | ${3:-.}"; }

get() { jq -c "$3" "$1/data/watches/$2.json"; }  # <home> <id> <filter>

row() { FM_HOME="$1" "$ROOT/bin/fm-tasks-axi.sh" show "$2" --full 2>&1; }  # <home> <row>

# --- the record --------------------------------------------------------------

test_record_form_is_strict() {
  local home edit
  home=$(new_home form)
  put "$home" good
  lib "$home" 'fm_watches_record_read "$1" good && printf "%s" "$FM_WATCHES_RECORD" | jq -r .id' "$home/data/watches/good.json"
  assert_equals good "$OUT" "a valid record was not read"
  while IFS= read -r edit; do
    [ -n "$edit" ] || continue
    put "$home" bad "$edit"
    lib "$home" 'fm_watches_record_read "$1" bad && echo accepted || printf "%s" "$FM_WATCHES_ERROR"' "$home/data/watches/bad.json"
    assert_equals "unknown field value" "$OUT" "a record was accepted with $edit"
  done <<'EDITS'
.extra = 1
.id = "other"
.title = "two\nlines"
.title = "right\u202eto left"
.title = "line\u2028separator"
.title = "nul\u0000"
.title = "x" * 201
.next_k = 3
.next_n = 0
.triggers = []
.triggers[1].k = 1
.triggers[0].kind = "hash"
.triggers[0].kind = "exists"
.triggers[0].kind = "unknown"
.triggers[0].extra = 1
.triggers[0].seen = "0000001"
.triggers[0].paths = []
.triggers[0].paths = ["/etc/passwd"]
.triggers[0].paths = ["../x"]
.triggers[0].paths = ["a/../b"]
.triggers[0].paths = ["a//b"]
.triggers[0].paths = ["./a"]
.triggers[0].paths = ["a*b*c"]
.triggers[0].paths = ["*" * 60]
.triggers[0].paths = ["a*/"]
.triggers[0].paths = ["a\u0007b"]
.triggers[1].pr = "https://github.com/acme/other/issues/5"
.triggers[1].pr = "https://gitlab.com/acme/other/-/merge_requests/5"
.triggers[2].text = null
.topic = "a b"
.hits = [{n: 1, k: 1, at: "now", row: null}]
.next_n = 2 | .hits = [{n: 1, k: 1, at: "now", row: null, head: "abc"}]
.clears = [{pr: "https://github.com/acme/other/pull/5", head: "abc", k: [2], verdict: "read", by: "main", at: "now", text: "x"}]
.clears = [{pr: "https://github.com/acme/other/pull/5", head: ("0" * 40), k: [2], verdict: "fine", by: "main", at: "now", text: "x"}]
EDITS
  pass "a record outside the strict form is not valid"
}

test_s10_repo_and_branch_have_a_strict_form() {
  local home edit
  home=$(new_home s10)
  forge_new
  while IFS= read -r edit; do
    put_paths "$home" bad ".triggers[0]$edit"
    lib "$home" 'fm_watches_record_read "$1" bad && echo accepted || printf "%s" "$FM_WATCHES_ERROR"' "$home/data/watches/bad.json"
    assert_equals "unknown field value" "$OUT" "a record was accepted with $edit"
  done <<'EDITS'
.repo = "acme/widgets"
.repo = "github.com/acme"
.repo = "github.com/acme/.."
.repo = "github.com/-acme/widgets"
.repo = "github.com/acme/widgets/pull/7?x="
.repo = "github.com/acme/wid gets"
.repo = "example.com/acme/widgets"
.branch = ""
.branch = "a/../b"
.branch = "a?b"
.branch = "a#b"
.branch = "a%2eb"
.branch = "-a"
.branch = "/a"
.branch = "a/"
.branch = "a//b"
.branch = "a b"
.branch = "$(id)"
EDITS
  rm -f "$home/data/watches/bad.json"
  refused "unknown field value" "$home" add w1 --title T --then L --review 2027-01-31 --paths "$REPO" 'main?x=1' --path a
  refused "unknown field value" "$home" add w1 --title T --then L --review 2027-01-31 --paths 'github.com/acme/..' main --path a
  assert_equals "" "$(cat "$GH_DIR/log")" "a refused repo or branch reached the forge"
  pass "S10: repo and branch have a strict form, checked before any forge call"
}

test_r1_a_hit_names_only_a_row_of_its_own_watch() {
  local home row
  home=$(new_home r1)
  hit_row() { put "$home" w1 '.next_n = 3 | .hits = [{n: 2, k: 3, at: "x", text: "x", row: "'"$1"'"}]'; }
  hit_row watch-w1-hit-2
  ok "$home" list w1
  FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" add important-task "Not a watch" >/dev/null || fail "no unrelated row"
  for row in important-task watch-w1 watch-w2-hit-2 watch-w1-hit- watch-w1-hit-0 watch-w1-hit-2x \
    'watch-w1-hit-2 important-task' xwatch-w1-hit-2; do
    hit_row "$row"
    RUN=keeper refused "unknown field value" "$home" clear w1 --hit 2 --read --text x
  done
  assert_contains "$(row "$home" important-task)" "state: queued" "an unrelated row was closed"
  pass "R1: a hit's row is a row of its own watch"
}

test_r2_a_pull_request_field_holds_one_url() {
  local home two field
  home=$(new_home r2 by-hand)
  forge_new
  two='https://github.com/acme/other/pull/1 https://github.com/acme/other/pull/2'
  for field in '.triggers[1].pr = $two' '.hits = [{n: 1, k: 3, at: "x", pr: $two}] | .next_n = 2' \
    '.clears = [{pr: $two, head: "'"$(sha 9)"'", k: [1], verdict: "read", by: "main", at: "x", text: "x"}]'; do
    rm -f "$home/state/.watches-told"
    put "$home" w1 "\"$two\" as \$two | $field"
    check "$home"
    assert_contains "$OUT" "unknown field value" "two URLs passed as one in $field"
    assert_equals "" "$(cat "$GH_DIR/log")" "a forge call was made for $field"
  done
  refused "unknown field value" "$home" add w2 --title T --then L --review 2027-01-31 --head-of "$two"
  pass "R2: a pull request field holds exactly one URL"
}

test_record_file_must_be_private_whole_and_small() {
  local home file
  home=$(new_home file)
  file="$home/data/watches/w1.json"
  reason() {
    lib "$home" 'fm_watches_record_read "$1" w1 && echo accepted || printf "%s" "$FM_WATCHES_ERROR"' "$file"
    assert_contains "$OUT" "$1" "$2"
  }
  put "$home" w1
  chmod 0644 "$file"
  reason "not a private file" "a record others can read was accepted"
  put "$home" w1
  ln "$file" "$home/data/second-name"
  reason "not a private file" "a record with a second name was accepted"
  rm -f "$home/data/second-name"
  mv "$file" "$home/data/elsewhere"
  ln -s "$home/data/elsewhere" "$file"
  reason "not a private file" "a link was accepted"
  rm -f "$file"
  put "$home" w1
  head -c 65537 /dev/zero | tr '\0' ' ' >> "$file"
  reason "too large" "a record over 64 KiB was accepted"
  put "$home" w1
  record w1 >> "$file"
  reason "not valid JSON" "two documents in one file were accepted"
  printf '{' > "$file"
  reason "not valid JSON" "half a document was accepted"
  put "$home" w1 '.v = 2'
  reason "written by a newer version" "a newer record was not named as such"
  pass "a record file must be private, whole, small and of this version"
}

# --- comparing ---------------------------------------------------------------

matched() {  # <home> <paths-json> <files-json>: prints the result and the names
  record w1 ".triggers[0].paths = $2" > "$1/data/lines"
  printf '%s' "$3" > "$1/data/files"
  lib "$1" 'lines=$(jq -c "{home: \"main\", dir: \"d\", record: .}" "$1")
    fm_watches_match "$lines" github.com/acme/widgets main "" "" "$2"
    printf "%s %s" "$FM_WATCHES_RESULT" "$(jq -c "map(.files[])" <<< "$FM_WATCHES_MATCHES")"' "$1/data/lines" "$1/data/files"
}

test_s2_paths_are_compared_as_text() {
  local home
  home=$(new_home compare)
  expect() {  # <paths> <name> <result>
    matched "$home" "$1" "[{\"filename\": \"$2\"}]"
    assert_contains "$OUT" "$3 " "$1 against $2"
  }
  expect '[".github/"]' .github/workflows/ci.yml match
  expect '[".github/"]' .github match
  expect '[".github/"]' .githubx no-match
  expect '[".github/"]' docs/.github/x no-match
  expect '["a/b.sh"]' a/b.sh match
  expect '["a/b.sh"]' a/bxsh no-match
  expect '["a/b.sh"]' a/b.sh/c no-match
  expect '["bin/*.sh"]' bin/x/y.sh match
  expect '["ab*ba"]' aba no-match
  expect '["ab*ba"]' abba match
  expect '["a[b]*"]' ab no-match
  expect '["$(touch x)"]' '$(touch x)' match
  matched "$home" '["old/"]' '[{"filename": "new/a", "previous_filename": "old/a"}]'
  assert_equals 'match ["old/a"]' "$OUT" "a file moved out of a watched folder"
  pass "S2: a folder also matches an entry with its own name, and paths are plain text"
}

test_match_results_are_told_apart() {
  local home head
  home=$(new_home results)
  head=$(sha 9)
  record w1 '.clears = [{pr: "https://github.com/acme/widgets/pull/7", head: "'"$head"'", k: [1], verdict: "read", by: "main", at: "now", text: "x"}]
    | .next_n = 2 | .hits = [{n: 1, k: 3, at: "now", row: null, text: "x", pr: "https://github.com/acme/widgets/pull/8"}]' > "$home/data/lines"
  names_json .github/x > "$home/data/files"
  result() {  # <expected> <repo> <branch> <pr> <head> <files>
    local expected=$1
    shift
    lib "$home" 'lines=$(jq -c "{home: \"main\", dir: \"d\", record: .}" "$1"); shift
      fm_watches_match "$lines" "$@"
      printf "%s %s" "$FM_WATCHES_RESULT" "$(jq -c "map([.k, .cleared])" <<< "$FM_WATCHES_MATCHES")"' "$home/data/lines" "$@"
    assert_equals "$expected" "$OUT" "comparing $*"
  }
  result 'no-record []' github.com/acme/none main https://github.com/acme/none/pull/1 "$head" "$home/data/files"
  result 'no-record []' "$REPO" other https://github.com/acme/widgets/pull/7 "$head" "$home/data/files"
  result 'files-needed []' "$REPO" main https://github.com/acme/widgets/pull/7 "$head" ''
  result 'match [[1,true]]' "$REPO" main https://github.com/acme/widgets/pull/7 "$head" "$home/data/files"
  result 'match [[1,false]]' github.com/ACME/Widgets main https://github.com/acme/widgets/pull/7 "$(sha 8)" "$home/data/files"
  result 'match [[2,false]]' github.com/acme/other main https://github.com/ACME/other/pull/5 "$head" "$home/data/files"
  result 'match [[1,false],[3,false]]' "$REPO" main https://github.com/acme/widgets/pull/8 "$head" "$home/data/files"
  printf 'not json' > "$home/data/files"
  result 'unreadable []' "$REPO" main https://github.com/acme/widgets/pull/7 "$head" "$home/data/files"
  pass "no record, no match, a match, a missing list and a failed comparison are told apart"
}

# --- all homes ---------------------------------------------------------------

read_all() {  # <home>: prints "<home>/<id>" for each record, or the reason
  lib "$1" 'fm_watches_read_all && { printf "%s" "$FM_WATCHES_RECORDS" | jq -r ".home + \"/\" + .record.id"
      printf "skipped: %s\n" ${FM_WATCHES_SKIPPED[@]+"${FM_WATCHES_SKIPPED[@]}"}; } || printf "%s" "$FM_WATCHES_ERROR"'
}

test_s1_every_home_and_always_the_own_one_is_read() {
  local main mate stray
  main=$(new_home s1-main)
  mate=$(new_home s1-mate)
  stray=$(new_home s1-stray)
  listed "$mate" "$main" mate
  below "$stray" "$main" stray
  printf -- '- far - test (host: elsewhere; root: /srv/far; home: /srv/far; scope: test; projects: none; added 2026-01-01)\n' >> "$main/data/secondmates.md"
  put "$main" in-main
  put "$mate" in-mate
  put "$stray" in-stray
  read_all "$main"
  assert_equals "main/in-main mate/in-mate skipped: far" "$(tr '\n' ' ' <<< "$OUT" | sed 's/ $//')" "the main home read other records"
  read_all "$stray"
  assert_contains "$OUT" "stray/in-stray" "a home its parent does not list did not read its own records"
  assert_contains "$OUT" "mate/in-mate" "a home its parent does not list did not read the others"
  refused "not in its parent's registry" "$stray" add w1 --title T --then L --review 2027-01-31 --person P
  refused "not in its parent's registry" "$stray" arm
  assert_absent "$stray/state/watches.check.sh" "an unlisted home was armed"
  pass "S1: own records are always read, and a home nobody else reads may not add or arm"
}

test_r3_a_home_that_lost_its_parent_may_not_add_edit_or_arm() {
  local main lost child away
  local -a add=(--title T --then L --review 2027-01-31 --person P)
  main=$(new_home r3-main by-hand)
  lost=$(new_home r3-lost by-hand)
  child=$(new_home r3-child by-hand)
  away=$(new_home r3-away by-hand)
  listed "$lost" "$main" lost
  listed "$child" "$lost" child
  ok "$child" add before "${add[@]}"
  rm -f "$lost/.fm-secondmate-parent"
  refused "lost its parent" "$lost" add w1 "${add[@]}"
  refused "lost its parent" "$lost" arm
  assert_absent "$lost/state/watches.check.sh" "a home without its parent was armed"
  refused "lost its parent" "$child" add w1 "${add[@]}"
  RUN=keeper refused "lost its parent" "$child" edit before --then other
  # The home can still look at and work on what it has.
  ok "$child" hit before --trigger 1 --text "it happened"
  ok "$child" list
  assert_contains "$OUT" "watch before: " "list hides the records of a home that lost its way up"
  check "$child"
  assert_not_contains "$OUT" "cannot" "the check stopped in a home that lost its way up"
  keeper_ok "$child" clear before --hit 1 --read --text fine
  printf 'schema=fm-secondmate-parent.v1\nroute=remote\n' > "$away/.fm-secondmate-parent"
  printf 'away\n' > "$away/.fm-secondmate-home"
  ok "$away" add w1 "${add[@]}"
  pass "R3: a home whose way to the top home is broken may not add, edit or arm, but still lists, checks and clears; a remote parent is fine"
}

test_a_broken_record_anywhere_is_named() {
  local main mate
  main=$(new_home broken-main)
  mate=$(new_home broken-mate)
  listed "$mate" "$main" mate
  put "$mate" fine
  printf '{' > "$mate/data/watches/fine.json"
  read_all "$main"
  assert_contains "$OUT" "$mate/data/watches/fine.json" "the broken record was not named"
  assert_contains "$OUT" "not valid JSON" "the reason is missing"
  rm -f "$mate/data/watches/fine.json"
  put "$mate" Bad_Name
  read_all "$main"
  assert_contains "$OUT" "Bad_Name" "a record with an unusable name was passed over"
  rm -f "$mate/data/watches/Bad_Name.json"
  rmdir "$mate/data/watches"
  ln -s "$main/data" "$mate/data/watches"
  read_all "$main"
  assert_contains "$OUT" "mate" "a linked folder was read as a folder"
  pass "a record or folder that cannot be read is an error that names it"
}

test_s8_writer_keeps_the_readers_limits() {
  local main mate i
  main=$(new_home s8-main by-hand)
  mate=$(new_home s8-mate by-hand)
  listed "$mate" "$main" mate
  forge_new
  many() { jq -cn --argjson n "$1" '[range($n) | "p\(.)"]'; }
  put_paths "$mate" other ".triggers[0].paths = $(many 499)"
  ok "$main" add fits --title T --then L --review 2027-01-31 --paths "$REPO" main --path a
  refused "500 watched paths" "$main" add over --title T --then L --review 2027-01-31 --paths "$REPO" main --path a
  RUN=keeper refused "500 watched paths" "$main" edit fits --paths "$REPO" main --path b
  ok "$main" add elsewhere --title T --then L --review 2027-01-31 --paths github.com/acme/third main --path a
  put_paths "$mate" other ".triggers[0].paths = $(many 501)"
  read_all "$main"
  assert_contains "$OUT" "500 watched paths" "the reader passed over its own limit"
  rm -f "$mate/data/watches/other.json"
  i=0
  while [ "$i" -lt 98 ]; do
    i=$((i + 1))
    put "$main" "n$i"
  done
  refused "100 records" "$main" add over --title T --then L --review 2027-01-31 --person P
  put "$main" over
  read_all "$main"
  assert_contains "$OUT" "100 records" "the reader took 101 records"
  put_paths "$mate" big '.triggers[0].paths = [range(337) | tostring | ("0" * (190 - length)) + .]'
  RUN=keeper refused "too large" "$mate" edit big --person "$(printf '%0200d' 0)" --person "$(printf '%0200d' 1)"
  pass "S8: add and edit refuse what a reader would refuse"
}

# --- add, edit, retire -------------------------------------------------------

test_add_writes_a_private_record_and_one_row() {
  local home shown
  home=$(new_home add)
  forge_new
  land 2 1 README.md
  ok "$home" add ci --title 'CI changed (again)' --then 'Read it' --review 2027-01-31 --topic my-topic \
    --paths "$REPO" main --path .github/ --path 'bin/*.sh' --note 'why' --head-of "https://$REPO/pull/3" --person 'Terms change'
  assert_equals 600 "$(stat -c %a "$home/data/watches/ci.json" 2>/dev/null || stat -f %Lp "$home/data/watches/ci.json")" "the record is not private"
  assert_equals "ci.json" "$(ls -A "$home/data/watches")" "a temporary file was left behind"
  assert_equals "[\"paths\",\"$(sha 2)\",\"why\",[\".github/\",\"bin/*.sh\"]]" \
    "$(get "$home" ci '.triggers[0] | [.kind, .seen, .text, .paths]')" "the paths trigger was not written"
  assert_equals '[4,1,[1,2,3]]' "$(get "$home" ci '[.next_k, .next_n, [.triggers[].k]]')" "the triggers are not numbered"
  shown=$(row "$home" watch-ci)
  assert_contains "$shown" 'held: yes' "the row is not held"
  assert_contains "$shown" 'hold_kind: parked' "the row is not parked"
  assert_contains "$shown" 'hold_until: 2027-01-31' "the row has another date"
  assert_contains "$shown" 'body: "review the watch, then set a new date' "the row's body starts otherwise"
  assert_contains "$shown" 'data/watches/ci.json' "the row does not point at the record"
  assert_contains "$shown" '\n\ntopic: my-topic"' "the row is not tagged to the topic"
  refused "is or was in use" "$home" add ci --title T --then L --review 2027-01-31 --person P
  refused "--review takes a date" "$home" add other --title T --then L --review 2027-02-30 --person P
  printf 'git/ref\n' > "$GH_DIR/fails"
  refused "tip of main" "$home" add other --title T --then L --review 2027-01-31 --paths "$REPO" main --path a
  pass "add writes a private record and one parked row that points at it"
}

test_edit_never_changes_a_trigger_in_place() {
  local home
  home=$(new_home edit)
  forge_new
  ok "$home" add w1 --title T --then L --review 2027-01-31 --person first --person second
  keeper_ok "$home" edit w1 --drop 2 --paths "$REPO" main --path new/ --review 2027-03-01 --then 'Look twice'
  assert_equals '[4,"Look twice",[1,3],["new/"]]' "$(get "$home" w1 '[.next_k, .then, [.triggers[].k], .triggers[1].paths]')" "edit wrote something else"
  assert_contains "$(row "$home" watch-w1)" 'hold_until: 2027-03-01' "the review date did not move"
  RUN=keeper refused "does not exist" "$home" edit w1 --drop 2
  RUN=keeper refused "unknown field value" "$home" edit w1 --drop 1 --drop 3
  pass "edit gives a new trigger a new number and never reuses one"
}

test_retire_closes_the_row_and_archives() {
  local home
  home=$(new_home retire)
  ok "$home" add w1 --title T --then L --review 2027-01-31 --person P
  ok "$home" hit w1 --trigger 1 --text 'It happened'
  RUN=keeper refused "open hit" "$home" retire w1
  assert_contains "$(row "$home" watch-w1)" 'state: queued' "a refused retire closed the row"
  keeper_ok "$home" clear w1 --hit 1 --read --text 'Looked'
  keeper_ok "$home" retire w1
  assert_contains "$(row "$home" watch-w1)" 'state: done' "retire left the row open"
  assert_absent "$home/data/watches/w1.json" "the retired record is still live"
  assert_present "$home/data/watches/archive/w1.json" "the retired record is gone"
  refused "is or was in use" "$home" add w1 --title T --then L --review 2027-01-31 --person P
  pass "retire refuses with an open hit, closes the row and archives the record"
}

test_s5_only_the_keeping_session_judges() {
  local home
  home=$(new_home s5 by-hand)
  forge_new
  pull 7 open 9 0 .github/x
  put_paths "$home" w1
  judge() {  # <text>
    refused "$1" "$home" clear w1 "https://$REPO/pull/7" --head "$(sha 9)" --read --text x
    refused "$1" "$home" edit w1 --then other
    refused "$1" "$home" retire w1
    refused "$1" "$home" disarm
  }
  judge "session lock"
  printf '1\n' > "$home/state/.lock"
  judge "session lock"
  export FM_SUPERVISION_ACTOR=branch
  judge "supervision branch"
  assert_equals 6 "$RC" "the branch was refused with another status"
  FM_HOME="$home" "$ROOT/bin/fm-afk-contract.sh" enter --words 'gone' >/dev/null 2>&1 || fail "no away record"
  ok "$home" clear w1 "https://$REPO/pull/7" --head "$(sha 9)" --read --text x
  unset FM_SUPERVISION_ACTOR
  assert_equals 1 "$(get "$home" w1 '.clears | length')" "the branch could not clear while the captain is away"
  pass "S5: clear, edit, retire and disarm need the home's own session, or the branch while away"
}

test_record_text_runs_nothing_and_opens_nothing() {
  local home text
  home=$(new_home hostile by-hand)
  forge_new
  text='$(touch '"$home"'/ran) `id` ; ../../x ********'
  ok "$home" add w2 --title "$text" --then "$text" --review 2027-01-31 --person "$text" \
    --paths "$REPO" main --path '$(touch ran)/' --note "$text"
  ok "$home" hit w2 --trigger 1 --text "$text"
  land 2 1 '$(touch ran)/x'
  check "$home"
  ok "$home" list
  assert_absent "$home/ran" "text of a record was run"
  assert_absent "$PWD/ran" "a path of a record was run"
  assert_not_contains "$OUT" "uid=" "a command in a record was run"
  assert_absent "$home/data/watches/x.json" "a record was made from its text"
  refused "watch id" "$home" add ../../x --title T --then L --review 2027-01-31 --person P
  refused "watch id" "$home" list ../../backlog
  RUN=keeper refused "watch id" "$home" retire ../w1
  refused "unknown field value" "$home" add w3 --title $'a\033[31mb' --then L --review 2027-01-31 --person P
  assert_not_contains "$OUT" $'\033' "a control code was printed"
  pass "text of a record is never run, opened or printed raw"
}

test_s3_file_names_are_printed_as_ascii_and_cut() {
  local home long
  home=$(new_home s3 by-hand)
  forge_new
  long=$(printf '%0300d' 0)
  # U+202E, U+0085, U+2028, an escape code, U+1F600 and U+00E9, as bytes.
  land 2 1 $'.github/\342\200\256evil\302\205\342\200\250\033[31m\360\237\230\200\303\251' ".github/$long"
  put_paths "$home" w1
  check "$home"
  assert_contains "$OUT" "was met" "the commit was not a hit"
  ok "$home" list w1
  assert_contains "$OUT" '".github/\u202eevil\u0085\u2028\u001b[31m\ud83d\ude00\u00e9"' "the name is not written in ASCII"
  assert_not_contains "$OUT" "$(printf '%0193d' 0)" "a long name was not cut"
  assert_equals "" "$(LC_ALL=C tr -d '\n\040-\176' <<< "$OUT")" "the output holds other bytes than printable ASCII"
  pass "S3: file names are printed as ASCII, at most 200 characters"
}

# --- clear -------------------------------------------------------------------

test_s6_clear_reads_the_pull_request_itself() {
  local home url
  home=$(new_home s6 by-hand)
  url="https://$REPO/pull/7"
  forge_new
  pull 7 open 9 0 .github/x
  pull 8 open 8 0 README.md
  pull 9 closed 7 0 .github/x
  pull 10 merged 6 5 .github/x
  put_paths "$home" w1
  no() { RUN=keeper refused "$1" "$home" clear w1 "${@:2}" --read --text x; }
  no "40 hex" "$url" --head 0000009
  no "is not the head" "$url" --head "$(sha 8)"
  no "no trigger" "https://$REPO/pull/8" --head "$(sha 8)"
  no "closed without a merge" "https://$REPO/pull/9" --head "$(sha 7)"
  no "is not the head" "https://$REPO/pull/10" --head "$(sha 5)"
  no "not a github.com pull request" "https://$REPO/issues/7" --head "$(sha 9)"
  model '(.pulls[] | select(.number == 7)).cut = true'
  no "could not be read in full" "$url" --head "$(sha 9)"
  model '(.pulls[] | select(.number == 7)) |= (del(.cut) | .moves = true)'
  no "could not be read in full" "$url" --head "$(sha 9)"
  model '(.pulls[] | select(.number == 7)) |= (del(.moves) | .head = "'"$(sha 9)"'")'
  printf 'pulls/7$\n' > "$GH_DIR/fails"
  no "could not be read" "$url" --head "$(sha 9)"
  : > "$GH_DIR/fails"
  keeper_ok "$home" clear w1 "$url" --head "$(sha 9)" --read --text 'Fine'
  keeper_ok "$home" clear w1 "https://$REPO/pull/10" --head "$(sha 6)" --not-applicable --text 'Fine'
  assert_equals "[[\"$(sha 9)\",[1],\"read\",\"main\"],[\"$(sha 6)\",[1],\"not-applicable\",\"main\"]]" \
    "$(get "$home" w1 '[.clears[] | [.head, .k, .verdict, .by]]')" "the clears were recorded otherwise"
  pass "S6: clear takes only the head and the whole file list it reads itself"
}

test_clear_by_commit_or_number_closes_no_head() {
  local home
  home=$(new_home by-number)
  forge_new
  land 2 1 .github/x
  pull 7 open 9 0 .github/x
  put_paths "$home" w1
  check "$home"
  no() { RUN=keeper refused "$1" "$home" clear w1 "${@:2}" --read --text x; }
  no "40 hex" --commit 0000002
  no "no open hit" --commit "$(sha 3)"
  no "no open hit" --hit 9
  assert_equals "[[1,\"$(sha 2)\",null],[2,null,\"https://$REPO/pull/7\"]]" "$(get "$home" w1 '[.hits[] | [.n, .commit, .pr]]')" "the check found something else"
  no "still matches" --hit 2
  keeper_ok "$home" clear w1 --commit "$(sha 2)" --read --text 'Looked'
  assert_contains "$OUT" "open hits left: 1" "the count is wrong"
  model '.pulls[0].state = "closed"'
  keeper_ok "$home" clear w1 --hit 2 --not-applicable --text 'Closed'
  assert_equals '[0,2]' "$(get "$home" w1 '[(.clears | length), ([.hits[] | select(.closed)] | length)]')" "a hit was closed as a cleared head"
  assert_contains "$(row "$home" watch-w1-hit-1)" 'state: done' "the row of closed hits is still open"
  pass "--commit and --hit close a hit and clear no head"
}

test_g2_a_hit_of_a_pull_request_that_is_gone_can_be_closed() {
  local home url says
  home=$(new_home gone by-hand)
  url="https://$REPO/pull/7"
  forge_new
  pull 7 open 9 0 .github/x
  put_paths "$home" w1
  check "$home"
  printf 'pulls/7$\n' > "$GH_DIR/fails"
  for says in 'gh: Bad Gateway (HTTP 502)' 'gh: Bad credentials (HTTP 401)' 'gh: Forbidden (HTTP 403)' \
    'error connecting to api.github.com' 'gh: (HTTP 404) came before (HTTP 502)'; do
    printf '%s\n' "$says" > "$GH_DIR/says"
    RUN=keeper refused "could not be read" "$home" clear w1 --hit 1 --not-applicable --text x
  done
  : > "$GH_DIR/fails"
  model '.pulls = []'
  keeper_ok "$home" clear w1 --hit 1 --not-applicable --text 'Gone'
  assert_equals '[0,"Gone"]' "$(get "$home" w1 '[(.clears | length), .hits[0].closed.text]')" "the hit was closed as a cleared head"
  RUN=keeper refused "close its hit with --hit" "$home" clear w1 "$url" --head "$(sha 9)" --read --text x
  land 2 1 .github/x
  pull 7 merged 9 2 .github/x
  check "$home"
  assert_contains "$OUT" "was met: hit 2" "the landing of a pull request that was gone passed"
  pass "G2: --hit closes the hit of a pull request that GitHub does not show, and clears nothing"
}

# --- check -------------------------------------------------------------------

test_a_direct_push_hits_once_and_its_row_stays() {
  local home
  home=$(new_home push)
  forge_new
  put_paths "$home" w1 '.topic = "my-topic"'
  silent "$home" "nothing changed, but the check spoke"
  land 2 1 README.md
  silent "$home" "an unwatched file hit"
  assert_equals "\"$(sha 2)\"" "$(get "$home" w1 '.triggers[0].seen')" "seen did not pass an unwatched commit"
  land 3 2 .github/x
  land 4 3 .github/y
  check "$home"
  assert_equals "watches: watch w1 was met: hit 1, 2, backlog row watch-w1-hit-1; look: bin/fm-watches.sh list w1" "$OUT" "the hits were not reported together"
  silent "$home" "the hits were reported twice"
  assert_equals "[\"$(sha 4)\",[[\"$(sha 3)\",null],[\"$(sha 4)\",null]]]" "$(get "$home" w1 '[.triggers[0].seen, [.hits[] | [.commit, .pr]]]')" "the hits were not recorded"
  assert_contains "$(row "$home" watch-w1-hit-1)" 'hold_kind: parked' "the row is not parked"
  assert_contains "$(row "$home" watch-w1-hit-1)" 'hold_until: "-"' "the row waits for a date"
  assert_contains "$(row "$home" watch-w1-hit-1)" 'topic: my-topic' "the row is not tagged to the topic"
  land 5 4 .github/z
  check "$home"
  assert_contains "$OUT" "hit 3, backlog row watch-w1-hit-1" "a further hit did not join the open row"
  ok "$home" list w1
  assert_contains "$OUT" "clear w1 --commit $(sha 3)" "list does not say how to clear"
  pass "a direct push is a hit, told once, with one row that stays"
}

test_s7_only_the_commit_a_cleared_pr_made_passes() {
  local home clear
  home=$(new_home s7 by-hand)
  clear='.clears = [{pr: "https://github.com/ACME/widgets/pull/7", head: "'"$(sha 9)"'", k: [1], verdict: "read", by: "main", at: "now", text: "x"}]'
  one() {  # <hits expected> <why> <model-edit>
    forge_new
    land 2 "1 9" .github/x
    pull 7 merged 9 2 .github/x
    model "$3"
    rm -f "$home/data/watches/w1.json"
    put_paths "$home" w1 "${4:-$clear}"
    check "$home"
    assert_equals "$1" "$(get "$home" w1 '.hits | length')" "$2 ($OUT)"
    assert_equals "\"$(sha 2)\"" "$(get "$home" w1 '.triggers[0].seen')" "$2: seen did not move"
  }
  one 0 "a PR cleared at its merged head hit" .
  one 1 "a PR cleared at an earlier head passed" '.pulls[0].head = "'"$(sha 8)"'"'
  one 1 "a PR into another branch passed" '.pulls[0].base = "other"'
  one 1 "a PR of another repository passed" '.pulls[0].repo = "fork/widgets"'
  one 1 "a PR that is not merged passed" '.pulls[0].merged_at = null'
  one 1 "a commit that merely lies on a PR's branch passed" '.pulls[0] |= (.merge_commit_sha = "'"$(sha 3)"'" | .names = ["'"$(sha 2)"'"])'
  one 1 "a clear of another trigger counted" . "$clear | .clears[0].k = [2]"
  pass "S7: seen passes a watched change only at the merge commit of a cleared PR"
}

test_s7_only_first_parents_are_walked() {
  local home
  home=$(new_home first-parent by-hand)
  forge_new
  put_paths "$home" w1
  land 8 1 .github/side
  land 2 "1 8" README.md
  silent "$home" "a commit of the merged side branch was compared"
  assert_equals "\"$(sha 2)\"" "$(get "$home" w1 '.triggers[0].seen')" "seen did not reach the tip"
  assert_no_grep "commits/$(sha 8)" "$GH_DIR/log" "a second parent was read"
  forge_new
  land 8 1 .github/side
  land 2 "7 1" README.md
  put_paths "$home" w2
  rm -f "$home/data/watches/w1.json"
  check "$home"
  assert_contains "$OUT" "watch w2" "a rewritten branch was passed over"
  assert_contains "$OUT" "no longer on" "the reason is missing"
  assert_equals "\"$(sha 1)\"" "$(get "$home" w2 '.triggers[0].seen')" "seen moved on a branch it is not part of"
  pass "S7: the walk follows first parents, and says when seen left the branch"
}

test_a_long_backlog_is_finished_over_several_runs() {
  local home i
  home=$(new_home long by-hand)
  forge_new
  model '.page = 2'
  i=1
  while [ "$i" -lt 8 ]; do
    i=$((i + 1))
    land "$i" "$((i - 1))" .github/a .github/b .github/c
  done
  put_paths "$home" w1
  check "$home"
  assert_equals "[\"$(sha 6)\",5,3]" "$(get "$home" w1 '[.triggers[0].seen, (.hits | length), (.hits[0].files | length)]')" "the first run compared something else"
  assert_contains "$OUT" "2 commits" "the work left over was not told"
  check "$home"
  assert_equals "[\"$(sha 8)\",7]" "$(get "$home" w1 '[.triggers[0].seen, (.hits | length)]')" "the backlog was not finished"
  silent "$home" "a finished backlog still spoke"
  pass "a long backlog is finished over several runs, each moving seen on"
}

test_every_failure_of_the_check_prints_a_line() {
  local home seen
  home=$(new_home failures by-hand)
  forge_new
  land 2 1 .github/x
  put_paths "$home" w1
  seen="\"$(sha 1)\""
  says() {  # <failing path> <text>, an hour or more after the one before
    rm -f "$home/state/.watches-told"
    printf '%s\n' "$1" > "$GH_DIR/fails"
    check "$home"
    : > "$GH_DIR/fails"
    assert_contains "$OUT" "$2" "a failing $1 was silent"
  }
  says 'git/ref' "tip of main"
  says 'compare/' "new commits"
  says 'commits/[0-9a-f]*[?]' "commit $(sha 2)"
  says 'commits/.*/pulls' "commit $(sha 2)"
  assert_equals "$seen" "$(get "$home" w1 '.triggers[0].seen')" "seen passed a commit that was not read"
  pull 7 open 9 0 .github/x
  says 'pulls[?]' "open pull requests"
  says 'pulls/7/files' "pull/7"
  says 'pulls/7$' "pull/7"
  model '.pulls[0].cut = true'
  says none "pull/7 could not be read in full"
  model 'del(.pulls[0].cut)'
  check "$home"
  assert_equals 1 "$(get "$home" w1 '[.hits[] | select(.pr)] | length')" "a list once cut short was taken as compared"
  put "$home" w1 'del(.triggers[0,2])'
  says 'pulls/5' "other/pull/5"
  printf '{' > "$home/data/watches/w1.json"
  check "$home"
  assert_contains "$OUT" "not valid JSON" "a broken record was silent"
  rm -f "$home/data/watches/w1.json"
  silent "$home" "an empty folder is not a failure"
  rmdir "$home/data/watches"
  check "$home"
  assert_contains "$OUT" "data/watches" "a missing folder was silent"
  pass "every failure of the check prints a line on standard output"
}

test_a_commit_list_cut_short_is_a_hit() {
  local home
  home=$(new_home cut by-hand)
  forge_new
  land 2 1 README.md .github/x
  land 3 2 .github/y README.md
  model '.commits[1,2].cut = true'
  pull 7 merged 9 3 .github/y README.md
  put_paths "$home" w1 '.clears = [{pr: "https://github.com/acme/widgets/pull/7", head: "'"$(sha 9)"'",
    k: [1], verdict: "read", by: "main", at: "x", text: "x"}]'
  check "$home"
  assert_contains "$OUT" "was met" "a commit with a short list passed"
  assert_equals "[[\"$(sha 2)\",[],null],[\"$(sha 3)\",[\".github/y\"],null]]" \
    "$(get "$home" w1 '[.hits[] | [.commit, .files, .pr]]')" "the hits were recorded otherwise"
  ok "$home" list w1
  assert_contains "$OUT" "list of its files is not complete; it landed through https://$REPO/pull/7" "the pull request is not named"
  keeper_ok "$home" clear w1 --commit "$(sha 3)" --read --text x
  assert_contains "$OUT" "open hits left: 1" "the hit could not be cleared by its commit"
  pass "a commit whose file list is cut short is a hit, cleared or not, and shows what is known"
}

test_a_very_large_change_is_recorded() {
  local home many
  home=$(new_home large by-hand)
  many="$home/many.json"
  jq -n '[range(2000) | {filename: (".github/" + ("x" * 60) + "/\(. + 10000)"), additions: 1, deletions: 0}]' > "$many"
  [ "$(jq -c 'map(.filename)' "$many" | wc -c)" -gt 131072 ] || fail "the list is too short for this test"
  forge_new
  land 2 1 README.md
  land 3 2 README.md
  pull 7 open 9 0 README.md
  model '(.commits[1,2], .pulls[0]).files = $many[0] | .commits[2].cut = true' --slurpfile many "$many"
  put_paths "$home" w1
  check "$home"
  assert_equals "[\"$(sha 3)\",3]" "$(get "$home" w1 '[.triggers[0].seen, (.hits | length)]')" "a large change was not recorded: $OUT"
  assert_equals '[[5,1995],[5,1994],[5,1995]]' "$(get "$home" w1 '[.hits[] | [(.files | length), .more]]')" "the hits hold other lists"
  assert_equals "[\"$(sha 2)\",\"$(sha 3)\",\"https://$REPO/pull/7\"]" "$(get "$home" w1 '[.hits[] | .commit // .pr]')" "the hits name something else"
  silent "$home" "a large change was told twice"
  pass "a list of watched files too large for one argument still gives its hit"
}

test_open_pull_requests_are_compared_once_for_each_head() {
  local home
  home=$(new_home open by-hand)
  forge_new
  model '.page = 1'
  pull 6 open 8 0 README.md
  pull 7 open 9 0 README.md .github/x
  put_paths "$home" w1
  check "$home"
  assert_contains "$OUT" "hit 1, backlog row watch-w1-hit-1" "an open PR did not hit"
  : > "$GH_DIR/log"
  silent "$home" "an open PR was told twice"
  assert_no_grep "/files" "$GH_DIR/log" "a head that was compared is read again"
  model '.pulls[1].head = "'"$(sha 10)"'"'
  silent "$home" "a new head of a PR with an open hit was told again"
  assert_equals "[1,\"$(sha 10)\"]" "$(get "$home" w1 '[(.hits | length), .hits[0].head]')" "the open hit did not follow the head"
  keeper_ok "$home" clear w1 "https://$REPO/pull/7" --head "$(sha 10)" --read --text x
  silent "$home" "a cleared head hit"
  model '.pulls[1].head = "'"$(sha 11)"'"'
  check "$home"
  assert_contains "$OUT" "hit 2" "a new head after the clear passed"
  land 2 1 .github/x
  model '.pulls[1] |= (.state = "closed" | .merged_at = "x" | .merge_commit_sha = "'"$(sha 2)"'")'
  silent "$home" "the merge of a PR with an open hit was told again"
  assert_equals "[2,\"$(sha 2)\"]" "$(get "$home" w1 '[(.hits | length), .hits[1].commit]')" "the open hit does not name the merge"
  pass "an open PR is compared once for each head, and keeps one open hit"
}

test_long_names_of_wide_characters_do_not_fill_a_record() {
  local home i=0
  home=$(new_home names by-hand)
  forge_new
  jq -n '[["\u0001", "\ud83d\ude00", "\"", "\u00e9", "x"][] | . * 190
    | {filename: (".github/" + .), additions: 1, deletions: 0}]' > "$home/names.json"
  model '.pulls = [range(1; 21) | {number: ., state: "open", merged_at: null, merge_commit_sha: null, base: "main",
    repo: "acme/widgets", head: ("a" * 38 + (. + 10 | tostring)), files: $names[0]}]' --slurpfile names "$home/names.json"
  put_paths "$home" w1
  while [ "$i" -lt 4 ] && [ "$(get "$home" w1 '.hits | length')" -lt 20 ]; do
    i=$((i + 1))
    check "$home"
  done
  assert_equals 20 "$(get "$home" w1 '.hits | length')" "20 pull requests with long names did not fit: $OUT"
  assert_equals '[40,true,true]' "$(get "$home" w1 '[.hits[].files[]] | [
      ([.[] | select(contains("\u0001")) | length] | min),
      all(.[]; (tojson | utf8bytelength) <= 202 and startswith(".github/")),
      any(.[]; length == 198)]')" "the names were cut otherwise"
  pass "file names are cut by the bytes they take in the record"
}

# A record with 20 open hits of pull requests 101 to 120, and a head trigger that
# is cleared.
full_of_prs() {  # <home> <id> [jq-edit]
  put "$1" "$2" 'del(.triggers[2]) | .triggers[1].pr = "https://github.com/acme/widgets/pull/120"
    | .clears = [{pr: .triggers[1].pr, head: "'"$(sha 9)"'", k: [2], verdict: "read", by: "main", at: "x", text: "x"}]
    | .next_n = 21 | .hits = [range(1; 21) | {n: ., k: 1, at: "x", row: "watch-'"$2"'-hit-1",
        pr: "https://github.com/acme/widgets/pull/\(. + 100)", head: "'"$(sha 9)"'", files: [".github/x"], more: 0}]
    | '"${3:-.}"
}

test_later_pull_requests_wait_while_twenty_are_uncleared() {
  local home
  home=$(new_home places by-hand)
  forge_new
  pull 7 open 8 0 .github/x
  pull 101 open 10 0 .github/x .github/y
  pull 120 open 9 0 README.md
  full_of_prs "$home" w1
  check "$home"
  assert_contains "$OUT" "clear" "a pull request that waits was not told"
  assert_not_contains "$OUT" "was met" "a hit was recorded beyond the 20 places"
  assert_equals "[20,\"$(sha 10)\"]" "$(get "$home" w1 '[(.hits | length), .hits[0].head]')" "a listed pull request did not follow its head"
  assert_no_grep "pull/7 " "$home/state/.watches-compared" "a pull request that waits was marked as compared"
  silent "$home" "the wait was told twice in an hour"
  model '(.pulls[] | select(.number == 101) | .state) = "closed"'
  keeper_ok "$home" clear w1 --hit 1 --not-applicable --text x
  check "$home"
  assert_contains "$OUT" "was met: hit 21" "a free place was not used"
  assert_equals '"https://github.com/acme/widgets/pull/7"' "$(get "$home" w1 '.hits[-1].pr')" "another pull request took the place"
  full_of_prs "$home" w2 '.hits[19].k = 2'
  check "$home"
  assert_contains "$OUT" "watch w2 was met" "the hit of a head trigger took a place"
  pass "at most 20 open pull requests are listed for a watch; later ones wait and are told once an hour"
}

test_a_landed_commit_needs_no_place() {
  local home
  home=$(new_home landed by-hand)
  forge_new
  pull 7 open 8 0 .github/x
  pull 120 open 9 0 README.md
  land 2 1 .github/real
  full_of_prs "$home" w1
  check "$home"
  assert_contains "$OUT" "watch w1 was met: hit 21" "the commit was not told"
  assert_equals "[\"$(sha 2)\",\"$(sha 2)\",21]" "$(get "$home" w1 '[.triggers[0].seen, .hits[-1].commit, (.hits | length)]')" \
    "the commit was not recorded"
  pass "a commit that lands is recorded while 20 pull requests are uncleared"
}

test_a_full_record_is_told_once_an_hour() {
  local home
  home=$(new_home full by-hand)
  forge_new
  land 2 1 .github/real
  put_paths "$home" w1 'reduce range(1; 900) as $n (.; if (tojson | length) > 65200 then . else .next_n = $n + 1
    | .hits += [{n: $n, k: 1, at: "x", row: "watch-w1-hit-1", commit: "'"$(sha 5)"'"}] end)'
  model '.commits[1].files = [range(5) | {filename: (".github/\(.)" + "x" * 180), additions: 1, deletions: 0}]'
  check "$home"
  assert_contains "$OUT" "watch w1: the record is full" "a full record was not told"
  assert_contains "$OUT" "clear" "the line does not say what to do"
  assert_equals "\"$(sha 1)\"" "$(get "$home" w1 '.triggers[0].seen')" "seen passed a commit that was not recorded"
  silent "$home" "a full record was told twice in an hour"
  keeper_ok "$home" clear w1 --commit "$(sha 5)" --read --text x
  check "$home"
  assert_contains "$OUT" "watch w1 was met" "the commit was not recorded once there was room"
  pass "a full record says once an hour that hits have to be cleared"
}

test_a_head_trigger_hits_for_each_uncleared_head() {
  local home url
  home=$(new_home head by-hand)
  url="https://$REPO/pull/7"
  forge_new
  pull 7 open 9 0 README.md
  put "$home" w1 'del(.triggers[0,2]) | .triggers[0].pr = "'"$url"'"'
  check "$home"
  assert_contains "$OUT" "hit 1" "a watched PR did not hit"
  silent "$home" "the same head was told twice"
  keeper_ok "$home" clear w1 "$url" --head "$(sha 9)" --read --text x
  silent "$home" "a cleared head hit"
  model '.pulls[0] |= (.state = "closed" | .merged_at = "x")'
  silent "$home" "the merge at the cleared head hit"
  model '.pulls[0].head = "'"$(sha 10)"'"'
  check "$home"
  assert_contains "$OUT" "hit 2" "a merge at another head passed"
  put "$home" w2 'del(.triggers[0,2]) | .triggers[0].pr = "https://github.com/acme/widgets/pull/8"'
  pull 8 closed 5 0 README.md
  silent "$home" "a PR closed without a merge hit"
  pass "a head trigger hits once for each head that was not cleared"
}

test_a_person_reports_a_hit() {
  local home url
  home=$(new_home person by-hand)
  url="https://$REPO/pull/7"
  forge_new
  pull 7 open 9 0 README.md
  put "$home" w1
  refused "not a person trigger" "$home" hit w1 --trigger 1 --text x
  refused "not a github.com pull request" "$home" hit w1 --trigger 3 --text x --pr https://example.com/x
  ok "$home" hit w1 --trigger 3 --text 'New terms' --pr "$url"
  assert_contains "$OUT" "backlog row watch-w1-hit-1" "the hit has no row"
  RUN=keeper refused "still matches" "$home" clear w1 --hit 1 --read --text x
  keeper_ok "$home" clear w1 "$url" --head "$(sha 9)" --read --text 'Read'
  assert_equals '[[3],"Read"]' "$(get "$home" w1 '[.clears[0].k, .hits[0].closed.text]')" "the clear was recorded otherwise"
  pass "a person's hit can name a pull request, which is then cleared at its head"
}

test_two_writers_at_once_lose_nothing() {
  local home
  home=$(new_home writers by-hand)
  put "$home" w1
  many() {  # <name>: four hits, one after the other
    local i=0
    while [ "$i" -lt 4 ]; do
      i=$((i + 1))
      FM_HOME="$home" "$WATCHES" hit w1 --trigger 3 --text "$1 $i" >> "$home/$1.log" 2>&1
    done
  }
  many left | many right
  assert_equals '[8,8,8,9]' "$(get "$home" w1 '[(.hits | length), ([.hits[].n] | unique | length), ([.hits[].text] | unique | length), .next_n]')" \
    "a hit was lost: $(cat "$home/left.log" "$home/right.log")"
  assert_equals "w1.json" "$(ls -A "$home/data/watches")" "a temporary file was left behind"
  pass "two writers at once lose nothing"
}

test_two_checks_at_once_record_a_commit_once() {
  local home
  home=$(new_home two-checks by-hand)
  forge_new
  land 2 1 .github/a
  land 3 2 .github/b
  land 4 3 .github/c
  put_paths "$home" w1
  one_check() { FM_HOME="$home" PATH="$FAKEBIN:$PATH" "$WATCHES" check > "$home/$1.log" 2>&1; }
  one_check left | one_check right
  assert_equals "[\"$(sha 4)\",3,3]" "$(get "$home" w1 '[.triggers[0].seen, (.hits | length), ([.hits[].commit] | unique | length)]')" \
    "two checks at once: $(cat "$home/left.log" "$home/right.log")"
  pass "two checks at once record each commit once and never move seen back"
}

test_a_backlog_kept_by_hand_is_not_written() {
  local home before
  home=$(new_home manual by-hand)
  forge_new
  before=$(cat "$home/data/backlog.md")
  ok "$home" add w1 --title T --then L --review 2027-01-31 --paths "$REPO" main --path .github/
  assert_contains "$OUT" "add the row watch-w1, held parked until 2027-01-31" "add did not print its row"
  land 2 1 .github/x
  check "$home"
  assert_contains "$OUT" "add the row watch-w1-hit-1" "the check did not print its row"
  silent "$home" "the hit was told twice"
  keeper_ok "$home" clear w1 --commit "$(sha 2)" --read --text x
  assert_contains "$OUT" "close the row watch-w1-hit-1" "clear did not name the row to close"
  assert_equals "$before" "$(cat "$home/data/backlog.md")" "a backlog kept by hand was written"
  pass "a backlog kept by hand is left alone, and the rows are printed"
}

test_a_row_that_fails_is_told_and_made_later() {
  local home
  home=$(new_home row)
  forge_new
  put_paths "$home" w1
  land 2 1 .github/x
  mv "$home/.tasks.toml" "$home/kept.toml"
  printf 'backend = "nonsense"\n' > "$home/.tasks.toml"
  check "$home"
  assert_contains "$OUT" "could not be written" "a row that failed was silent"
  mv "$home/kept.toml" "$home/.tasks.toml"
  check "$home"
  assert_contains "$OUT" "hit 1, backlog row watch-w1-hit-1" "the row was not made in the next run"
  pass "a row that could not be written is told, and made in the next run"
}

test_arm_registers_the_check_and_disarm_removes_it() {
  local home
  home=$(new_home arm)
  forge_new
  land 2 1 .github/x
  put_paths "$home" w1
  ok "$home" arm
  assert_present "$home/state/watches.check-trust" "the check was not registered"
  OUT=$(env -u FM_HOME PATH="$FAKEBIN:$PATH" "$home/state/watches.check.sh" 2>/dev/null)
  assert_contains "$OUT" "watch w1 was met" "the registered check does not check"
  ok "$home" arm
  refused "session lock" "$home" disarm
  assert_present "$home/state/watches.check.sh" "another session removed the check"
  keeper_ok "$home" disarm
  assert_absent "$home/state/watches.check.sh" "disarm left the check"
  assert_absent "$home/state/watches.check-trust" "disarm left the registration"
  pass "arm registers the check with the watcher, and disarm removes it"
}

test_a_forge_that_hangs_does_not_silence_the_check() {
  local home start
  home=$(new_home hang by-hand)
  forge_new
  put_paths "$home" w1
  put_paths "$home" w2
  printf '.\n' > "$GH_DIR/hangs"
  start=$SECONDS
  export FM_WATCHES_FORGE_SECONDS=2
  check "$home"
  unset FM_WATCHES_FORGE_SECONDS
  [ $((SECONDS - start)) -lt 10 ] || fail "the check took $((SECONDS - start)) seconds"
  assert_contains "$OUT" "watch w1" "the first watch was silent"
  assert_contains "$OUT" "watch w2" "the watch without time left was silent"
  pass "a forge that hangs is told well inside the time of a check"
}

test_r4_the_same_failure_is_told_once_an_hour() {
  local home
  home=$(new_home hourly by-hand)
  forge_new
  put_paths "$home" w1
  printf 'git/ref\n' > "$GH_DIR/fails"
  check "$home"
  assert_contains "$OUT" "tip of main" "a first failure was silent"
  silent "$home" "the same failure was told twice in an hour"
  check_later "$home" 3000
  assert_equals "" "$OUT" "the same failure was told again within the hour"
  check_later "$home" 3700
  assert_contains "$OUT" "tip of main" "after an hour the failure was not told again"
  check "$home"
  assert_contains "$OUT" "tip of main" "a note from the future kept a failure silent"
  pull 7 open 9 0 README.md
  printf 'git/ref\npulls/7/files\n' > "$GH_DIR/fails"
  check "$home"
  assert_contains "$OUT" "pull/7 could not be read" "another failure waited for the hour"
  assert_not_contains "$OUT" "tip of main" "another failure repeated the first one"
  pull 8 open 10 0 .github/x
  check "$home"
  assert_contains "$OUT" "watch w1 was met: hit 1" "a hit during an outage waited"
  assert_not_contains "$OUT" "could not be read" "a hit during an outage repeated the failures"
  pass "R4: the same failure is told once an hour; another one and a hit at once"
}

test_r4_only_the_kind_of_failure_counts() {
  local home
  home=$(new_home kinds by-hand)
  forge_new
  land 2 1 .github/a
  land 3 2 .github/b
  put_paths "$home" w1
  put_paths "$home" w2
  printf 'commits/%s[?]\n' "$(sha 2)" > "$GH_DIR/fails"
  check "$home"
  assert_contains "$OUT" "watch w1: commit $(sha 2)" "the first watch was silent"
  assert_contains "$OUT" "watch w2: commit $(sha 2)" "another watch was taken for the same"
  printf 'commits/%s[?]\n' "$(sha 3)" > "$GH_DIR/fails"
  check "$home"
  assert_not_contains "$OUT" "could not be read" "another commit was taken for another kind of failure"
  assert_contains "$OUT" "watch w1 was met" "the commit that could be read was not told"
  : > "$GH_DIR/fails"
  printf '{' > "$home/data/watches/w2.json"
  check "$home"
  assert_contains "$OUT" "not valid JSON" "a broken record was silent"
  put_paths "$home" w2 '.title = 5'
  check "$home"
  assert_contains "$OUT" "unknown field value" "another reason was taken for the same failure"
  silent "$home" "the same reason was told twice in an hour"
  pass "R4: watch, trigger and kind are compared, not commit ids"
}

test_r4_a_note_that_cannot_be_used_silences_nothing() {
  local home note
  home=$(new_home note by-hand)
  forge_new
  put_paths "$home" w1
  note="$home/state/.watches-told"
  printf 'git/ref\n' > "$GH_DIR/fails"
  check "$home"
  printf 'x\377 %s' "$(tr -d '0-9\n' < "$note")" > "$note"
  check "$home"
  assert_contains "$OUT" "tip of main" "a damaged note kept a failure silent"
  silent "$home" "a damaged note was not put right"
  rm -f "$note"
  mkdir "$note"
  check "$home"
  assert_contains "$OUT" "tip of main" "a note that cannot be read kept a failure silent"
  check "$home"
  assert_contains "$OUT" "tip of main" "a note that cannot be written kept a failure silent"
  pass "R4: when the note of what was told is of no use, the check speaks"
}

test_r4_time_that_runs_out_is_not_a_failure() {
  local home path
  home=$(new_home time by-hand)
  forge_new
  land 2 1 .github/a
  pull 7 open 9 0 README.md
  pull 5 open 8 0 README.md
  put_paths "$home" w1
  put "$home" w2 'del(.triggers[0,2])'
  export FM_WATCHES_FORGE_SECONDS=2
  for path in git/ref compare/ 'commits/[0-9a-f]*[?]' 'commits/.*/pulls' pulls/7/files 'pulls/7$' 'pulls[?]' 'pulls/5$'; do
    rm -f "$home/state/.watches-told"
    printf '%s\n' "$path" > "$GH_DIR/hangs"
    check "$home"
    assert_contains "$OUT" "left for the next run" "work left at $path was not told"
    assert_not_contains "$OUT" "could not be read" "time that ran out at $path was told as a failure"
  done
  unset FM_WATCHES_FORGE_SECONDS
  : > "$GH_DIR/hangs"
  printf 'pulls[?]\n' > "$GH_DIR/fails"
  check "$home"
  assert_contains "$OUT" "could not be read" "a real failure hid behind the time that ran out"
  pass "R4: the check's own time running out is work left, not a failure"
}

test_each_run_starts_after_the_last_watch_it_finished() {
  local home
  home=$(new_home turns by-hand)
  forge_new
  land 2 1 .github/a
  put_paths "$home" w1 '.triggers[0].repo = "github.com/acme/slow"'
  put_paths "$home" w2
  put_paths "$home" w3
  printf 'acme/slow\n' > "$GH_DIR/hangs"
  export FM_WATCHES_FORGE_SECONDS=2
  check "$home"
  assert_not_contains "$OUT" "was met" "the slow watch left time for the others"
  check "$home"
  assert_contains "$OUT" "watch w2 was met" "a watch behind a slow one never gets a turn"
  assert_contains "$OUT" "watch w3 was met" "the last watch never gets a turn"
  unset FM_WATCHES_FORGE_SECONDS
  pass "a slow watch does not keep the ones behind it from their turn"
}

# --- files and commands of this machine --------------------------------------

add() {  # <home> <id> <trigger>...: the arguments of an add that is otherwise right
  local home=$1 id=$2
  shift 2
  ADD=("$home" add "$id" --title T --then L --review 2027-01-31 "$@")
}

# Watch files as they are now, through a list that is gone once it was read.
watch_files() {  # <home> <id> <file>...
  local home=$1 id=$2
  shift 2
  sha256sum -- "$@" > "$home/sums"
  add "$home" "$id" --hash "$home/sums"
  ok "${ADD[@]}"
  rm -f "$home/sums"
}

hits() { get "$1" "$2" '[.hits[] | select(.closed == null) | [.files, .states, .more]]'; }  # <home> <id>

test_s15_files_and_names_have_a_strict_form() {
  local home edit
  home=$(new_home s15-form)
  form() {  # <jq-edit>: sets OUT to what the reader says of the record
    put "$home" w1 '.triggers = [
        {k: 1, kind: "hash", files: [{path: "/a/b", seen: ("a" * 64)}, {path: "/a/c", seen: "absent"}]},
        {k: 2, kind: "exists", name: "some-tool", there: false}] | .next_n = 2
      | .hits = [{n: 1, k: 1, at: "x", row: null, files: ["/a/b"], states: ["changed"], more: 0}] | '"$1"
    lib "$home" 'fm_watches_record_read "$1" w1 && echo accepted || printf "%s" "$FM_WATCHES_ERROR"' "$home/data/watches/w1.json"
  }
  for edit in . '.triggers[0].files[0].seen = "not-regular"' '.triggers[0].files[0].path = "/a b/$(x)*/-c\\"' \
    '.triggers[1].name = "/a/b"' '.triggers[1].there = true' '.triggers[0].text = "why"'; do
    form "$edit"
    assert_equals accepted "$OUT" "a valid record was refused with $edit"
  done
  while IFS= read -r edit; do
    form "$edit"
    assert_equals "unknown field value" "$OUT" "a record was accepted with $edit"
  done <<'EDITS'
.triggers[0].files = []
.triggers[0].files = {}
.triggers[0].manifest = "/a/b"
.triggers[0].files[0].size = 1
.triggers[0].files[0].seen = "abc"
.triggers[0].files[0].seen = "A" * 64
.triggers[0].files[0].seen = null
.triggers[0].files[0].path = "a/b"
.triggers[0].files[0].path = "/"
.triggers[0].files[0].path = "/a/"
.triggers[0].files[0].path = "/a//b"
.triggers[0].files[0].path = "/a/./b"
.triggers[0].files[0].path = "/a/../b"
.triggers[0].files[0].path = "/a\nb"
.triggers[0].files[0].path = "/a\u202eb"
.triggers[0].files[0].path = "/a\ufffdb"
.triggers[0].files[0].path = "/" + "x" * 200
.triggers[1].name = ""
.triggers[1].name = "a/b"
.triggers[1].name = "."
.triggers[1].name = "/a/../b"
.triggers[1].name = "a\u0007b"
.triggers[1].name = "x" * 201
.triggers[1].there = "no"
.triggers[1].version = "2"
.hits[0].states = ["SECRET"]
.hits[0].states = ["changed", "gone"]
.hits[0].states = "changed"
del(.hits[0].files)
EDITS
  form '.triggers[0].files += [{path: "/a/b", seen: "absent"}]'
  assert_equals "a file is watched twice" "$OUT" "a path was accepted twice"
  form '.triggers += [{k: 3, kind: "hash", files: [{path: "/a/b", seen: "absent"}]}]'
  assert_equals "a file is watched twice" "$OUT" "a path was accepted in two triggers"
  form '.triggers[0].files = [range(100) | {path: "/a/\(.)", seen: "absent"}]'
  assert_equals accepted "$OUT" "100 files were refused"
  form '.triggers[0].files = [range(101) | {path: "/a/\(.)", seen: "absent"}]'
  assert_equals "more than 100 watched files" "$OUT" "101 files were accepted"
  pass "S15: watched files and names have a strict form, and nothing else is accepted beside them"
}

test_a_damaged_list_of_files_is_refused() {
  local home sum bad
  home=$(new_home list-form by-hand)
  sum=$(printf '%064d' 7)
  add "$home" w1 --hash "$home/sums"
  refused "cannot be read" "${ADD[@]}"
  mkdir "$home/sums"
  refused "cannot be read" "${ADD[@]}"
  rmdir "$home/sums"
  : > "$home/sums"
  refused "is empty" "${ADD[@]}"
  printf '%s  /a/b' "$sum" > "$home/sums"
  refused "is cut short" "${ADD[@]}"
  for bad in "$sum  a/b" "$sum  ./b" "$sum  /a/../b" "$sum  /a//b" "$sum  /a/" "$sum /a/b" "${sum%?}  /a/b" "${sum}0  /a/b" \
    "${sum%?}A  /a/b" "SHA256 (/a/b) = $sum" "# note" "" "$sum  /a"$'\r' "$sum  /a"$'\342\200\256'"b" "$sum  /a"$'\377'"b" \
    "\\$sum  /a\\nb" "$sum  /$(printf '%0200d' 0)"; do
    printf '%s  /a/fine\n%s\n' "$sum" "$bad" > "$home/sums"
    refused "line 2 of" "${ADD[@]}"
    assert_equals "" "$(LC_ALL=C tr -d '\n\040-\176' <<< "$OUT")" "a damaged line was printed raw"
  done
  printf '%s  /a/b\n%s *%s\n' "$sum" "$sum" /a/b > "$home/sums"
  refused "a file is watched twice" "${ADD[@]}"
  jq -nr --arg sum "$sum" 'range(101) | "\($sum)  /a/\(.)"' > "$home/sums"
  refused "more than 100 watched files" "${ADD[@]}"
  jq -nr --arg sum "$sum" 'range(900) | "\($sum)  /a/\(.)"' > "$home/sums"
  refused "is over 65536 bytes" "${ADD[@]}"
  assert_absent "$home/data/watches/w1.json" "a refused list left a record"
  ok "$home" add w1 --title T --then L --review 2027-01-31 --person P
  RUN=keeper refused "is over 65536 bytes" "$home" edit w1 --hash "$home/sums"
  printf 'x\n' > "$home/sums"
  RUN=keeper refused "line 1 of" "$home" edit w1 --hash "$home/sums"
  # The form that sha256sum writes for a name with a backslash, and its two marks.
  printf '%s\n' "\\$sum  $home/a\\\\b" "$sum *$home/c" > "$home/sums"
  add "$home" w2 --hash "$home/sums"
  ok "${ADD[@]}"
  assert_equals "$(jq -cn --arg home "$home" '[$home + "/a\\b", $home + "/c"]')" \
    "$(get "$home" w2 '[.triggers[0].files[].path]')" "the names were read otherwise"
  pass "add and edit refuse an empty, damaged, too long or ambiguous list of files"
}

test_s8_files_that_cannot_be_compared_are_refused_at_once() {
  local home sum
  home=$(new_home list-limits by-hand)
  sum=$(printf '%064d' 7)
  printf 'x' > "$home/fine"
  head -c 4194305 /dev/zero > "$home/big"
  sha256sum "$home/fine" "$home/big" > "$home/sums"
  add "$home" w1 --hash "$home/sums"
  refused "over the limit of 4194304 bytes): \"$home/big\"" "${ADD[@]}"
  ok "$home" add w1 --title T --then L --review 2027-01-31 --person P
  RUN=keeper refused "over the limit" "$home" edit w1 --hash "$home/sums"
  head -c 4194304 /dev/zero > "$home/big"
  sha256sum "$home/fine" "$home/big" > "$home/sums"
  keeper_ok "$home" edit w1 --hash "$home/sums"
  silent "$home" "a file of exactly the limit was not compared"
  # A record that is full before its first hit could never tell one.
  jq -nr --arg sum "$sum" '"\ud83d\ude00" as $wide | range(98) | "\($sum)  /\(.)\($wide * 45)" + "/\($wide * 45)" + "/\($wide * 45)" + "/\("x" * 21)"' > "$home/sums"
  add "$home" w3 --hash "$home/sums"
  refused "too large" "${ADD[@]}"
  if [ "$(id -u)" -ne 0 ]; then
    printf 'x' > "$home/closed"
    sha256sum "$home/closed" > "$home/sums"
    chmod 000 "$home/closed"
    add "$home" w4 --hash "$home/sums"
    refused "no permission" "${ADD[@]}"
  fi
  pass "S8: add and edit refuse a file over the limit, one that cannot be read, and a record without room for a hit"
}

test_a_changed_file_is_told_once_and_a_second_change_again() {
  local home
  home=$(new_home file-changes)
  printf 'SECRET one\n' > "$home/a"
  printf 'SECRET two\n' > "$home/b"
  watch_files "$home" w1 "$home/a" "$home/b"
  silent "$home" "nothing changed, but the check spoke"
  printf 'SECRET three\n' > "$home/a"
  check "$home"
  assert_contains "$OUT" "watch w1 was met: hit 1, backlog row watch-w1-hit-1" "a changed file was not told"
  assert_equals "[[[\"$home/a\"],[\"changed\"],0]]" "$(hits "$home" w1)" "the hit says something else"
  assert_equals "\"$(sha256sum "$home/a" | cut -d' ' -f1)\"" "$(get "$home" w1 '.triggers[0].files[0].seen')" "the stored value did not move"
  silent "$home" "the same change was told twice"
  printf 'SECRET four\n' > "$home/a"
  check "$home"
  assert_contains "$OUT" "watch w1 was met: hit 2" "a second change was not told"
  assert_contains "$(row "$home" watch-w1-hit-1)" 'held: yes' "the hits have no row"
  ok "$home" list w1
  assert_contains "$OUT" "files: \"$home/a\" changed" "list does not name the file"
  assert_contains "$OUT" "clear it: bin/fm-watches.sh clear w1 --hit 2 " "list does not say how to clear it"
  assert_not_contains "$OUT$(all_records "$home")" SECRET "the content of a file was shown"
  RUN=w refused "session lock" "$home" clear w1 --hit 1 --read --text x
  keeper_ok "$home" clear w1 --hit 1 --read --text 'Read'
  assert_equals '[null,null]' "$(get "$home" w1 '[.hits[0].files, .hits[0].states]')" "a closed hit kept its files"
  keeper_ok "$home" clear w1 --hit 2 --not-applicable --text 'Read'
  assert_not_contains "$(row "$home" watch-w1-hit-1)" 'held: yes' "the row outlived its hits"
  silent "$home" "a cleared change was told again"
  pass "a changed file is told once, a second change is a new hit, and neither shows content"
}

test_a_file_that_is_gone_or_replaced_is_a_hit() {
  local home start name
  home=$(new_home file-replaced by-hand)
  mkdir "$home/f"
  for name in gone link folder pipe moved; do printf '%s\n' "$name" > "$home/f/$name"; done
  mkdir "$home/f/sub"
  printf 'x\n' > "$home/f/sub/file"
  watch_files "$home" w1 "$home/f/gone" "$home/f/link" "$home/f/folder" "$home/f/pipe" "$home/f/sub/file"
  rm -f "$home/f/gone" "$home/f/folder" "$home/f/pipe" "$home/f/sub/file"
  mv "$home/f/link" "$home/f/real"
  ln -s "$home/f/real" "$home/f/link"
  mkdir "$home/f/folder"
  mkfifo "$home/f/pipe"
  rmdir "$home/f/sub"
  printf 'x\n' > "$home/f/sub"
  start=$SECONDS
  check "$home"
  [ $((SECONDS - start)) -lt 4 ] || fail "a pipe held the check for $((SECONDS - start)) seconds"
  assert_contains "$OUT" "was met: hit 1" "replaced files were not told"
  assert_equals '["gone","not-regular","not-regular","not-regular","gone"]' "$(get "$home" w1 '.hits[0].states')" "the hit says something else"
  assert_equals '["absent","not-regular","not-regular","not-regular","absent"]' "$(get "$home" w1 '[.triggers[0].files[].seen]')" \
    "the stored values did not move"
  ok "$home" list w1
  assert_contains "$OUT" "\"$home/f/gone\" gone, \"$home/f/link\" not a regular file" "list does not say what happened"
  silent "$home" "the same change was told twice"
  printf 'gone\n' > "$home/f/gone"
  check "$home"
  assert_equals "[[\"$home/f/gone\"],[\"changed\"],0]" "$(hits "$home" w1 | jq -c '.[1]')" "a file that came back is no new hit"
  pass "a file that is gone, or is now a link, a folder or a pipe, is a hit, and no pipe holds the check"
}

test_the_approved_values_count_not_those_on_the_disk() {
  local home
  home=$(new_home file-approved by-hand)
  printf 'approved\n' > "$home/a"
  printf 'approved\n' > "$home/b"
  sha256sum "$home/a" "$home/b" > "$home/sums"
  printf 'changed since\n' > "$home/a"
  rm -f "$home/b"
  add "$home" w1 --hash "$home/sums"
  ok "${ADD[@]}"
  assert_equals "[\"$(cut -d' ' -f1 "$home/sums" | head -n 1)\"]" "$(get "$home" w1 '[.triggers[0].files[].seen] | unique')" \
    "add took the values from the disk"
  assert_not_contains "$(all_records "$home")" "$home/sums" "the record points at the list"
  sha256sum "$home/a" > "$home/sums"
  check "$home"
  assert_equals "[[[\"$home/a\",\"$home/b\"],[\"changed\",\"gone\"],0]]" "$(hits "$home" w1)" "a difference from before add is no hit"
  pass "add stores the approved values, so a difference that is there already is a hit at the first check"
}

test_what_cannot_be_looked_at_is_told_and_is_no_hit() {
  local home stored name
  home=$(new_home file-unread by-hand)
  mkdir "$home/f" "$home/f/shut"
  for name in big closed shut/in changes; do printf '%s\n' "$name" > "$home/f/$name"; done
  watch_files "$home" w1 "$home/f/big" "$home/f/closed" "$home/f/shut/in" "$home/f/changes"
  add "$home" w2 --exists "$home/f/shut/new"
  ok "${ADD[@]}"
  stored=$(get "$home" w1 '[.triggers[0].files[:3][].seen]')
  head -c 4194305 /dev/zero > "$home/f/big"
  if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$home/f/closed" "$home/f/shut"
  fi
  check "$home"
  assert_contains "$OUT" "watch w1: of what trigger 1 watches, 1 could not be looked at (over the limit of 4194304 bytes): \"$home/f/big\"" \
    "a file over the limit was not told"
  assert_not_contains "$OUT" "was met" "a file that could not be read was a hit"
  if [ "$(id -u)" -ne 0 ]; then
    assert_contains "$OUT" "watch w1: of what trigger 1 watches, 2 could not be looked at (no permission, or an error while reading): \"$home/f/closed\", \"$home/f/shut/in\"" \
      "files without permission were not told"
    assert_contains "$OUT" "watch w2: of what trigger 1 watches, 1 could not be looked at (no permission" \
      "a path that could not be looked at was silent"
  fi
  silent "$home" "the same failure was told twice in an hour"
  printf 'other\n' > "$home/f/changes"
  check "$home"
  assert_equals "[[[\"$home/f/changes\"],[\"changed\"],0]]" "$(hits "$home" w1)" "files that cannot be read hid another one's change"
  check_later "$home" 3700
  assert_contains "$OUT" "over the limit" "after an hour the failure was not told again"
  assert_equals "$stored" "$(get "$home" w1 '[.triggers[0].files[:3][].seen]')" "the value of a file that could not be read moved"
  chmod 755 "$home/f/shut"
  chmod 600 "$home/f/closed"
  printf 'big\n' > "$home/f/big"
  silent "$home" "a file that can be read again and is the same was a hit"
  pass "a file without permission or over the limit is told once an hour, is no hit, and keeps its value"
}

test_a_file_without_an_end_is_not_read_to_the_end() {
  local home start
  home=$(new_home file-endless by-hand)
  # A regular file of size 0 that goes on for gigabytes.
  if [ -f /proc/self/pagemap ] && [ -r /proc/self/pagemap ]; then
    mkdir -p "$home/data/watches"
    put "$home" w1 '.triggers = [{k: 1, kind: "hash", files: [{path: "/proc/self/pagemap", seen: ("a" * 64)}]}]'
    start=$SECONDS
    check "$home"
    [ $((SECONDS - start)) -lt 4 ] || fail "the check took $((SECONDS - start)) seconds"
    assert_contains "$OUT" "over the limit of 4194304 bytes" "a file without an end was not told"
    assert_not_contains "$OUT" "was met" "a file without an end was a hit"
  fi
  pass "a file whose size says 0 is read up to the limit only"
}

# Reading files gets no answer in time: a perl that never ends.
slow_disk() {  # <home>
  mkdir -p "$1/bin"
  printf '#!/bin/bash\n[[ "$*" != *Digest::SHA* ]] || exec sleep 60\nexec %q "$@"\n' "$(command -v perl)" > "$1/bin/perl"
  chmod +x "$1/bin/perl"
}

test_files_and_the_forge_do_not_use_up_each_others_time() {
  local home start
  home=$(new_home file-time by-hand)
  forge_new
  land 2 1 .github/a
  printf 'x\n' > "$home/a"
  watch_files "$home" w1 "$home/a"
  watch_files "$home" w2 "$home/a"
  put_paths "$home" w3
  printf 'y\n' > "$home/a"
  slow_disk "$home"
  start=$SECONDS
  OUT=$(FM_HOME="$home" PATH="$home/bin:$FAKEBIN:$PATH" "$WATCHES" check 2>/dev/null)
  [ $((SECONDS - start)) -lt 12 ] || fail "a slow disk held the check for $((SECONDS - start)) seconds"
  assert_contains "$OUT" "watch w1: of what trigger 1 watches, 1 could not be looked at (the time for reading files is used up" "the first watch was silent"
  assert_contains "$OUT" "watch w2: of what trigger 1 watches, 1 could not be looked at (the time for reading files is used up" "the watch without time left was silent"
  assert_contains "$OUT" "watch w3 was met" "a slow disk kept the forge from being asked"
  assert_equals w1 "$(cat "$home/state/.watches-last")" "the next run does not begin with the watch that got no time"
  printf '.\n' > "$GH_DIR/hangs"
  export FM_WATCHES_FORGE_SECONDS=1
  put_paths "$home" w0
  rm -f "$home/state/.watches-last"
  check "$home"
  unset FM_WATCHES_FORGE_SECONDS
  : > "$GH_DIR/hangs"
  assert_contains "$OUT" "watch w1 was met" "a forge that hangs kept a file from being read"
  pass "a slow disk and a slow forge do not use up each other's time"
}

test_strange_names_are_data() {
  local home dir name long
  home=$(new_home file-names by-hand)
  dir="$home/f"
  mkdir "$dir"
  local -a files=()
  for name in '$(touch ran)' '`touch ran`' 'with space' '-rf' '*' 'q"uote' 'a;touch ran' $'\303\251'; do
    printf 'x\n' > "$dir/$name"
    files+=("$dir/$name")
  done
  watch_files "$home" w1 "${files[@]}"
  silent "$home" "a strange name was read as another file"
  for name in "${files[@]}"; do printf 'y\n' > "$name"; done
  check "$home"
  assert_contains "$OUT" "was met: hit 1" "strange names were not told"
  assert_equals '[5,5,3]' "$(get "$home" w1 '.hits[0] | [(.files | length), (.states | length), .more]')" "the hit keeps more than five names"
  ok "$home" list w1
  assert_contains "$OUT" "\"$dir/\$(touch ran)\" changed" "a name was changed"
  assert_contains "$OUT" "\"$dir/*\" changed and 3 more" "the other names are not counted"
  assert_equals "" "$(LC_ALL=C tr -d '\n\040-\176' <<< "$OUT")" "the output holds other bytes than printable ASCII"
  assert_absent "$PWD/ran" "a name was run"
  assert_absent "$dir/ran" "a name was run"
  long=$'a\342\200\256b'
  printf 'x\n' > "$dir/$long"
  sha256sum "$dir/$long" > "$home/sums"
  add "$home" w2 --hash "$home/sums"
  refused "line 1 of" "${ADD[@]}"
  for name in '$(touch ran)' '-p' '*' 'with space' 'some;touch ran'; do
    add "$home" "x$((${#name}))" --exists "$name"
    ok "${ADD[@]}"
  done
  silent "$home" "a strange command name was found"
  assert_absent "$PWD/ran" "a command name was run"
  add "$home" w3 --exists "$long"
  refused "unknown field value" "${ADD[@]}"
  assert_not_contains "$OUT" $'\342\200\256' "a direction character was printed"
  pass "a name with shell text, a space, a star or a leading - is data, and a direction character is refused"
}

# A command that leaves a trace if anything runs it.
tool() {  # <file> <home>
  printf '#!/bin/sh\ntouch %q\n' "$2/ran" > "$1"
  chmod +x "$1"
}

test_s15_a_command_that_appears_is_a_hit_and_is_never_run() {
  local home
  home=$(new_home appears by-hand)
  mkdir "$home/bin"
  look() { OUT=$(FM_HOME="$home" PATH="$home/bin:$FAKEBIN:$PATH" "$WATCHES" check 2>/dev/null) || true; }
  add "$home" w1 --exists new-tool --exists "$home/new-file"
  ok "${ADD[@]}"
  look
  assert_equals "" "$OUT" "nothing appeared, but the check spoke"
  : > "$home/bin/new-tool"
  look
  assert_equals "" "$OUT" "a file that cannot be run was taken for the command"
  tool "$home/bin/new-tool" "$home"
  check "$home"
  assert_equals "" "$OUT" "another PATH than that of the check counted"
  look
  assert_contains "$OUT" "watch w1 was met: hit 1" "a command that appeared was not told"
  assert_equals '[[["new-tool"],["appeared"],0]]' "$(hits "$home" w1)" "the hit says something else"
  look
  assert_equals "" "$OUT" "the same command was told twice"
  tool "$home/new-file" "$home"
  look
  assert_contains "$OUT" "watch w1 was met: hit 2" "a file that appeared was not told"
  ok "$home" list w1
  assert_contains "$OUT" 'files: "new-tool" appeared' "list does not name the command"
  assert_contains "$OUT" 'trigger 1: "new-tool" appears' "list does not say what is waited for"
  rm -f "$home/bin/new-tool"
  look
  assert_equals "" "$OUT" "a command that went away was a hit"
  ln -s "$home/nowhere" "$home/other-file"
  tool "$home/bin/new-tool" "$home"
  look
  assert_contains "$OUT" "watch w1 was met: hit 3" "a command that came back was not told"
  assert_absent "$home/ran" "something named in a record was run"
  pass "S15: a command or a file that appears is a hit, by the PATH of the check, and is never run"
}

test_add_refuses_to_wait_for_what_is_there() {
  local home name
  home=$(new_home there by-hand)
  tool "$FAKEBIN/there-already" "$home"
  ln -s "$home/nowhere" "$home/dangling"
  for name in there-already "$home/data" "$home/dangling"; do
    add "$home" w1 --exists "$name"
    refused "is there already" "${ADD[@]}"
  done
  ok "$home" add w1 --title T --then L --review 2027-01-31 --person P
  RUN=keeper refused "is there already" "$home" edit w1 --exists there-already
  for name in bin/tool ./tool .. /a/../b /; do
    add "$home" w2 --exists "$name"
    refused "unknown field value" "${ADD[@]}"
  done
  if [ "$(id -u)" -ne 0 ]; then
    mkdir "$home/shut"
    chmod 000 "$home/shut"
    add "$home" w2 --exists "$home/shut/x"
    refused "no permission" "${ADD[@]}"
    chmod 755 "$home/shut"
  fi
  assert_absent "$home/ran" "add ran a command"
  pass "add and edit refuse to wait for what is there already"
}

test_100_files_with_long_paths_fit_with_a_hit_on_all() {
  local home dir i=0 name
  home=$(new_home file-many by-hand)
  dir="$home/f"
  mkdir "$dir"
  local -a files=()
  while [ "$i" -lt 100 ]; do
    i=$((i + 1))
    files+=("$dir/$(printf "%0$((199 - ${#dir}))d" "$i")")
    printf '%s\n' "$i" > "${files[-1]}"
  done
  assert_equals 200 "${#files[0]}" "the paths are not of the longest form"
  watch_files "$home" w1 "${files[@]}"
  silent "$home" "nothing changed, but the check spoke"
  for name in "${files[@]}"; do printf 'other\n' >> "$name"; done
  check "$home"
  assert_contains "$OUT" "was met: hit 1" "a change of all files was not recorded"
  assert_equals '[5,95]' "$(get "$home" w1 '.hits[0] | [(.files | length), .more]')" "the hit counts otherwise"
  silent "$home" "not every stored value moved"
  i=0
  while [ "$i" -lt 15 ]; do
    i=$((i + 1))
    for name in "${files[@]}"; do printf '%s\n' "$i" > "$name"; done
    check "$home"
    assert_contains "$OUT" "was met: hit $((i + 1))" "change $((i + 1)) of all files was not recorded"
  done
  pass "100 files with paths of 200 characters fit, and so do hits on all of them"
}

test_two_checks_at_once_tell_a_file_once() {
  local home
  home=$(new_home file-twice by-hand)
  printf 'x\n' > "$home/a"
  watch_files "$home" w1 "$home/a"
  printf 'y\n' > "$home/a"
  one_check() { FM_HOME="$home" PATH="$FAKEBIN:$PATH" "$WATCHES" check > "$home/$1.log" 2>&1; }
  one_check left | one_check right
  assert_equals 1 "$(get "$home" w1 '.hits | length')" "two checks at once recorded a change twice"
  pass "two checks at once record a changed file once"
}

test_a_hit_on_a_file_can_name_a_pull_request() {
  local home url i=0
  home=$(new_home file-pr by-hand)
  url="https://$REPO/pull/7"
  forge_new
  pull 7 open 9 0 README.md
  printf 'x\n' > "$home/a"
  sha256sum "$home/a" > "$home/sums"
  add "$home" w1 --hash "$home/sums" --exists no-such-tool
  ok "${ADD[@]}"
  refused "names a pull request" "$home" hit w1 --trigger 1 --text x
  refused "names a pull request" "$home" hit w1 --trigger 2 --text x
  ok "$home" hit w1 --trigger 1 --text 'This changes the script' --pr "$url"
  ok "$home" hit w1 --trigger 2 --text 'This installs the tool' --pr "https://$REPO/pull/8"
  RUN=keeper refused "still matches" "$home" clear w1 --hit 1 --read --text x
  keeper_ok "$home" clear w1 "$url" --head "$(sha 9)" --read --text x
  assert_equals '[[1],true]' "$(get "$home" w1 '[.clears[0].k, (.hits[0].closed != null)]')" "the clear was recorded otherwise"
  while [ "$i" -lt 12 ]; do
    i=$((i + 1))
    printf '%s\n' "$i" > "$home/a"
    check "$home"
    keeper_ok "$home" clear w1 --hit $((i + 2)) --read --text x
  done
  assert_equals "[[1,\"$url\"]]" "$(get "$home" w1 '[.hits[] | select(.closed != null and .pr != null) | [.n, .pr]]')" \
    "the closed hit that names the pull request was dropped, so a new head would pass"
  assert_equals 12 "$(get "$home" w1 '.hits | length')" "more closed hits were kept than the newest ten"
  pass "a hit on a file or a command can name a pull request, which then needs a clear for each head"
}

test_skipped_homes_are_named_and_forge_calls_only_read() {
  local home
  home=$(new_home list)
  forge_new
  put_paths "$home" w0
  silent "$home" "nothing changed, but the check spoke"
  printf -- '- far - test (host: elsewhere; root: /srv/far; home: /srv/far; scope: test; projects: none; added 2026-01-01)\n' > "$home/data/secondmates.md"
  put "$home" w1
  ok "$home" list
  assert_contains "$OUT" "not seen from here: far" "list hides the homes it cannot see"
  ok "$home" --help
  assert_contains "$OUT" "it stops only a merge through bin/fm-pr-merge.sh" "the help does not say what is missing"
  assert_no_grep BAD "$GH_DIR/all" "a forge call was not a plain GET"
  assert_grep "api --method GET --hostname github.com repos/acme/widgets/" "$GH_DIR/all" "no forge call was recorded"
  pass "list names the homes it cannot see, and every forge call was a GET"
}

# Run the named tests or, without an argument, all of them. The last test reads
# every forge call that this run made.
if [ "$#" -gt 0 ]; then
  fm_test_run "$@"
else
  fm_test_run \
    test_record_form_is_strict \
    test_s10_repo_and_branch_have_a_strict_form \
    test_r1_a_hit_names_only_a_row_of_its_own_watch \
    test_r2_a_pull_request_field_holds_one_url \
    test_record_file_must_be_private_whole_and_small \
    test_s2_paths_are_compared_as_text \
    test_match_results_are_told_apart \
    test_s1_every_home_and_always_the_own_one_is_read \
    test_r3_a_home_that_lost_its_parent_may_not_add_edit_or_arm \
    test_a_broken_record_anywhere_is_named \
    test_s8_writer_keeps_the_readers_limits \
    test_add_writes_a_private_record_and_one_row \
    test_edit_never_changes_a_trigger_in_place \
    test_retire_closes_the_row_and_archives \
    test_s5_only_the_keeping_session_judges \
    test_record_text_runs_nothing_and_opens_nothing \
    test_s3_file_names_are_printed_as_ascii_and_cut \
    test_s6_clear_reads_the_pull_request_itself \
    test_clear_by_commit_or_number_closes_no_head \
    test_g2_a_hit_of_a_pull_request_that_is_gone_can_be_closed \
    test_a_direct_push_hits_once_and_its_row_stays \
    test_s7_only_the_commit_a_cleared_pr_made_passes \
    test_s7_only_first_parents_are_walked \
    test_a_long_backlog_is_finished_over_several_runs \
    test_every_failure_of_the_check_prints_a_line \
    test_a_commit_list_cut_short_is_a_hit \
    test_a_very_large_change_is_recorded \
    test_open_pull_requests_are_compared_once_for_each_head \
    test_long_names_of_wide_characters_do_not_fill_a_record \
    test_later_pull_requests_wait_while_twenty_are_uncleared \
    test_a_landed_commit_needs_no_place \
    test_a_full_record_is_told_once_an_hour \
    test_a_head_trigger_hits_for_each_uncleared_head \
    test_a_person_reports_a_hit \
    test_two_writers_at_once_lose_nothing \
    test_two_checks_at_once_record_a_commit_once \
    test_a_backlog_kept_by_hand_is_not_written \
    test_a_row_that_fails_is_told_and_made_later \
    test_arm_registers_the_check_and_disarm_removes_it \
    test_a_forge_that_hangs_does_not_silence_the_check \
    test_r4_the_same_failure_is_told_once_an_hour \
    test_r4_only_the_kind_of_failure_counts \
    test_r4_a_note_that_cannot_be_used_silences_nothing \
    test_r4_time_that_runs_out_is_not_a_failure \
    test_each_run_starts_after_the_last_watch_it_finished \
    test_s15_files_and_names_have_a_strict_form \
    test_a_damaged_list_of_files_is_refused \
    test_s8_files_that_cannot_be_compared_are_refused_at_once \
    test_a_changed_file_is_told_once_and_a_second_change_again \
    test_a_file_that_is_gone_or_replaced_is_a_hit \
    test_the_approved_values_count_not_those_on_the_disk \
    test_what_cannot_be_looked_at_is_told_and_is_no_hit \
    test_a_file_without_an_end_is_not_read_to_the_end \
    test_files_and_the_forge_do_not_use_up_each_others_time \
    test_strange_names_are_data \
    test_s15_a_command_that_appears_is_a_hit_and_is_never_run \
    test_add_refuses_to_wait_for_what_is_there \
    test_100_files_with_long_paths_fit_with_a_hit_on_all \
    test_two_checks_at_once_tell_a_file_once \
    test_a_hit_on_a_file_can_name_a_pull_request \
    test_skipped_homes_are_named_and_forge_calls_only_read
fi

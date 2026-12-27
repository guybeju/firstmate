#!/usr/bin/env bash
# Tests for bin/fm-lavish.sh: lavish-axi, and what it starts, never keeps the
# caller's folder. A stand-in lavish-axi writes down its folder and arguments;
# no page is opened and no signal is sent.
#
# Usage: fm-lavish.test.sh [test-function...]
set -u

# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-lavish)

make_case() {  # <name>; sets CASE and WORKTREE
  CASE="$TMP_ROOT/$1"
  WORKTREE="$CASE/worktree"
  mkdir -p "$CASE/home" "$CASE/fakebin" "$WORKTREE/pages"
  echo page > "$WORKTREE/pages/board.html"
  cat > "$CASE/fakebin/lavish-axi" <<EOF
#!/usr/bin/env bash
{ pwd -P; printf '%s\n' "\$@"; } > "$CASE/call"
exit "\${FAKE_STATUS:-0}"
EOF
  chmod +x "$CASE/fakebin/lavish-axi"
}

run_from_worktree() {  # <argument>...; sets RC
  RC=0
  ( cd "$WORKTREE" && HOME="${CASE_HOME-$CASE/home}" PATH="$CASE/fakebin:$PATH" \
    "$ROOT/bin/fm-lavish.sh" "$@" ) > "$CASE/out" 2>&1 || RC=$?
}

test_a_page_opens_from_the_home_folder() {
  make_case open
  run_from_worktree pages/board.html --reopen
  expect_code 0 "$RC" "open: $(cat "$CASE/out")"
  assert_equals "$(cat "$CASE/call")" "$CASE/home"$'\n'"$WORKTREE/pages/board.html"$'\n--reopen' \
    "open: lavish-axi kept the worktree, or lost the page"
  pass "a page opens from the home folder, with its path made absolute"
}

test_poll_and_reply_go_the_same_way() {
  make_case poll
  echo text > "$WORKTREE/answer"
  run_from_worktree poll "$WORKTREE/pages/board.html" --agent-reply answer
  assert_equals "$(cat "$CASE/call")" \
    "$CASE/home"$'\npoll\n'"$WORKTREE/pages/board.html"$'\n--agent-reply\nanswer' \
    "poll: a reply text was taken for a file, or the folder was kept"
  FAKE_STATUS=7 run_from_worktree reply pages/board.html --agent-reply-file answer
  expect_code 7 "$RC" "reply: the exit status of lavish-axi was lost"
  assert_equals "$(tail -n 1 "$CASE/call")" "$WORKTREE/answer" "reply: the reply file was lost"
  pass "poll and reply start from the home folder too and keep text and exit status"
}

test_without_a_home_folder_nothing_starts() {
  make_case homeless
  CASE_HOME="$CASE/missing" run_from_worktree pages/board.html
  [ "$RC" -ne 0 ] || fail "homeless: a missing home folder was accepted"
  CASE_HOME='' run_from_worktree pages/board.html
  [ "$RC" -ne 0 ] || fail "homeless: an empty HOME was accepted"
  assert_absent "$CASE/call" "homeless: lavish-axi was started from the worktree"
  pass "without a home folder lavish-axi is not started"
}

if [ "$#" -gt 0 ]; then
  fm_test_run "$@"
else
  fm_test_run \
    test_a_page_opens_from_the_home_folder \
    test_poll_and_reply_go_the_same_way \
    test_without_a_home_folder_nothing_starts
fi

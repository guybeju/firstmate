#!/usr/bin/env bash
# Tests for bin/fm-folder-programs-lib.sh and bin/fm-terminal-process.sh: which
# programs in a task's folder a cleanup may stop, and what it says about the
# others. Nothing here sends a signal: every stand-in ends by itself once its
# keep file is gone. The cleanup that does send signals is tested in
# tests/fm-teardown.test.sh.
#
# Usage: fm-folder-programs.test.sh [test-function...]
set -u

# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TMP_ROOT=$(fm_test_tmproot fm-folder-programs)
# The libraries of the loop and the listeners read a home when they are loaded.
export FM_HOME="$TMP_ROOT/unused-home" FM_STATE_OVERRIDE="$TMP_ROOT/unused-home/state"
# shellcheck source=bin/fm-pr-lib.sh disable=SC1091
. "$ROOT/bin/fm-pr-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh disable=SC1091
. "$ROOT/bin/fm-wake-lib.sh"
# shellcheck source=bin/fm-procevent-lib.sh disable=SC1091
. "$ROOT/bin/fm-procevent-lib.sh"
# shellcheck source=bin/fm-folder-programs-lib.sh disable=SC1091
. "$ROOT/bin/fm-folder-programs-lib.sh"

if [ "$(uname -s)" != Linux ]; then
  echo "skip: the stand-ins and the display sign are tried on Linux only"
  exit 0
fi

STANDIN="$ROOT/tests/folder-program-standin.py"

new_case() {  # <name>; sets CASE, FOLDER and KEEP
  CASE="$TMP_ROOT/$1"
  FOLDER="$CASE/folder"
  KEEP="$CASE/keep"
  STANDIN_PIDS=
  mkdir -p "$FOLDER" "$CASE/state" "$CASE/.X11-unix"
  : > "$KEEP"
  fm_fp_begin task-x1 s1700000000.1.2 terminal
}

wait_for_file() {  # <path>
  local tries=0
  while [ ! -s "$1" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 200 ] || fail "$1 did not appear"
    sleep 0.05
  done
}

started() {  # <name>; sets PID
  wait_for_file "$KEEP.$1.pid"
  PID=$(cat "$KEEP.$1.pid")
  STANDIN_PIDS="$STANDIN_PIDS $PID"
}

standin() {  # <name> [option...]; a program in FOLDER that no terminal started
  local name=$1
  shift
  ( cd "$FOLDER" && exec python3 "$STANDIN" "$KEEP" --name "$name" "$@" ) &
  started "$name"
}

# Run a command line in a new terminal, whose shell becomes the task's root.
in_terminal() {  # <command>
  local command
  # shellcheck disable=SC2016 # the stand-in terminal's shell expands it
  printf -v command 'echo $$ > %q; cd %q; S=%q; K=%q; %s
cd /; while [ -e "$K" ]; do sleep 0.05; done' \
    "$CASE/shell.pid" "$FOLDER" "$STANDIN" "$KEEP" "$1"
  ( cd "$CASE" && exec python3 "$STANDIN" "$KEEP" --name terminal --terminal "$command" ) &
  started terminal
  wait_for_file "$CASE/shell.pid"
  SHELL_PID=$(cat "$CASE/shell.pid")
  STANDIN_PIDS="$STANDIN_PIDS $SHELL_PID"
}

end_case() {
  local pid tries=0
  rm -f "$KEEP"
  for pid in $STANDIN_PIDS; do
    while [ -n "$(ps -o pid= -p "$pid" 2>/dev/null)" ] && [ "$tries" -lt 200 ]; do
      [ "$(ps -o stat= -p "$pid" | cut -c1)" != Z ] || break
      tries=$((tries + 1))
      sleep 0.05
    done
  done
  wait
  [ "$tries" -lt 200 ] || fail "a stand-in did not end by itself"
}

judge() {  # sets VERDICT
  VERDICT=0
  fm_fp_judge "$FOLDER" || VERDICT=$?
}

# --- signs 1 and 2 ------------------------------------------------------------

test_a_program_of_the_terminal_may_be_stopped() {
  new_case own
  # shellcheck disable=SC2016 # the terminal's shell expands it
  in_terminal 'python3 "$S" "$K" --name own &'
  started own
  fm_fp_set_root "$SHELL_PID" || fail "own: the terminal's shell was refused"
  judge
  expect_code 0 "$VERDICT" "own: a program of the terminal was not cleared: $FM_FP_FOREIGN"
  assert_contains "$FM_FP_OWN" "$PID starttime=" "own: the program is not named as the task's"
  end_case
  pass "a live descendant of the task's terminal may be stopped"
}

test_a_program_without_the_terminal_is_refused() {
  new_case orphan
  # shellcheck disable=SC2016
  in_terminal 'python3 "$S" "$K" --name left --orphan &'
  started left
  local orphan=$PID
  fm_fp_set_root "$SHELL_PID" || fail "orphan: the terminal's shell was refused"
  judge
  expect_code 1 "$VERDICT" "orphan: a program that lost its parent was cleared"
  assert_contains "$FM_FP_FOREIGN" "$orphan not shown to come from this task's terminal" \
    "orphan: the refusal does not name the program and the reason"
  end_case
  pass "a program that lost its parent before the look is refused"
}

test_a_program_is_known_after_its_terminal_ended() {
  new_case survivor
  # shellcheck disable=SC2016
  in_terminal 'setsid python3 "$S" "$K" --name own & cd /; while [ ! -e "$K.end" ]; do sleep 0.05; done; exit'
  started own
  local own=$PID
  fm_fp_set_root "$SHELL_PID" || fail "survivor: the terminal's shell was refused"
  judge
  : > "$KEEP.end"
  while [ -n "$(ps -o pid= -p "$SHELL_PID" 2>/dev/null)" ]; do sleep 0.05; done
  judge
  expect_code 0 "$VERDICT" "survivor: the program was forgotten: $FM_FP_FOREIGN"
  assert_contains "$FM_FP_OWN" "$own " "survivor: the program is not named as the task's"
  standin late
  judge
  expect_code 1 "$VERDICT" "survivor: a program that came later was cleared"
  assert_contains "$FM_FP_FOREIGN" "$PID " "survivor: the later program is not named"
  end_case
  pass "the snapshot outlives the terminal and takes in nothing new"
}

test_the_same_number_with_another_start_is_another_program() {
  new_case reused
  local fakebin="$CASE/fakebin"
  mkdir -p "$fakebin"
  # shellcheck disable=SC2016
  in_terminal 'setsid python3 "$S" "$K" --name own & cd /; while [ ! -e "$K.end" ]; do sleep 0.05; done; exit'
  started own
  cat > "$fakebin/ps" <<EOF
#!/usr/bin/env bash
if [ "\$*" = "-p $PID -o lstart=" ] && [ -e "$KEEP.reused" ]; then
  echo "Tue Aug  4 10:00:01 2026"
  exit 0
fi
exec "$(command -v ps)" "\$@"
EOF
  chmod +x "$fakebin/ps"
  local PATH="$fakebin:$PATH" FM_PROC_ROOT_OVERRIDE="$CASE/no-proc"
  fm_fp_set_root "$SHELL_PID" || fail "reused: the terminal's shell was refused"
  judge
  expect_code 0 "$VERDICT" "reused: the program was refused: $FM_FP_FOREIGN"
  : > "$KEEP.end"
  while [ -n "$(ps -o pid= -p "$SHELL_PID" 2>/dev/null)" ]; do sleep 0.05; done
  : > "$KEEP.reused"
  judge
  expect_code 1 "$VERDICT" "reused: a program with another start time was cleared"
  end_case
  pass "the same number with another start time is another program"
}

test_a_program_that_becomes_another_one_keeps_its_place() {
  new_case exec
  # shellcheck disable=SC2016
  in_terminal 'sh -c '\''echo $$ > "$2.exec"; while [ ! -e "$2.go" ]; do :; done; exec python3 "$1" "$2" --name changed'\'' x "$S" "$K" & cd /; while [ ! -e "$K.end" ]; do sleep 0.05; done'
  wait_for_file "$KEEP.exec"
  fm_fp_set_root "$SHELL_PID" || fail "exec: the terminal's shell was refused"
  judge
  : > "$KEEP.go"
  started changed
  assert_equals "$PID" "$(cat "$KEEP.exec")" "exec: the fixture started another process"
  judge
  expect_code 0 "$VERDICT" "exec: the program was refused after it became another one: $FM_FP_FOREIGN"
  : > "$KEEP.end"
  end_case
  pass "a program that becomes another one stays the task's own"
}

test_without_a_terminal_nothing_is_the_tasks_own() {
  new_case rootless
  judge
  expect_code 0 "$VERDICT" "rootless: an empty folder was refused"
  standin user
  judge
  expect_code 1 "$VERDICT" "rootless: a program was cleared without a terminal"
  end_case
  pass "without a terminal an empty folder passes and any program refuses"
}

test_a_folder_with_other_letters_is_seen() {
  new_case letters
  FOLDER="$CASE/測試 a"
  mkdir -p "$FOLDER"
  standin user
  LC_ALL=C judge
  expect_code 1 "$VERDICT" "letters: a program in a folder with other letters was missed"
  end_case
  pass "a folder name outside ASCII is compared correctly"
}

test_another_folder_is_not_looked_at() {
  new_case neighbour
  local folder=$FOLDER
  FOLDER="$CASE/folder-2"
  mkdir -p "$FOLDER"
  standin user
  FOLDER=$folder
  judge
  expect_code 0 "$VERDICT" "neighbour: a program in a folder with the same start was counted"
  end_case
  pass "a program in a folder with a longer name is not counted"
}

# --- signs 3 and 4 --------------------------------------------------------------

test_a_program_on_a_display_is_refused() {
  new_case display
  # shellcheck disable=SC2016
  in_terminal 'python3 "$S" "$K" --name browser --display "${K%/*}/.X11-unix/X77" --display-when "$K.open" &'
  started browser
  fm_fp_set_root "$SHELL_PID" || fail "display: the terminal's shell was refused"
  judge
  expect_code 0 "$VERDICT" "display: refused before it was connected: $FM_FP_FOREIGN"
  : > "$KEEP.open"
  local tries=0
  while [ "$VERDICT" = 0 ] && [ "$tries" -lt 40 ]; do
    sleep 0.1
    tries=$((tries + 1))
    judge
  done
  expect_code 1 "$VERDICT" "display: a program connected to a display was cleared"
  assert_contains "$FM_FP_FOREIGN" "$PID connected to a display" "display: the reason is missing"
  end_case
  pass "a program of the task is refused from the moment it connects to a display"
}

test_a_line_break_in_a_name_hides_no_connection() {
  local name
  new_case split-names
  ln -s "$(command -v python3)" "$CASE/"$'x\ny'
  # shellcheck disable=SC2016
  in_terminal 'odd="${K%/*}/x
y"
    "$odd" "$S" "$K" --name browser --display "${K%/*}/.X11-unix/X77" &
    setsid "$odd" "$S" "$K" --name server --listen &'
  fm_fp_set_root "$SHELL_PID" || fail "split-names: the terminal's shell was refused"
  for name in browser server; do
    started "$name"
    [ ! -r "/proc/$PID/comm" ] || assert_equals "$(grep -c '' "/proc/$PID/comm")" 2 \
      "split-names: the fixture's name has no line break"
    judge
    expect_code 1 "$VERDICT" "split-names: $name was cleared"
    case "$name" in
      browser) assert_contains "$FM_FP_FOREIGN" "$PID connected to a display" "split-names: the display" ;;
      server) assert_contains "$FM_FP_FOREIGN" "$PID a server that was detached on purpose" "split-names: the server" ;;
    esac
  done
  end_case
  pass "a line break in a program's name hides neither its display nor its server"
}

test_a_display_in_a_folder_with_a_space_or_a_line_break_is_seen() {
  local name
  new_case split-paths
  mkdir -p "$CASE/a b/.X11-unix" "$CASE/"$'c\nd'
  # shellcheck disable=SC2016
  in_terminal 'python3 "$S" "$K" --name x11 --display "${K%/*}/a b/.X11-unix/X77" &
    python3 "$S" "$K" --name wayland --display "${K%/*}/c
d/wayland-0" &'
  fm_fp_set_root "$SHELL_PID" || fail "split-paths: the terminal's shell was refused"
  started x11
  started wayland
  judge
  expect_code 1 "$VERDICT" "split-paths: both programs were cleared"
  for name in x11 wayland; do
    assert_contains "$FM_FP_FOREIGN" "$(cat "$KEEP.$name.pid") connected to a display" "split-paths: $name"
  done
  end_case
  pass "a space or a line break in the folder of a display's socket does not hide it"
}

test_a_gamescope_display_is_seen() {
  new_case gamescope
  # shellcheck disable=SC2016
  in_terminal 'python3 "$S" "$K" --name game --display "${K%/*}/gamescope-0" &'
  started game
  fm_fp_set_root "$SHELL_PID" || fail "gamescope: the terminal's shell was refused"
  judge
  expect_code 1 "$VERDICT" "gamescope: the program was cleared"
  assert_contains "$FM_FP_FOREIGN" "$PID connected to a display" "gamescope: the reason"
  end_case
  pass "a program on a gamescope display is refused"
}

# Without the kernel's socket interface ss lists connections with peer 0.
test_a_socket_list_without_peers_is_unreadable_and_an_empty_one_is_not() {
  new_case no-peers
  mkdir -p "$CASE/fakebin"
  # shellcheck disable=SC2016 # the stand-in expands it
  printf '#!/bin/sh\ncase "$1" in -x*) cat "%s" ;; esac\n' "$CASE/rows" > "$CASE/fakebin/ss"
  chmod +x "$CASE/fakebin/ss"
  # shellcheck disable=SC2016
  in_terminal 'python3 "$S" "$K" --name own &'
  started own
  fm_fp_set_root "$SHELL_PID" || fail "no-peers: the terminal's shell was refused"
  printf 'u_str ESTAB 0 0 %s 11 * 0\nu_str ESTAB 0 0 * 12 * 0\n' /tmp/.X11-unix/X0 > "$CASE/rows"
  PATH="$CASE/fakebin:$PATH" judge
  expect_code 1 "$VERDICT" "no-peers: a list that names no peer cleared the program"
  assert_contains "$FM_FP_FOREIGN" "$PID its connections cannot be read" "no-peers: the reason"
  : > "$CASE/rows"
  PATH="$CASE/fakebin:$PATH" judge
  expect_code 0 "$VERDICT" "no-peers: a machine without a connection was refused: $FM_FP_FOREIGN"
  printf 'u_dgr UNCONN 0 0 * 11 * 0\n' > "$CASE/rows"
  PATH="$CASE/fakebin:$PATH" judge
  expect_code 0 "$VERDICT" "no-peers: an unconnected socket alone was refused: $FM_FP_FOREIGN"
  end_case
  pass "connections that all lack their peer refuse, and no connection at all does not"
}

# Prints a command that runs another one in a network namespace of its own.
other_network() {
  if unshare --user --map-root-user --net true 2>/dev/null; then
    echo 'unshare --user --map-root-user --net'
  elif bwrap --dev-bind / / --unshare-net true 2>/dev/null; then
    echo 'bwrap --dev-bind / / --unshare-net'
  else
    return 1
  fi
}

test_a_program_in_another_network_namespace_is_refused() {
  local enter
  if ! enter=$(other_network); then
    echo "skip: another network namespace: neither unshare nor bwrap may make one here"
    return 0
  fi
  new_case other-network
  # shellcheck disable=SC2016
  in_terminal "$enter"' python3 "$S" "$K" --name browser --display "${K%/*}/.X11-unix/X77" &'
  started browser
  [ "$(readlink "/proc/$PID/ns/net")" != "$(readlink /proc/self/ns/net)" ] \
    || fail "other-network: the fixture shares this network namespace"
  fm_fp_set_root "$SHELL_PID" || fail "other-network: the terminal's shell was refused"
  judge
  expect_code 1 "$VERDICT" "other-network: a program that ss cannot see was cleared"
  assert_contains "$FM_FP_FOREIGN" "$PID its connections cannot be read" "other-network: the reason"
  end_case
  pass "a program in another network namespace is refused (${enter%% *})"
}

test_a_detached_server_is_refused_and_a_background_server_is_not() {
  new_case servers
  # shellcheck disable=SC2016
  in_terminal 'python3 "$S" "$K" --name terminal-server --listen &
    setsid sh -c '\''python3 "$1" "$2" --name background-server --listen & wait'\'' tool "$S" "$K" &'
  started terminal-server
  started background-server
  fm_fp_set_root "$SHELL_PID" || fail "servers: the terminal's shell was refused"
  judge
  expect_code 0 "$VERDICT" "servers: a server of a background command was refused: $FM_FP_FOREIGN"
  end_case

  new_case detached
  # shellcheck disable=SC2016
  in_terminal 'setsid python3 "$S" "$K" --name detached --listen &
    setsid python3 "$S" "$K" --name quiet &'
  started quiet
  started detached
  fm_fp_set_root "$SHELL_PID" || fail "detached: the terminal's shell was refused"
  judge
  expect_code 1 "$VERDICT" "detached: a detached server was cleared"
  assert_equals "$FM_FP_FOREIGN" "$PID a server that was detached on purpose"$'\n' \
    "detached: not exactly the server is refused"
  end_case
  pass "only a listening program that leads its own session without a terminal is refused"
}

test_the_folder_policy_asks_only_for_the_display() {
  new_case folder-policy
  fm_fp_begin task-x1 '' folder
  standin leftover
  judge
  expect_code 0 "$VERDICT" "folder-policy: a leftover was refused: $FM_FP_FOREIGN"
  standin browser --display "$CASE/.X11-unix/X77"
  judge
  expect_code 1 "$VERDICT" "folder-policy: a program on a display was cleared"
  end_case
  pass "the T3 policy refuses a program on a display and no other"
}

# --- signs that cannot be read -----------------------------------------------------

test_an_unreadable_sign_refuses_only_for_a_program_in_the_folder() {
  new_case unreadable
  local fakebin="$CASE/fakebin"
  mkdir -p "$fakebin"
  printf '#!/bin/sh\nexit 1\n' > "$fakebin/ss"
  chmod +x "$fakebin/ss"
  PATH="$fakebin:$PATH" judge
  expect_code 0 "$VERDICT" "unreadable: an empty folder was refused"
  # shellcheck disable=SC2016
  in_terminal 'python3 "$S" "$K" --name own &'
  started own
  fm_fp_set_root "$SHELL_PID" || fail "unreadable: the terminal's shell was refused"
  PATH="$fakebin:$PATH" judge
  expect_code 1 "$VERDICT" "unreadable: a program with unreadable connections was cleared"
  assert_contains "$FM_FP_FOREIGN" "$PID its connections cannot be read" "unreadable: reason"
  end_case
  pass "connections that cannot be read refuse only for a program in the folder"
}

test_a_failed_look_at_the_folders_is_not_an_empty_folder() {
  new_case failed-look
  local fakebin="$CASE/fakebin" sparse="$CASE/sparse" name message
  mkdir -p "$fakebin" "$sparse"
  printf '#!/bin/sh\nexit 1\n' > "$fakebin/lsof"
  chmod +x "$fakebin/lsof"
  PATH="$fakebin:$PATH" judge
  expect_code 2 "$VERDICT" "failed-look: a failing lsof passed for an empty folder"
  message=$(fm_fp_refuse first 2 "$FOLDER" 2>&1)
  assert_contains "$message" "cannot determine which programs run in $FOLDER" "failed-look: message"
  for name in awk bash cat cut date grep id ls perl ps python3 readlink sed sort ss tr uname; do
    ln -s "$(command -v "$name")" "$sparse/$name"
  done
  PATH="$sparse" FM_PROC_ROOT_OVERRIDE="$CASE/no-proc" judge
  expect_code 2 "$VERDICT" "failed-look: no way to look passed for an empty folder"
  standin user
  PATH="$sparse" judge
  expect_code 1 "$VERDICT" "failed-look: without lsof the program was not seen through /proc"
  end_case
  pass "a failed look refuses, and /proc alone is enough"
}

# --- the terminal process -------------------------------------------------------------

test_a_terminal_process_that_owns_every_orphan_is_refused() {
  new_case manager
  ! fm_fp_set_root 1 || fail "manager: process 1 was taken for a terminal"
  ! fm_fp_set_root "$$" || fail "manager: an ancestor of the cleanup was taken for the terminal"
  # Like the user's service manager or a terminal server: no terminal of its own.
  standin server --own-session
  ! fm_fp_set_root "$PID" || fail "manager: a process without a terminal was taken for one"
  assert_equals "$FM_FP_ROOT" '' "manager: a refused process stayed recorded"
  end_case
  pass "a service manager, a terminal server and an ancestor are no terminal process"
}

test_the_start_line_records_the_terminal_process() {
  new_case record
  # shellcheck disable=SC2016
  in_terminal "$(printf '%q %q task-x1; ' "$ROOT/bin/fm-terminal-process.sh" "$CASE/state")"' python3 "$S" "$K" --name own &'
  started own
  fm_fp_set_recorded_root "$CASE/state" task-x1 || fail "record: the recorded terminal was refused"
  assert_equals "${FM_FP_ROOT%% *}" "$SHELL_PID" "record: another process than the shell was recorded"
  judge
  expect_code 0 "$VERDICT" "record: a program of the recorded terminal was refused"

  local path="$CASE/state/task-x1.terminal-process" good
  good=$(cat "$path")
  printf '%s\n' "${good%$'\n'*}" "another-boot" > "$path"
  ! fm_fp_set_recorded_root "$CASE/state" task-x1 || fail "record: a record of another boot was used"
  printf '%s\nstarttime=1\n%s\n' "$SHELL_PID" "${good##*$'\n'}" > "$path"
  ! fm_fp_set_recorded_root "$CASE/state" task-x1 || fail "record: a reused number was used"
  printf '%s\n' "$SHELL_PID" > "$path"
  ! fm_fp_set_recorded_root "$CASE/state" task-x1 || fail "record: a record cut short was used"
  ! fm_fp_set_recorded_root "$CASE/state" task-x2 || fail "record: a missing record was used"
  end_case
  pass "the recorded terminal process holds for this boot and this start only"
}

# --- a home's own loop and listeners ---------------------------------------------------

# FOLDER becomes a home whose scripts are stand-ins under the real names. Each
# starts one program in the home and waits for it.
new_home() {  # <name>
  local script
  new_case "$1"
  mkdir -p "$FOLDER/bin" "$FOLDER/state/.watch.lock" "$FOLDER/state/procevent" "$CASE/claims"
  chmod 700 "$FOLDER/state"
  FM_PROCEVENT_CLAIM_ROOT="$CASE/claims"
  for script in fm-watch-arm.sh fm-watch.sh fm-procevent.sh; do
    cat > "$FOLDER/bin/$script" <<EOF
#!/usr/bin/env bash
cd "$FOLDER"
echo \$\$ > "$CASE/\$FM_TEST_AS.pid"
[ "\$FM_TEST_AS" != arm ] || { FM_TEST_AS=loop "$FOLDER/bin/fm-watch.sh" & }
\${FM_TEST_UNDER:-} python3 "$STANDIN" "$KEEP" --name "\$FM_TEST_AS-child" \${FM_TEST_CHILD:-} &
wait
EOF
    chmod +x "$FOLDER/bin/$script"
  done
}

home_script() {  # <name> <script> [argument...]; sets PID
  local name=$1 script=$2
  shift 2
  FM_TEST_AS=$name "$FOLDER/bin/$script" "$@" &
  wait_for_file "$CASE/$name.pid"
  started "$name-child"
  PID=$(cat "$CASE/$name.pid")
  STANDIN_PIDS="$STANDIN_PIDS $PID"
}

start_loop() {  # starts the arm script, and through it the loop with its lock
  home_script arm fm-watch-arm.sh
  wait_for_file "$CASE/loop.pid"
  started loop-child
  record_loop "$(cat "$CASE/loop.pid")" "$FOLDER"
}

record_loop() {  # <pid> <home>
  local lock="$FOLDER/state/.watch.lock"
  echo "$1" > "$lock/pid"
  echo "$2" > "$lock/fm-home"
  echo "$2/bin/fm-watch.sh" > "$lock/watcher-path"
  fm_pid_identity "$1" > "$lock/pid-identity"
}

start_runner() {  # <source-id> <home>; a runner with its claim
  home_script "$1" fm-procevent.sh _start "$1"
  RUNNER=$PID
  RUNNER_IDENTITY=$(fm_pid_identity "$RUNNER")
  printf '%s\n' "$2" "$RUNNER" token "$RUNNER_IDENTITY" "$2/state/procevent" '' active \
    > "$FM_PROCEVENT_CLAIM_ROOT/$1.claim"
}

start_guard() {  # <name> <source-id> <runner-pid> <runner-identity>
  home_script "$1" fm-procevent.sh _owner-watchdog "$2" "$3" "$4" \
    "$FOLDER/state/procevent/.owner-guard-ready.x" 1 2
}

judge_home() {
  fm_fp_leave_out_home "$FOLDER"
  judge
}

test_a_homes_own_loop_and_listeners_do_not_count() {
  new_home home-own
  start_loop
  start_runner src "$FOLDER"
  start_guard guard src "$RUNNER" "$RUNNER_IDENTITY"
  judge
  assert_equals "$(wc -l <<< "$FM_FP_FOUND")" 8 "home-own: the fixture is not in the home"
  expect_code 1 "$VERDICT" "home-own: without the records everything counts"
  judge_home
  expect_code 0 "$VERDICT" "home-own: the home's own programs count: $FM_FP_FOREIGN"
  assert_equals "$FM_FP_OWN" '' "home-own: a program of the home is named as one to stop"
  standin foreign
  judge
  expect_code 1 "$VERDICT" "home-own: a foreign program beside them was not seen"
  assert_equals "${FM_FP_FOREIGN%% *}" "$PID" "home-own: another program than the foreign one is named"
  end_case
  pass "the loop, its script, the runner, its guard and all their children are left out"
}

test_a_homes_own_loop_below_the_terminal_is_not_to_be_stopped() {
  new_home home-terminal
  in_terminal "FM_TEST_AS=arm \"\$PWD/bin/fm-watch-arm.sh\" & python3 \"\$S\" \"\$K\" --name mate &"
  wait_for_file "$CASE/loop.pid"
  started loop-child
  record_loop "$(cat "$CASE/loop.pid")" "$FOLDER"
  started mate
  fm_fp_set_root "$SHELL_PID" || fail "home-terminal: the terminal's shell was refused"
  judge_home
  expect_code 0 "$VERDICT" "home-terminal: $FM_FP_FOREIGN"
  assert_equals "${FM_FP_OWN%% *}" "$PID" "home-terminal: the mate's own program is not first"
  assert_equals "$(grep -c . <<< "$FM_FP_OWN")" 1 "home-terminal: the loop would be stopped: $FM_FP_OWN"
  end_case
  pass "a loop that descends from the terminal is left out all the same"
}

test_a_foreign_program_below_a_listener_still_counts() {
  local options
  for options in '--listen' "--display @X"; do
    new_home "home-below${options%% *}"
    FM_TEST_UNDER=setsid FM_TEST_CHILD=${options/@X/$CASE/.X11-unix/X77} start_runner src "$FOLDER"
    judge_home
    expect_code 1 "$VERDICT" "home-below: a program with $options below a listener was left out"
    assert_equals "${FM_FP_FOREIGN%% *}" "$(cat "$KEEP.src-child.pid")" "home-below: another program is named"
    end_case
  done
  pass "a detached server and a program on a display count, also below a listener"
}

test_only_records_of_this_home_leave_a_program_out() {
  new_home home-records
  mkdir -p "$CASE/other/state"
  local runner identity
  start_loop
  record_loop "$(cat "$CASE/loop.pid")" "$CASE/other"
  judge_home
  assert_equals "$(grep -c . <<< "$FM_FP_FOREIGN")" 4 "home-records: a lock of another home was used"
  record_loop "$(cat "$CASE/loop.pid")" "$FOLDER"
  echo "linux-starttime=1 cmdline-hex=00" > "$FOLDER/state/.watch.lock/pid-identity"
  judge_home
  assert_equals "$(grep -c . <<< "$FM_FP_FOREIGN")" 4 "home-records: a lock of an earlier process was used"
  record_loop "$(cat "$CASE/loop.pid")" "$FOLDER"
  judge_home
  expect_code 0 "$VERDICT" "home-records: the fixture's own lock: $FM_FP_FOREIGN"

  start_runner other "$CASE/other"
  judge_home
  assert_equals "$(grep -c . <<< "$FM_FP_FOREIGN")" 2 "home-records: a claim of another home was used"
  rm -f "$FM_PROCEVENT_CLAIM_ROOT/other.claim"
  start_runner src "$FOLDER"
  runner=$RUNNER
  identity=$RUNNER_IDENTITY
  start_guard guard-id src2 "$runner" "$identity"
  start_guard guard-number src "$$" "$identity"
  start_guard guard-identity src "$runner" "${identity}00"
  judge_home
  assert_equals "$(grep -c . <<< "$FM_FP_FOREIGN")" 8 "home-records: a guard of another runner was left out"
  end_case
  pass "a lock, a claim or a guard that does not match exactly leaves nothing out"
}

# --- the message -----------------------------------------------------------------------

test_the_message_gives_facts_and_no_way_to_stop_the_program() {
  new_case message
  local message word
  FM_TASK_ID=task-x1 standin user --display "$CASE/.X11-unix/X77"
  judge
  message=$(fm_fp_refuse first "$VERDICT" "$FOLDER" 2>&1)
  assert_contains "$message" "nothing was stopped or changed" "message: the first refusal"
  assert_contains "$message" "process $PID, started 20" "message: number and start time"
  assert_contains "$message" "(task started $(date -d @1700000000 '+%F %T'))" "message: the task's start"
  assert_contains "$message" "folder $FOLDER, FM_TASK_ID this task's, display connected" "message: signs"
  assert_contains "$message" "FM_TASK_ID alone proves nothing" "message: what the mark is worth"
  assert_contains "$message" "otherwise ask the user" "message: the next step"
  for word in --force 'treehouse return' kill 'lose the' 'top it' ' end it'; do
    assert_not_contains "$message" "$word" "message: it shows a way to stop the program"
  done
  FM_FP_STOPPED='sleep process 4242'
  message=$(fm_fp_refuse late "$VERDICT" "$FOLDER" 2>&1)
  assert_not_contains "$message" "nothing was stopped" "message: a late refusal claims nothing happened"
  assert_contains "$message" "stopped before: sleep process 4242" "message: what was stopped"
  end_case
  pass "the message gives facts, sends the reader to the user, and tells early from late"
}

test_a_name_cannot_write_lines_of_its_own() {
  new_case names
  local message
  ln -s "$(command -v python3)" "$CASE/"$'x\nREFUSED: y'
  FOLDER="$FOLDER/"$'sub\nREFUSED: z\e[2J'"$(printf 'l%.0s' {1..150})"
  mkdir -p "$FOLDER"
  ( cd "$FOLDER" && exec "$CASE/"$'x\nREFUSED: y' "$STANDIN" "$KEEP" --name odd ) &
  started odd
  judge
  expect_code 1 "$VERDICT" "names: the program was cleared"
  message=$(fm_fp_refuse first "$VERDICT" "$FOLDER" 2>&1)
  assert_equals "$(grep -c '^REFUSED' <<< "$message")" 1 "names: a name wrote a line of its own"
  assert_equals "$(LC_ALL=C tr -d '\012\040-\176' <<< "$message")" '' "names: control characters"
  [ "$(awk '{ if (length > most) most = length } END { print most }' <<< "$message")" -lt 520 ] \
    || fail "names: a long folder is not cut"
  end_case
  pass "names and folders are one bounded line without control characters"
}

if [ "$#" -gt 0 ]; then
  fm_test_run "$@"
else
  fm_test_run \
    test_a_program_of_the_terminal_may_be_stopped \
    test_a_program_without_the_terminal_is_refused \
    test_a_program_is_known_after_its_terminal_ended \
    test_the_same_number_with_another_start_is_another_program \
    test_a_program_that_becomes_another_one_keeps_its_place \
    test_without_a_terminal_nothing_is_the_tasks_own \
    test_a_folder_with_other_letters_is_seen \
    test_another_folder_is_not_looked_at \
    test_a_program_on_a_display_is_refused \
    test_a_line_break_in_a_name_hides_no_connection \
    test_a_display_in_a_folder_with_a_space_or_a_line_break_is_seen \
    test_a_gamescope_display_is_seen \
    test_a_socket_list_without_peers_is_unreadable_and_an_empty_one_is_not \
    test_a_program_in_another_network_namespace_is_refused \
    test_a_detached_server_is_refused_and_a_background_server_is_not \
    test_the_folder_policy_asks_only_for_the_display \
    test_an_unreadable_sign_refuses_only_for_a_program_in_the_folder \
    test_a_failed_look_at_the_folders_is_not_an_empty_folder \
    test_a_terminal_process_that_owns_every_orphan_is_refused \
    test_the_start_line_records_the_terminal_process \
    test_a_homes_own_loop_and_listeners_do_not_count \
    test_a_homes_own_loop_below_the_terminal_is_not_to_be_stopped \
    test_a_foreign_program_below_a_listener_still_counts \
    test_only_records_of_this_home_leave_a_program_out \
    test_the_message_gives_facts_and_no_way_to_stop_the_program \
    test_a_name_cannot_write_lines_of_its_own
fi

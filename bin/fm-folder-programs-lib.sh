#!/usr/bin/env bash
# fm-folder-programs-lib.sh - which programs run in a task's folder, and which
# of them a cleanup may stop. Sourced; no source-time side effects.
#
# `treehouse return` and a folder removal end or strand every program whose
# working directory is in the folder, whoever started it. This file is the one
# owner of the check that stands in front of them.
#
# A program may be stopped only when all of these hold (policy `terminal`):
#   1. its working directory is one of the task's folders;
#   2. it is the task's own terminal process or was a live descendant of it in
#      the snapshot, with the same pid and start time now;
#   3. it is not connected to a display;
#   4. it is not a detached server: listening on TCP, without a terminal, and
#      leading its own session.
# One program that fails a sign, or whose sign cannot be read, means that no
# program gets a signal. A leftover that lost its parent before the snapshot is
# such a program: nothing readable tells it from a browser the worker opened.
# Policy `folder` (T3 only, docs/t3code-backend.md) asks for signs 1 and 3.
#
# A secondmate's home also holds the home's own loop and listeners, which are
# detached on purpose and end through their own scripts. fm_fp_leave_out_home
# leaves them out of the judgement by the records of that home: they do not
# count against the cleanup and are never named as programs to stop. Signs 3
# and 4 hold for them too.
#
# The terminal process is refused when it has no controlling terminal or is an
# ancestor of the caller: the service manager and a terminal server would
# otherwise turn every orphan into a descendant.
#
# Reads: working directories from lsof and, where /proc exists, from /proc too,
# because lsof escapes non-ASCII folder names; without lsof /proc alone is
# enough, and with neither the look fails. Display and TCP on Linux from ss and
# the process's own descriptors; on macOS the display sign is a program path
# inside an .app folder and TCP comes from lsof (from documentation, not tried).
# Not seen as a display: one reached over TCP (X11 through ssh), and a Wayland
# socket whose compositor chose a name other than wayland-N or gamescope-N.
# Not seen in the folder: a program whose working directory may not be read, or
# that has the folder under another path, as in a sandbox. Neither gets a signal,
# and treehouse does not see them either, so the folder is returned under them.
#
# Use:
#   fm_fp_begin <task-id> <spawn_gen> <terminal|folder>
#   fm_fp_set_root <pid> [<identity>]
#   fm_fp_leave_out_home <home>   needs fm-pr-lib.sh, fm-wake-lib.sh and
#                                 fm-procevent-lib.sh from the caller
#   fm_fp_judge <dir>...          0 all may be stopped, 1 some may not, 2 unreadable
#   fm_fp_wait_empty <dir>...     0 once no program is left there
#   fm_fp_refuse <first|late> <judge-status> <dir>...   the message, on stderr
#   fm_fp_require_empty <dir>...  fm_fp_wait_empty, or the late message
#   fm_fp_refuse_rest <judge-status> <dir>...   the late message about whatever
#                                 the last look found
#   fm_fp_return_slot <task-id> <from-dir> <slot>   for a start that failed
#   fm_fp_return_by_hand <from-dir> <slot>          the command, for a message
# This file sends no signal itself; bin/fm-teardown.sh does, on what fm_fp_judge
# allows. treehouse sends its own in fm_fp_return_slot, after the empty look.
# FM_FP_* variables carry the state of one task; a nested cleanup declares them
# local to keep its caller's.

fm_fp_begin() {  # <task-id> <spawn_gen> <terminal|folder>
  FM_FP_TASK=$1
  FM_FP_POLICY=$3
  FM_FP_ROOT=
  FM_FP_SNAPSHOT=
  FM_FP_LEFT_ROOTS=
  FM_FP_LEFT_OUT=
  FM_FP_FROZEN=0
  FM_FP_STOPPED=
  FM_FP_FOUND=
  FM_FP_OWN=
  FM_FP_FOREIGN=
  FM_FP_FAILED_DIR=
  FM_FP_TASK_START=unknown
  local epoch=${2#s}
  epoch=${epoch%%.*}
  case "$2:$epoch" in
    s*:*[!0-9]*|s*:) ;;
    s*) FM_FP_TASK_START=$(date -d "@$epoch" '+%F %T' 2>/dev/null \
      || date -r "$epoch" '+%F %T' 2>/dev/null) || FM_FP_TASK_START=unknown ;;
  esac
}

# --- reading one process ----------------------------------------------------

# Birth identity: unlike the command line it survives an exec.
fm_fp_identity() {  # <pid>
  local proc_root=${FM_PROC_ROOT_OVERRIDE:-/proc} stat_line value
  local -a fields
  if [ -r "$proc_root/$1/stat" ]; then
    stat_line=$(cat "$proc_root/$1/stat" 2>/dev/null) || return 1
    read -r -a fields <<< "${stat_line##*)}"
    [ "${#fields[@]}" -ge 20 ] || return 1
    case "${fields[19]}" in ''|*[!0-9]*) return 1 ;; esac
    printf 'starttime=%s\n' "${fields[19]}"
    return 0
  fi
  value=$(LC_ALL=C ps -p "$1" -o lstart= 2>/dev/null) || return 1
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  [ -n "$value" ] || return 1
  case "$value" in *[[:cntrl:]]*) return 1 ;; esac
  printf 'lstart=%s\n' "$value"
}

fm_fp_same() {  # <pid> <identity>
  local current
  current=$(fm_fp_identity "$1") && [ "$current" = "$2" ]
}

fm_fp_list_has() {  # <newline-list> <line>
  case $'\n'"$1"$'\n' in *$'\n'"$2"$'\n'*) return 0 ;; esac
  return 1
}

fm_fp_has_terminal() {  # <pid>; 0 yes, 1 no, 2 unreadable
  local tty
  tty=$(ps -p "$1" -o tty= 2>/dev/null) || return 2
  tty=${tty//[[:space:]]/}
  case "$tty" in '') return 2 ;; \?*|-) return 1 ;; esac
}

# --- the task's terminal process and its descendants --------------------------

fm_fp_is_own_ancestor() {  # <pid>
  local pid=$$ parent
  while [ "$pid" -gt 1 ]; do
    [ "$pid" != "$1" ] || return 0
    parent=$(ps -p "$pid" -o ppid= 2>/dev/null) || return 0
    pid=${parent//[[:space:]]/}
    case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  done
  return 1
}

# Without a usable terminal process nothing counts as the task's own.
fm_fp_set_root() {  # <pid> [<identity>]
  local identity
  FM_FP_ROOT=
  case "$1" in ''|*[!0-9]*|0|1) return 1 ;; esac
  identity=$(fm_fp_identity "$1") || return 1
  [ -z "${2:-}" ] || [ "$identity" = "$2" ] || return 1
  fm_fp_has_terminal "$1" || return 1
  ! fm_fp_is_own_ancestor "$1" || return 1
  FM_FP_ROOT="$1 $identity"
}

# "<pid> <identity>" of a process and its live descendants, or nothing once the
# process is gone.
fm_fp_tree() {  # <pid> <identity>
  local table pids pid identity
  fm_fp_same "$1" "$2" || return 0
  table=$(ps -A -o pid=,ppid= 2>/dev/null) || return 0
  pids=$(awk -v root="$1" '
    { parent[$1] = $2 }
    END {
      for (pid in parent) {
        at = pid; steps = 0
        while (at != root && at in parent && at > 1 && steps++ < 1000) at = parent[at]
        if (at == root) print pid
      }
    }' <<< "$table") || return 0
  for pid in $pids; do
    identity=$(fm_fp_identity "$pid") || continue
    printf '%s %s\n' "$pid" "$identity"
  done
}

fm_fp_merge() {  # <list> <list>
  printf '%s\n' "$1" "$2" | sed '/^$/d' | sort -u
}

# Once the terminal is gone, or a signal was sent, the snapshot only ages.
fm_fp_refresh_snapshot() {
  [ -n "$FM_FP_ROOT" ] && [ "$FM_FP_FROZEN" = 0 ] || return 0
  FM_FP_SNAPSHOT=$(fm_fp_merge "$FM_FP_SNAPSHOT" "$(fm_fp_tree "${FM_FP_ROOT%% *}" "${FM_FP_ROOT#* }")")
}

# --- a home's own loop and listeners -----------------------------------------

fm_fp_refresh_left_out() {
  local pid identity
  while read -r pid identity; do
    [ -z "$pid" ] || FM_FP_LEFT_OUT=$(fm_fp_merge "$FM_FP_LEFT_OUT" "$(fm_fp_tree "$pid" "$identity")")
  done <<< "$FM_FP_LEFT_ROOTS"
}

fm_fp_leave_out() {  # <pid> <identity>
  FM_FP_LEFT_ROOTS=$(fm_fp_merge "$FM_FP_LEFT_ROOTS" "$1 $2")
}

# The arguments of a bash script, when the process runs exactly that script.
fm_fp_script_args() {  # <command-line> <script>
  local shell=${1%% *} rest=${1#* }
  [ "${shell##*/}" = bash ] || return 1
  case "$rest" in "$2") return 0 ;; "$2 "*) printf '%s\n' "${rest#"$2 "}" ;; *) return 1 ;; esac
}

# The loop that the home's lock names, and the script right above it.
fm_fp_leave_out_loop() {  # <home>
  local pid identity parent
  pid=$(cat "$1/state/.watch.lock/pid" 2>/dev/null) || return 0
  identity=$(fm_fp_identity "$pid") || return 0
  fm_watcher_lock_matches_pid "$1/state" "$1/bin/fm-watch.sh" "$pid" "$1" || return 0
  parent=$(ps -p "$pid" -o ppid= 2>/dev/null) || return 0
  parent=${parent//[[:space:]]/}
  fm_fp_leave_out "$pid" "$identity"
  identity=$(fm_fp_identity "$parent") || return 0
  ! fm_fp_script_args "$(ps -ww -p "$parent" -o args= 2>/dev/null)" "$1/bin/fm-watch-arm.sh" >/dev/null \
    || fm_fp_leave_out "$parent" "$identity"
}

# Each runner whose claim names this home, and the guard that names exactly
# that runner.
fm_fp_leave_out_listeners() {  # <home>
  local state claim id runner identity pid args table
  state=$(fm_procevent_state_root_resolve "$1/state") || return 0
  table=$(ps -ww -A -o pid=,args= 2>/dev/null | awk 'index($0, " _owner-watchdog ")') || table=
  for claim in "$(fm_procevent_claim_root)"/*.claim; do
    id=${claim##*/}
    id=${id%.claim}
    fm_procevent_claim_load_locked "$id" 2>/dev/null || continue
    fm_procevent_claim_owned_by_state "$state" "$1" || continue
    runner=$FM_PROCEVENT_CLAIM_PID
    identity=$(fm_fp_identity "$runner") || continue
    fm_procevent_pid_state "$runner" "$FM_PROCEVENT_CLAIM_IDENTITY" || continue
    fm_fp_leave_out "$runner" "$identity"
    while read -r pid args; do
      args=$(fm_fp_script_args "$args" "$1/bin/fm-procevent.sh") || continue
      case "$args" in
        "_owner-watchdog $id $runner $FM_PROCEVENT_CLAIM_IDENTITY $state/procevent/.owner-guard-ready."*)
          identity=$(fm_fp_identity "$pid") || continue
          fm_fp_leave_out "$pid" "$identity"
          ;;
      esac
    done <<< "$table"
  done
}

# Adds what the home's records name now; a loop ends and starts again often.
fm_fp_leave_out_home() {  # <home>
  local home
  home=$(cd "$1" 2>/dev/null && pwd -P) || return 0
  fm_fp_leave_out_loop "$home"
  fm_fp_leave_out_listeners "$home"
}

# --- sign 1: the folder ------------------------------------------------------

fm_fp_scan_lsof() {  # <resolved-dir>...
  local out line pid='' path dir
  out=$(lsof -a -d cwd -Fpn 2>/dev/null) || return 1
  while IFS= read -r line; do
    case "$line" in
      p*) pid=${line#p}; case "$pid" in ''|*[!0-9]*) return 1 ;; esac ;;
      fcwd) [ -n "$pid" ] || return 1 ;;
      n*)
        [ -n "$pid" ] || return 1
        path=${line#n}
        for dir in "$@"; do
          case "$path" in "$dir"|"$dir"/*) printf '%s\n' "$pid" ;; esac
        done
        ;;
      '') ;;
      *) return 1 ;;
    esac
  done <<< "$out"
}

fm_fp_scan_proc() {  # <proc-root> <resolved-dir>...
  perl -e '
    my ($proc, @dirs) = @ARGV;
    opendir(my $all, $proc) or exit 1;
    for my $pid (grep { /^[0-9]+$/ } readdir $all) {
      my $cwd = readlink("$proc/$pid/cwd");
      next unless defined $cwd;
      print "$pid\n" if grep { $cwd eq $_ || index($cwd, "$_/") == 0 } @dirs;
    }' "$@" 2>/dev/null
}

# Sets FM_FP_FOUND to the pids in the folders, never the caller's own.
fm_fp_scan() {  # <dir>...
  local proc_root=${FM_PROC_ROOT_OVERRIDE:-/proc} dir looked=0 from_lsof='' from_proc=''
  local -a dirs=()
  FM_FP_FOUND=
  FM_FP_FAILED_DIR=
  for dir in "$@"; do
    [ -n "$dir" ] && [ -d "$dir" ] || continue
    FM_FP_FAILED_DIR=$dir
    dirs+=("$(cd "$dir" 2>/dev/null && pwd -P)") || return 1
  done
  [ "${#dirs[@]}" -gt 0 ] || return 0
  if command -v lsof >/dev/null 2>&1; then
    from_lsof=$(fm_fp_scan_lsof "${dirs[@]}") || return 1
    looked=1
  fi
  if [ -r "$proc_root/self/stat" ]; then
    from_proc=$(fm_fp_scan_proc "$proc_root" "${dirs[@]}") || return 1
    looked=1
  fi
  [ "$looked" = 1 ] || return 1
  FM_FP_FOUND=$(printf '%s\n' "$from_lsof" "$from_proc" \
    | awk -v self="$$" '$1 != "" && $1 != self' | sort -un)
}

# --- signs 3 and 4 -----------------------------------------------------------

# On Linux both lists hold socket numbers, and a process is matched by its own
# descriptors. The process names that ss can print are never read: a name may
# hold a line break and split its row.

# The client end of every connection to an X11 or Wayland socket. The path may
# hold spaces and line breaks, so the row is matched from its end: path, number,
# the peer's address (always *) and the peer's number. Without the kernel's socket
# interface ss gives every connection the peer 0, which fails the look.
fm_fp_display_sockets() {
  local table
  table=$(ss -xH 2>/dev/null) || return 1
  awk '
    /^u_(str|seq) +ESTAB / { connected = 1 }
    / \* +[1-9][0-9]* *$/ { peers = 1 }
    /(\.X11-unix\/X|\/(wayland|gamescope)-)[0-9]+ +[0-9]+ +\* +[1-9][0-9]* *$/ { print $NF }
    END { exit connected && !peers }' <<< "$table"
}

fm_fp_listen_sockets() {
  local table
  table=$(ss -ltneH 2>/dev/null) || return 1
  awk '{ for (i = 6; i <= NF; i++) if ($i ~ /^ino:[0-9]+$/) print substr($i, 5) }' <<< "$table"
}

# Pids. lsof exits 1 both for "no listener" and for an error; only the latter talks.
fm_fp_listen_pids() {
  local out
  out=$(lsof -w -nP -iTCP -sTCP:LISTEN -Fp 2>&1) || [ -z "$out" ] || return 1
  sed -n 's/^p\([0-9][0-9]*\)$/\1/p' <<< "$out"
}

# One look at the machine for a whole judgement; the lists stay unset on failure.
fm_fp_read_connections() {
  FM_FP_OS=$(uname -s)
  FM_FP_CONNECTIONS_READ=0
  FM_FP_DISPLAYS=
  FM_FP_LISTENERS=
  if [ "$FM_FP_OS" = Linux ]; then
    FM_FP_DISPLAYS=$(fm_fp_display_sockets) || return 0
    FM_FP_LISTENERS=$(fm_fp_listen_sockets) || return 0
  else
    FM_FP_LISTENERS=$(fm_fp_listen_pids) || return 0
  fi
  FM_FP_CONNECTIONS_READ=1
}

# The socket numbers a process holds. A descriptor that is closed meanwhile is
# left out; one that may not be read fails the look. ss lists only the sockets of
# its own network namespace, so a process in another one fails the look too.
fm_fp_sockets() {  # <pid>
  perl -e '
    my ($own, $its) = map { readlink "/proc/$_/ns/net" } "self", $ARGV[0];
    exit 1 unless defined $own && defined $its && $own eq $its;
    my $dir = "/proc/$ARGV[0]/fd";
    opendir(my $all, $dir) or exit 1;
    for my $fd (grep { /^[0-9]+$/ } readdir $all) {
      my $target = readlink("$dir/$fd");
      if (!defined $target) { next if $!{ENOENT}; exit 1; }
      print "$1\n" if $target =~ /\Asocket:\[([0-9]+)\]\z/;
    }' "$1" 2>/dev/null
}

fm_fp_holds_one_of() {  # <socket-list> <pid>; 0 yes, 1 no, 2 unreadable
  local sockets socket
  sockets=$(fm_fp_sockets "$2") || return 2
  for socket in $sockets; do
    ! fm_fp_list_has "$1" "$socket" || return 0
  done
  return 1
}

fm_fp_on_display() {  # <pid>; 0 yes, 1 no, 2 unreadable
  local program
  [ "$FM_FP_CONNECTIONS_READ" = 1 ] || return 2
  if [ "$FM_FP_OS" = Linux ]; then
    fm_fp_holds_one_of "$FM_FP_DISPLAYS" "$1"
    return
  fi
  program=$(ps -p "$1" -o comm= 2>/dev/null) || return 2
  case "$program" in *.app/*) return 0 ;; esac
  return 1
}

fm_fp_listens() {  # <pid>; 0 yes, 1 no, 2 unreadable
  [ "$FM_FP_CONNECTIONS_READ" = 1 ] || return 2
  if [ "$FM_FP_OS" = Linux ]; then
    fm_fp_holds_one_of "$FM_FP_LISTENERS" "$1"
  else
    fm_fp_list_has "$FM_FP_LISTENERS" "$1"
  fi
}

fm_fp_is_detached_server() {  # <pid>; 0 yes, 1 no, 2 unreadable
  local terminal=0 stat
  fm_fp_listens "$1" || return
  fm_fp_has_terminal "$1" || terminal=$?
  case "$terminal" in 0) return 1 ;; 2) return 2 ;; esac
  stat=$(ps -p "$1" -o stat= 2>/dev/null) || return 2
  case "$stat" in '') return 2 ;; *s*) return 0 ;; esac
  return 1
}

# --- the judgement -----------------------------------------------------------

# Prints why the process may not be stopped, or nothing when it may.
fm_fp_objection() {  # <pid> <identity>
  local sign=0 left_out=0
  ! fm_fp_list_has "$FM_FP_LEFT_OUT" "$1 $2" || left_out=1
  if [ "$FM_FP_POLICY$left_out" = terminal0 ] && ! fm_fp_list_has "$FM_FP_SNAPSHOT" "$1 $2"; then
    printf "not shown to come from this task's terminal\n"
    return 0
  fi
  fm_fp_on_display "$1" || sign=$?
  case "$sign" in
    0) printf 'connected to a display\n'; return 0 ;;
    2) printf 'its connections cannot be read\n'; return 0 ;;
  esac
  [ "$FM_FP_POLICY$left_out" != folder0 ] || return 0
  sign=0
  fm_fp_is_detached_server "$1" || sign=$?
  case "$sign" in
    0) printf 'a server that was detached on purpose\n' ;;
    2) printf 'its connections cannot be read\n' ;;
  esac
}

fm_fp_exists() {  # <pid>
  [ -e "${FM_PROC_ROOT_OVERRIDE:-/proc}/$1" ] || ps -p "$1" -o pid= >/dev/null 2>&1
}

# FM_FP_OWN gets "<pid> <identity>" lines, FM_FP_FOREIGN "<pid> <objection>". A
# program of the home itself that shows no sign against it is in neither.
fm_fp_judge() {  # <dir>...
  local pid identity objection
  FM_FP_OWN=
  FM_FP_FOREIGN=
  fm_fp_scan "$@" || return 2
  # After the scan, so a child born in between is in the snapshot, and also for
  # an empty folder: a descendant may enter it later.
  fm_fp_refresh_snapshot
  fm_fp_refresh_left_out
  [ -n "$FM_FP_FOUND" ] || return 0
  fm_fp_read_connections
  for pid in $FM_FP_FOUND; do
    if identity=$(fm_fp_identity "$pid"); then
      objection=$(fm_fp_objection "$pid" "$identity")
    else
      objection='its start time cannot be read'
    fi
    if [ -z "$objection" ]; then
      fm_fp_list_has "$FM_FP_LEFT_OUT" "$pid $identity" \
        || FM_FP_OWN="$FM_FP_OWN$pid $identity"$'\n'
    elif fm_fp_exists "$pid"; then
      FM_FP_FOREIGN="$FM_FP_FOREIGN$pid $objection"$'\n'
    fi
  done
  [ -z "$FM_FP_FOREIGN" ]
}

# --- the empty folder --------------------------------------------------------

# A program that is just ending gets about two seconds.
fm_fp_wait_empty() {  # <dir>...
  local look=0
  while :; do
    fm_fp_scan "$@" || return 2
    [ -n "$FM_FP_FOUND" ] || return 0
    look=$((look + 1))
    [ "$look" -lt 8 ] || return 1
    sleep 0.25
  done
}

# --- the message -------------------------------------------------------------

# Names and folders are chosen by others: one line, printable ASCII, bounded.
fm_fp_clean() {  # <max-length> <text>
  local text
  text=$(printf '%s' "$2" | LC_ALL=C tr -c '\040-\176' '?')
  printf '%s' "${text:0:$1}"
}

fm_fp_name() {  # <pid>
  local name
  name=$(ps -p "$1" -o comm= 2>/dev/null) || name=
  name=${name##*/}
  fm_fp_clean 40 "${name:-unknown program}"
}

fm_fp_folder() {  # <pid>
  local proc_root=${FM_PROC_ROOT_OVERRIDE:-/proc} folder
  folder=$(readlink "$proc_root/$1/cwd" 2>/dev/null) \
    || folder=$(lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p') || folder=
  fm_fp_clean 200 "${folder:-unknown}"
}

fm_fp_task_mark() {  # <pid>
  local environ="${FM_PROC_ROOT_OVERRIDE:-/proc}/$1/environ" names
  if ! names=$(tr '\n\0' ' \n' 2>/dev/null < "$environ"); then
    printf 'cannot be read'
  elif fm_fp_list_has "$names" "FM_TASK_ID=$FM_FP_TASK"; then
    printf "this task's"
  elif grep -q '^FM_TASK_ID=' <<< "$names"; then
    printf "another task's"
  else
    printf 'none'
  fi
}

fm_fp_display_word() {  # <pid>
  local sign=0
  fm_fp_on_display "$1" || sign=$?
  case "$sign" in 0) printf connected ;; 1) printf 'not connected' ;; *) printf 'cannot be read' ;; esac
}

fm_fp_describe() {  # <pid> <objection>
  local start
  start=$(LC_ALL=C ps -p "$1" -o lstart= 2>/dev/null) || start=
  [ -z "$start" ] || start=$(date -d "$start" '+%F %T' 2>/dev/null) || start=$(fm_fp_clean 40 "$start")
  printf '  - %s, process %s, started %s (task started %s), folder %s, FM_TASK_ID %s, display %s: %s\n' \
    "$(fm_fp_name "$1")" "$1" "${start:-unknown}" "$FM_FP_TASK_START" "$(fm_fp_folder "$1")" \
    "$(fm_fp_task_mark "$1")" "$(fm_fp_display_word "$1")" "$2"
}

fm_fp_refuse() {  # <first|late> <judge-status> <dir>...
  local moment=$1 status=$2 pid objection
  shift 2
  if [ "$moment" = first ]; then
    echo "REFUSED: $FM_FP_TASK is not cleaned up; nothing was stopped or changed." >&2
  else
    echo "REFUSED: the cleanup of $FM_FP_TASK ends here and keeps the folder. Programs it stopped before: ${FM_FP_STOPPED:-none}." >&2
  fi
  if [ "$status" = 2 ]; then
    echo "It cannot determine which programs run in $(fm_fp_clean 200 "${FM_FP_FAILED_DIR:-$1}")." >&2
    return 0
  fi
  echo "These programs run in the task's folder, and it is not shown that they may be stopped:" >&2
  while read -r pid objection; do
    [ -z "$pid" ] || fm_fp_describe "$pid" "$objection" >&2
  done <<< "$FM_FP_FOREIGN"
  echo "FM_TASK_ID alone proves nothing: a browser that the worker opened carries it too." >&2
  echo "Leave these programs running. If the worker still runs, ask it to end what it started; otherwise ask the user. Then run the cleanup again." >&2
}

fm_fp_require_empty() {  # <dir>...
  local status=0
  fm_fp_wait_empty "$@" || status=$?
  [ "$status" = 0 ] || fm_fp_refuse_rest "$status" "$@"
}

fm_fp_refuse_rest() {  # <judge-status> <dir>...; always fails
  local status=$1 pid
  shift
  FM_FP_FOREIGN=
  for pid in $FM_FP_FOUND; do
    FM_FP_FOREIGN="$FM_FP_FOREIGN$pid still in the folder"$'\n'
  done
  [ "$status" = 2 ] || fm_fp_read_connections
  fm_fp_refuse late "$status" "$@"
  return 1
}

# --- returning a slot outside the cleanup ---------------------------------------

# For a slot whose start failed. A program there keeps the slot leased. What
# treehouse says about a failed return is shown.
fm_fp_return_slot() {  # <task-id> <from-dir> <slot>
  local out
  fm_fp_begin "$1" '' folder
  fm_fp_require_empty "$3" || return 1
  out=$( (cd "$2" && treehouse return --force "$3") 2>&1 ) && return 0
  printf '%s\n' "$out" >&2
  return 1
}

# The return for use by hand, in every message that names it.
fm_fp_return_by_hand() {  # <from-dir> <slot>
  printf "'treehouse return --force %s' from %s (it stops every program that runs in that folder, whoever started it: look first)" "$2" "$1"
}

# --- the recorded terminal process -------------------------------------------
# For terminals that cannot name their shell. The launch line fm-spawn writes
# records it (bin/fm-terminal-process.sh) before the worker starts. Start times
# count from the boot, so the record names the boot too.

fm_fp_boot_id() {
  cat /proc/sys/kernel/random/boot_id 2>/dev/null || sysctl -n kern.bootsessionuuid 2>/dev/null
}

fm_fp_record_path() {  # <state> <task-id>
  printf '%s/%s.terminal-process\n' "$1" "$2"
}

fm_fp_record_write() {  # <state> <task-id> <pid>
  local path identity boot
  path=$(fm_fp_record_path "$1" "$2")
  identity=$(fm_fp_identity "$3") && boot=$(fm_fp_boot_id) && [ -n "$boot" ] || return 1
  (umask 077; printf '%s\n%s\n%s\n' "$3" "$identity" "$boot" > "$path.tmp") \
    && mv -f -- "$path.tmp" "$path"
}

fm_fp_set_recorded_root() {  # <state> <task-id>
  local path pid identity boot
  path=$(fm_fp_record_path "$1" "$2")
  [ -f "$path" ] && [ ! -L "$path" ] || return 1
  { IFS= read -r pid && IFS= read -r identity && IFS= read -r boot; } < "$path" || return 1
  [ -n "$identity" ] && [ -n "$boot" ] && [ "$boot" = "$(fm_fp_boot_id)" ] || return 1
  fm_fp_set_root "$pid" "$identity"
}

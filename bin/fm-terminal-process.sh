#!/usr/bin/env bash
# fm-terminal-process.sh - record the shell that runs a task's launch line.
#
# Usage: fm-terminal-process.sh <state-dir> <task-id>
#
# bin/fm-spawn.sh puts this call at the start of the launch line for a terminal
# backend that cannot name its shell's process. The caller's parent is that
# shell. bin/fm-folder-programs-lib.sh owns the record and what a cleanup
# concludes from it; without a record the cleanup stops nothing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-folder-programs-lib.sh
. "$SCRIPT_DIR/fm-folder-programs-lib.sh"

[ "$#" -eq 2 ] || { echo "usage: fm-terminal-process.sh <state-dir> <task-id>" >&2; exit 2; }
fm_fp_record_write "$1" "$2" "$PPID" || {
  echo "warning: could not record the terminal process of $2; its cleanup will refuse while a program runs in its folder" >&2
  exit 1
}

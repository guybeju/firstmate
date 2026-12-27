#!/usr/bin/env bash
# fm-lavish.sh - run lavish-axi from the user's home folder.
#
# Usage: fm-lavish.sh <lavish-axi argument>...
#
# lavish-axi starts the shared page server, and with it the user's browser when
# none runs. Both keep the folder they were started from for as long as they
# live, so a call from a worktree leaves the browser there and the worktree
# cannot be cleaned up while it is open (bin/fm-folder-programs-lib.sh). Of
# lavish-axi's commands only open, poll, reply and end start the server when
# none runs, and server is the server itself; every call goes through here.
#
# A relative path of an existing file is made absolute first; the text after
# --agent-reply is left as it is.
set -euo pipefail

args=()
previous=
for arg in "$@"; do
  if [ "$previous" != --agent-reply ] && [ "${arg#/}" = "$arg" ] && [ -f "$arg" ]; then
    arg="$PWD/$arg"
  fi
  args+=("$arg")
  previous=$arg
done

cd -- "${HOME:?fm-lavish: HOME is not set, so there is no neutral folder to start from}" || {
  echo "error: cannot enter $HOME; refusing to start lavish-axi from $PWD" >&2
  exit 1
}
exec lavish-axi ${args[@]+"${args[@]}"}

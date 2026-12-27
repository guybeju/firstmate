#!/usr/bin/env python3
"""A program for tests of bin/fm-folder-programs-lib.sh. It sends no signal.

Usage: folder-program-standin.py <keep-file> [options]

It writes its pid to <keep-file>.<name>.pid once ready, and ends by itself when
<keep-file> is gone or after two minutes.

  --name NAME          part of the pid file's name (default: main)
  --own-session        lead a session of its own, without a terminal
  --orphan             run as a child whose parent has ended
  --listen             listen on TCP, on this machine only
  --display SOCKET     hold a connection to a display-like socket it opens
  --display-when FILE  open that connection only once FILE exists
  --ignore-term        ignore TERM
  --successor NAME     on TERM, start a stand-in NAME in the same folder and end
  --terminal COMMAND   run COMMAND (sh -c) as the shell of a new terminal
"""
import argparse
import os
import pty
import signal
import socket
import subprocess
import sys
import time


def options():
    parser = argparse.ArgumentParser()
    parser.add_argument("keep")
    parser.add_argument("--name", default="main")
    parser.add_argument("--own-session", action="store_true")
    parser.add_argument("--orphan", action="store_true")
    parser.add_argument("--listen", action="store_true")
    parser.add_argument("--display")
    parser.add_argument("--display-when")
    parser.add_argument("--ignore-term", action="store_true")
    parser.add_argument("--successor")
    parser.add_argument("--terminal")
    return parser.parse_args()


def leave_parent():
    parent = os.getpid()
    if os.fork():
        os._exit(0)
    while os.getppid() == parent:
        time.sleep(0.01)


def connect(path):
    """A listening socket at path and both ends of an accepted connection to it."""
    server = socket.socket(socket.AF_UNIX)
    server.bind(path)
    server.listen(1)
    client = socket.socket(socket.AF_UNIX)
    client.connect(path)
    return server, client, server.accept()[0]


def ready(opts):
    target = f"{opts.keep}.{opts.name}.pid"
    with open(target + ".tmp", "w", encoding="ascii") as out:
        out.write(f"{os.getpid()}\n")
    os.rename(target + ".tmp", target)


def leave_successor(opts):
    command = [sys.executable, __file__, opts.keep, "--name", opts.successor]
    subprocess.Popen(command, start_new_session=True)
    sys.exit(0)


def run_terminal(opts, deadline):
    pid, master = pty.fork()
    if pid == 0:
        os.execvp("sh", ["sh", "-c", opts.terminal])
    ready(opts)
    os.set_blocking(master, False)
    while os.path.exists(opts.keep) and time.time() < deadline:
        try:
            os.read(master, 4096)
        except BlockingIOError:
            pass
        except OSError:
            break
        if os.waitpid(pid, os.WNOHANG)[0]:
            break
        time.sleep(0.05)


def main():
    opts = options()
    deadline = time.time() + 120
    if opts.terminal:
        run_terminal(opts, deadline)
        return
    if opts.orphan:
        leave_parent()
    if opts.own_session:
        if os.getpid() == os.getpgrp() and os.fork():
            os._exit(0)
        os.setsid()
    if opts.ignore_term:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
    if opts.successor:
        signal.signal(signal.SIGTERM, lambda *_: leave_successor(opts))
    held = []
    if opts.listen:
        server = socket.socket(socket.AF_INET)
        server.bind(("127.0.0.1", 0))
        server.listen(1)
        held.append(server)
    if opts.display and not opts.display_when:
        held.extend(connect(opts.display))
    waiting = opts.display_when is not None
    ready(opts)
    while os.path.exists(opts.keep) and time.time() < deadline:
        if waiting and os.path.exists(opts.display_when):
            held.extend(connect(opts.display))
            waiting = False
        time.sleep(0.05)


if __name__ == "__main__":
    sys.exit(main())

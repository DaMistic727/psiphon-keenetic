#!/usr/bin/env python3
"""Run a command with piped stdin (a script, like curl | sh) and a real
controlling pty so that the command's /dev/tty reads come from a terminal.

Usage:
  tty_drive.py --answers FILE --stdin-file FILE --tty-out FILE
               --stdout FILE --stderr FILE [--timeout SEC] -- CMD [ARGS...]

Answers are preloaded into the pty input queue (ECHO is disabled so prompts and
answers do not interleave). Each line of FILE is sent as one terminal line; a
line consisting of @EOF@ sends the terminal VEOF character (Ctrl-D) instead.
Exit status is the child's status (124 on timeout).
"""
import argparse
import errno
import fcntl
import os
import pty
import select
import subprocess
import sys
import termios
import time


def load_answers(path):
    data = b""
    with open(path, "rb") as fh:
        for raw in fh:
            line = raw.rstrip(b"\r\n")
            if line == b"@EOF@":
                data += b"\x04"
            else:
                data += line + b"\n"
    return data


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--answers", required=True)
    parser.add_argument("--stdin-file", required=True)
    parser.add_argument("--tty-out", required=True)
    parser.add_argument("--stdout", required=True)
    parser.add_argument("--stderr", required=True)
    parser.add_argument("--timeout", type=float, default=60.0)
    parser.add_argument("cmd", nargs=argparse.REMAINDER)
    args = parser.parse_args()

    cmd = args.cmd
    if cmd and cmd[0] == "--":
        cmd = cmd[1:]
    if not cmd:
        parser.error("missing command after --")

    with open(args.stdin_file, "rb") as fh:
        stdin_data = fh.read()
    answers = load_answers(args.answers)

    master, slave = pty.openpty()
    attrs = termios.tcgetattr(slave)
    attrs[3] &= ~termios.ECHO
    termios.tcsetattr(slave, termios.TCSANOW, attrs)

    stdout_f = open(args.stdout, "wb")
    stderr_f = open(args.stderr, "wb")
    slave_fd = slave

    def preexec():
        os.setsid()
        fcntl.ioctl(slave_fd, termios.TIOCSCTTY, 0)

    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE,
        stdout=stdout_f,
        stderr=stderr_f,
        pass_fds=(slave_fd,),
        preexec_fn=preexec,
        close_fds=True,
    )
    os.close(slave)

    try:
        if proc.stdin is not None:
            proc.stdin.write(stdin_data)
            proc.stdin.close()
    except BrokenPipeError:
        pass

    if answers:
        os.write(master, answers)

    tty_data = b""
    deadline = time.monotonic() + args.timeout
    timed_out = False
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            timed_out = True
            proc.kill()
            break
        ready, _, _ = select.select([master], [], [], min(0.1, remaining))
        if ready:
            try:
                chunk = os.read(master, 4096)
            except OSError as exc:
                if exc.errno == errno.EIO:
                    break
                raise
            if not chunk:
                break
            tty_data += chunk
        elif proc.poll() is not None:
            # Child exited; drain anything still queued on the pty.
            while True:
                more, _, _ = select.select([master], [], [], 0.05)
                if not more:
                    break
                try:
                    chunk = os.read(master, 4096)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        chunk = b""
                    else:
                        raise
                if not chunk:
                    break
                tty_data += chunk
            break

    try:
        proc.wait(timeout=2 if timed_out else max(1.0, deadline - time.monotonic()))
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()
        timed_out = True

    os.close(master)
    stdout_f.close()
    stderr_f.close()
    with open(args.tty_out, "wb") as fh:
        fh.write(tty_data)

    if timed_out:
        sys.stderr.write("tty_drive: command timed out\n")
        return 124
    return proc.returncode


if __name__ == "__main__":
    sys.exit(main())

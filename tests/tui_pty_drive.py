#!/usr/bin/env python3
"""PTY driver for psiphon TUI tests.

Runs a command with stdin/stdout/stderr attached to one controlling pty so the
TUI sees a real interactive terminal, sends scripted input/signals, waits for
output patterns and records the raw terminal output.

Script actions (one per line, '#' comments):
  wait SUBSTRING [TIMEOUT_SEC]
  send TEXT           (backslash escapes: \\n, \\r, \\t, \\e, \\xHH)
  sendline TEXT       (TEXT + newline)
  eof                 (send terminal EOF / Ctrl-D)
  ctrl-c              (send 0x03 through the tty line discipline)
  signal NAME         (send SIGNAME to the child process group)
  sleep SECONDS
  expect-exit         (stop when child exits)
"""
import argparse
import errno
import fcntl
import os
import pty
import select
import signal
import struct
import subprocess
import sys
import termios
import time


def unescape(text):
    out = bytearray()
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == "\\" and i + 1 < len(text):
            nxt = text[i + 1]
            if nxt == "n":
                out.append(10)
                i += 2
                continue
            if nxt == "r":
                out.append(13)
                i += 2
                continue
            if nxt == "t":
                out.append(9)
                i += 2
                continue
            if nxt == "e":
                out.append(27)
                i += 2
                continue
            if nxt == "x" and i + 3 < len(text):
                try:
                    out.append(int(text[i + 2 : i + 4], 16))
                    i += 4
                    continue
                except ValueError:
                    pass
        out.extend(ch.encode("utf-8"))
        i += 1
    return bytes(out)


def load_script(path):
    actions = []
    with open(path, "r", encoding="utf-8") as fh:
        for raw in fh:
            line = raw.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            parts = line.split(" ", 1)
            name = parts[0]
            arg = parts[1] if len(parts) > 1 else ""
            actions.append((name, arg))
    return actions


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cols", type=int, default=80)
    parser.add_argument("--rows", type=int, default=24)
    parser.add_argument("--script", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--timeout", type=float, default=30.0)
    parser.add_argument("cmd", nargs=argparse.REMAINDER)
    args = parser.parse_args()

    cmd = args.cmd
    if cmd and cmd[0] == "--":
        cmd = cmd[1:]
    if not cmd:
        parser.error("missing command after --")

    actions = load_script(args.script)
    master, slave = pty.openpty()
    attrs = termios.tcgetattr(slave)
    attrs[3] &= ~termios.ECHO  # keep ISIG/ICANON for realistic Ctrl+C/EOF
    termios.tcsetattr(slave, termios.TCSANOW, attrs)
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", args.rows, args.cols, 0, 0))

    slave_fd = slave

    def preexec():
        os.setsid()
        fcntl.ioctl(slave_fd, termios.TIOCSCTTY, 0)

    proc = subprocess.Popen(
        cmd,
        stdin=slave,
        stdout=slave,
        stderr=slave,
        pass_fds=(slave_fd,),
        preexec_fn=preexec,
        close_fds=True,
    )
    os.close(slave)
    os.set_blocking(master, False)

    output = bytearray()
    deadline = time.monotonic() + args.timeout

    def drain(wait=0.0):
        nonlocal output
        end = time.monotonic() + wait
        while True:
            now = time.monotonic()
            remaining = max(0.0, end - now)
            if remaining == 0.0 and wait > 0:
                break
            ready, _, _ = select.select([master], [], [], min(0.05, remaining if wait > 0 else 0.0))
            if not ready:
                if wait <= 0 or time.monotonic() >= end:
                    break
                continue
            try:
                chunk = os.read(master, 4096)
            except BlockingIOError:
                continue
            except OSError as exc:
                if exc.errno == errno.EIO:
                    return False
                raise
            if not chunk:
                return False
            output.extend(chunk)
        return True

    def wait_for(needle, timeout):
        end = time.monotonic() + timeout
        needle_b = needle.encode("utf-8")
        while time.monotonic() < end:
            if needle_b in output:
                return True
            keep = drain(min(0.05, max(0.01, end - time.monotonic())))
            if not keep and proc.poll() is not None:
                break
        return needle_b in output

    def write_master(data):
        try:
            os.write(master, data)
        except OSError:
            pass

    try:
        for name, arg in actions:
            if time.monotonic() > deadline:
                break
            if name == "wait":
                parts = arg.rsplit(" ", 1)
                needle = parts[0]
                to = float(parts[1]) if len(parts) == 2 and parts[1].replace(".", "", 1).isdigit() else 5.0
                wait_for(needle, to)
            elif name == "send":
                write_master(unescape(arg))
                drain(0.05)
            elif name == "sendline":
                write_master(unescape(arg) + b"\n")
                drain(0.05)
            elif name == "eof":
                write_master(b"\x04")
                drain(0.05)
            elif name == "ctrl-c":
                write_master(b"\x03")
                drain(0.1)
            elif name == "signal":
                sig = getattr(signal, "SIG" + arg.upper(), None)
                if sig is not None:
                    try:
                        os.killpg(proc.pid, sig)
                    except OSError:
                        try:
                            proc.send_signal(sig)
                        except OSError:
                            pass
                drain(0.1)
            elif name == "sleep":
                try:
                    drain(float(arg))
                except ValueError:
                    pass
            elif name == "expect-exit":
                break
        # Wait for the child to finish while draining output.
        while proc.poll() is None and time.monotonic() < deadline:
            if not drain(0.05):
                break
        if proc.poll() is None:
            try:
                drain(min(1.0, max(0.0, deadline - time.monotonic())))
            except Exception:
                pass
        if proc.poll() is None:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except OSError:
                proc.terminate()
            wait_end = time.monotonic() + 2.0
            while proc.poll() is None and time.monotonic() < wait_end:
                drain(0.05)
            if proc.poll() is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except OSError:
                    proc.kill()
                while proc.poll() is None:
                    drain(0.05)
            timed_out = True
        else:
            timed_out = False
        # Final non-blocking drain.
        try:
            drain(0.1)
        except Exception:
            pass
    finally:
        try:
            os.close(master)
        except OSError:
            pass

    with open(args.out, "wb") as fh:
        fh.write(output)

    if timed_out:
        sys.stderr.write("tui_pty_drive: command timed out\n")
        return 124
    rc = proc.returncode
    if rc is None:
        return 124
    if rc < 0:
        return 128 + (-rc)
    return rc


if __name__ == "__main__":
    sys.exit(main())

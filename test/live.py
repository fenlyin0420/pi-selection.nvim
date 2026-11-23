#!/usr/bin/env python3
"""Run Neovim in a pty and check that real keystrokes update the state file.

Headless Neovim does not deliver CursorMoved, so this drives a terminal UI and waits on the
state file instead. Usage: python3 test/live.py
"""

import contextlib
import json
import os
import pty
import select
import tempfile
import time

PLUGIN = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FILE = os.path.join(PLUGIN, "test", "fixture", "src", "main.py")
# Same lookup libuv uses for os.tmpdir(), so the path matches the plugin's default.
STATE = os.path.join(tempfile.gettempdir(), "active-context-mcp", "active-context.json")


def main():
    with contextlib.suppress(FileNotFoundError):
        os.unlink(STATE)

    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe(  # noqa: S603 - fixed argv, no shell involved
            "nvim",
            [
                "nvim",
                "--clean",
                "--cmd",
                f"set rtp+={PLUGIN}",
                "-c",
                "lua require('pi-selection').setup()",
                "-c",
                "lua vim.o.shortmess = vim.o.shortmess .. 'I'",  # no hit-enter prompt
                FILE,
            ],
            dict(os.environ, TERM="xterm-256color"),
        )

    def drain(limit):
        deadline = time.time() + limit
        while time.time() < deadline:
            readable, _, _ = select.select([fd], [], [], 0.05)
            if readable:
                try:
                    os.read(fd, 65536)
                except OSError:
                    return

    def wait_state(predicate, limit=3.0):
        deadline = time.time() + limit
        while time.time() < deadline:
            try:
                with open(STATE) as handle:
                    state = json.load(handle)
            except (OSError, ValueError):
                state = None
            if state and predicate(state):
                return state
            drain(0.1)
        return None

    def keys(sequence):
        os.write(fd, sequence)
        drain(0.3)

    failures = []

    def check(label, state, expected_selection=None, expected_cursor=None, expected_text=None):
        before = len(failures)
        if state is None:
            failures.append(f"{label}: state file not updated")
        else:
            if expected_selection and state["selection"] != expected_selection:
                failures.append(f"{label}: selection {state['selection']} != {expected_selection}")
            if expected_cursor and state["cursor"] != expected_cursor:
                failures.append(f"{label}: cursor {state['cursor']} != {expected_cursor}")
            if expected_text is not None and state["activeLineText"] != expected_text:
                failures.append(
                    f"{label}: activeLineText {state['activeLineText']!r} != {expected_text!r}"
                )
        if len(failures) == before:
            print(f"ok   {label}")

    check(
        "cursor line",
        wait_state(lambda state: state.get("file") == FILE and state["activeLineText"] == "import os"),
        expected_cursor={"line": 1, "character": 1},
        expected_selection={
            "startLine": 1,
            "startCharacter": 1,
            "endLine": 1,
            "endCharacter": 1,
        },
        expected_text="import os",
    )

    keys(b"4G")
    keys(b"Vjj")
    keys(b"\x1b")
    check(
        "linewise selection survives Esc",
        wait_state(lambda state: state["selection"]["endLine"] > state["selection"]["startLine"]),
        expected_selection={
            "startLine": 4,
            "startCharacter": 1,
            "endLine": 7,
            "endCharacter": 1,
        },
        expected_cursor={"line": 6, "character": 1},
        expected_text="        return handle.read()",
    )

    keys(b"G")
    check(
        "cursor moving away drops the selection",
        wait_state(lambda state: state["cursor"]["line"] >= 13),
        expected_cursor={"line": 14, "character": 1},
        expected_selection={
            "startLine": 14,
            "startCharacter": 1,
            "endLine": 14,
            "endCharacter": 1,
        },
        expected_text="    main()",
    )

    keys(b":qa!\r")
    drain(0.5)
    try:
        os.waitpid(pid, 0)
    except ChildProcessError:
        pass
    if os.path.exists(STATE):
        failures.append("state file survived VimLeavePre")
    else:
        print("ok   state file removed on quit")

    for failure in failures:
        print(f"FAIL {failure}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())

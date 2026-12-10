"""One owned Ghostty surface, without modifying HAI configuration or a live TUI."""

import ctypes
import errno
import fcntl
import os
from pathlib import Path
import pwd
import shlex
import struct
import subprocess
import sys
import time


class LaunchError(Exception):
    pass


def run(argv):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=20)
    except subprocess.TimeoutExpired as error:
        raise LaunchError(f"Timed out waiting for {argv[0]}; no automatic retry.") from error


def automation(script, operation, *args):
    result = run(["/usr/bin/osascript", str(script), operation, "HAI Proxy", *args])
    if result.returncode:
        detail = result.stderr.strip()
        if "-1743" in detail or "not authorized" in detail.lower():
            raise LaunchError(
                "Allow the launcher to control Ghostty in System Settings > Privacy & Security > "
                "Automation, then run hai-proxy-ghostty manually. " + detail
            )
        raise LaunchError("Ghostty automation failed (requires Ghostty 1.4+, macos-applescript enabled, "
                          "and Automation permission): " + detail)
    return result.stdout.rstrip("\n")


def snapshot(script):
    text = automation(script, "snapshot")
    lines = text.splitlines()
    try:
        int(lines[0].split(":", 1)[0])
        return lines[0], [tuple(line.split("\t")) for line in lines[1:]]
    except (ValueError, IndexError) as error:
        raise LaunchError("Ghostty returned an invalid terminal snapshot.") from error

def settle(script):
    # Ghostty's saved windows restore asynchronously; bound settling rather than retrying launches.
    previous = None
    stable_since = time.monotonic()
    deadline = stable_since + 10
    while time.monotonic() < deadline:
        current = snapshot(script)
        now = time.monotonic()
        if current != previous:
            previous, stable_since = current, now
        if current[1] or now - stable_since >= 2:
            return current[1]
        time.sleep(0.25)
    raise LaunchError("Ghostty windows are still restoring; run hai-proxy-ghostty again when settled.")


def decode_process_arguments(data):
    def terminator(offset):
        while data[offset] != 0:
            offset += 1
        return offset

    try:
        argc = struct.unpack_from("=i", data)[0]
        if argc < 0:
            raise ValueError("Negative argc")
        offset = terminator(4) + 1  # Skip the executable path and its padding.
        while argc and data[offset] == 0:
            offset += 1
        argv = []
        for _ in range(argc):
            end = terminator(offset)
            argv.append(os.fsdecode(bytes(data[offset:end])))
            offset = end + 1
        return argv
    except (IndexError, ValueError, struct.error) as error:
        raise LaunchError("Invalid OS process argument data; refusing to guess process identity.") from error


def process_arguments(pid):
    # KERN_PROCARGS2 preserves argv boundaries; never decode its trailing environment.
    libc = ctypes.CDLL(None, use_errno=True)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    size = ctypes.c_size_t()
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
        error = ctypes.get_errno()
        if error == errno.ESRCH:
            return []
        raise LaunchError(f"Cannot inspect process {pid}: {os.strerror(error)}; refusing to guess identity.")
    data = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, data, ctypes.byref(size), None, 0) != 0:
        error = ctypes.get_errno()
        if error == errno.ESRCH:
            return []
        raise LaunchError(f"Cannot inspect process {pid}: {os.strerror(error)}; refusing to guess identity.")
    return decode_process_arguments(memoryview(data).cast("B")[:size.value])


def processes():
    result = run(["/bin/ps", "-axo", "pid=,ppid=,tty=,command="])
    if result.returncode:
        raise LaunchError("Cannot inspect running processes: " + result.stderr.strip())
    rows = {}
    for line in result.stdout.splitlines():
        fields = line.strip().split(None, 3)
        if len(fields) == 4:
            pid = int(fields[0])
            # Only candidates need the kernel argv read; the remaining rows track ancestry.
            hint = fields[3]
            argv = process_arguments(pid) if all(word in hint for word in ("hai", "proxy", "start")) else []
            rows[pid] = (int(fields[1]), fields[2], argv)
    return rows


def is_proxy(argv):
    if len(argv) >= 3 and Path(argv[0]).name == "hai" and argv[1:3] == ["proxy", "start"]:
        return True
    # An executable script runs as its shebang interpreter, not as argv[0]=hai.
    for index in range(1, len(argv) - 2):
        script = Path(argv[index])
        if script.name != "hai" or argv[index + 1:index + 3] != ["proxy", "start"]:
            continue
        try:
            with script.open("rb") as source:
                line = source.readline(4096)
        except (FileNotFoundError, PermissionError):
            continue
        if not line.startswith(b"#!") or not os.access(script, os.X_OK):
            continue
        interpreter = os.fsdecode(line[2:]).split()
        if interpreter and Path(interpreter[0]).name == "env":
            interpreter = interpreter[1:]
            if interpreter and interpreter[0] == "-S":
                interpreter = interpreter[1:]
        if interpreter and Path(argv[0]).name == Path(interpreter[0]).name and argv[1:index] == interpreter[1:]:
            return True
    return False


def owns_proxy(terminals, rows):
    for _, terminal_pid, tty in terminals:
        for pid, (_, process_tty, command) in rows.items():
            if process_tty != tty.removeprefix("/dev/") or not is_proxy(command):
                continue
            ancestor, visited = pid, set()
            while ancestor in rows and ancestor not in visited:
                if ancestor == int(terminal_pid):
                    return True
                visited.add(ancestor)
                ancestor = rows[ancestor][0]
    return False


def inspect_outside(rows):
    proxy_pids = {pid for pid, (_, _, command) in rows.items() if is_proxy(command)}
    result = run(["/usr/sbin/lsof", "-nP", "-iTCP:6655", "-sTCP:LISTEN", "-Fp"])
    if result.returncode not in (0, 1) or (result.returncode == 1 and result.stderr.strip()):
        raise LaunchError("Cannot inspect port 6655: " + result.stderr.strip())
    listeners = {int(line[1:]) for line in result.stdout.splitlines() if line.startswith("p")}
    if listeners:
        if listeners <= proxy_pids:
            raise LaunchError("HAI proxy is already listening outside the owned Ghostty tab; leaving it untouched.")
        raise LaunchError("Port 6655 has an unknown listener; refusing to start or replace it.")
    if proxy_pids:
        raise LaunchError("HAI proxy is already running outside the owned Ghostty tab; leaving it untouched.")


def resolve_hai():
    shell = pwd.getpwuid(os.getuid()).pw_shell
    result = run([
        shell, "-lic",
        "printf '\\nHAI_GHOSTTY_EXEC=%s\\nHAI_GHOSTTY_PATH=%s\\n' \"$(command -v hai)\" \"$PATH\"",
    ])
    values = {}
    for line in result.stdout.splitlines():
        if line.startswith(("HAI_GHOSTTY_EXEC=", "HAI_GHOSTTY_PATH=")):
            key, value = line.split("=", 1)
            values[key] = value
    binary = values.get("HAI_GHOSTTY_EXEC", "")
    if result.returncode or not binary.startswith("/") or not Path(binary).is_file() or not os.access(binary, os.X_OK):
        raise LaunchError("HAI is not an executable on the account's login PATH; install HAI, then run hai-proxy-ghostty.")
    return binary, values["HAI_GHOSTTY_PATH"]


def ghostty_running():
    result = run(["/usr/bin/pgrep", "-x", "Ghostty"])
    if result.returncode not in (0, 1):
        raise LaunchError("Cannot determine whether Ghostty is running: " + result.stderr.strip())
    return result.returncode == 0


def launch(script):
    if not Path("/Applications/Ghostty.app").is_dir() and not (Path.home() / "Applications/Ghostty.app").is_dir():
        raise LaunchError("Ghostty.app is missing; install Ghostty 1.4 or newer before running hai-proxy-ghostty.")
    resolved = None
    # A tell to a stopped app launches it; reject an outside proxy before that side effect.
    if not ghostty_running():
        inspect_outside(processes())
        resolved = resolve_hai()
    terminals = settle(script)
    rows = processes()
    if terminals:
        automation(script, "focus")
        if owns_proxy(terminals, rows):
            print("Focused the existing HAI Proxy tab (proxy process on its terminal).")
            return
        raise LaunchError("Focused the existing HAI Proxy tab, but no HAI proxy process is on its terminal. "
                          "Inspect the retained diagnostic; close that tab explicitly before restarting.")
    inspect_outside(rows)
    binary, path = resolved if resolved is not None else resolve_hai()
    # The GUI application's PATH is not the login shell's PATH.
    command = shlex.join([binary, "proxy", "start"])
    inspect_outside(processes())
    outcome = automation(script, "create", command, path)
    if outcome == "existing":
        raise LaunchError("Focused a restored HAI Proxy tab; no command was sent. Inspect it before restarting.")
    # Do not claim server health from a title or probe authenticated HTTP endpoints.
    print("Created HAI Proxy tab; startup and any failure remain visible in Ghostty.")


def main(script):
    state = Path.home() / "Library/Caches/hai-proxy-ghostty"
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    # A persistent inode with a kernel lock has no stale-PID recovery race.
    with (state / "launcher.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        launch(script)


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]))
    except (LaunchError, OSError) as error:
        print(f"hai-proxy-ghostty: {error}", file=sys.stderr)
        sys.exit(1)

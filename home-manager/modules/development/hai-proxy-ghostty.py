"""One owned Ghostty surface, without modifying HAI configuration or a live TUI."""

import ctypes
import errno
import fcntl
import json
import os
from pathlib import Path
import pwd
import shlex
import struct
import stat
import subprocess
import sys
import time
from typing import NamedTuple


class LaunchError(Exception):
    pass


class Process(NamedTuple):
    executable: str
    argv: list[str]


def run(argv):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=20)
    except subprocess.TimeoutExpired as error:
        raise LaunchError(f"Timed out waiting for {argv[0]}; no automatic retry.") from error


def automation(script, application, operation, *args):
    literal = '"' + application.replace("\\", "\\\\").replace('"', '\\"') + '"'
    source = Path(script).read_text().replace('"__GHOSTTY_APPLICATION__"', literal)
    result = run(["/usr/bin/osascript", "-e", source, operation, "HAI Proxy", *args])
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


def snapshot(script, application):
    text = automation(script, application, "snapshot")
    lines = text.splitlines()
    try:
        int(lines[0].split(":", 1)[0])
        return lines[0], [tuple(line.split("\t")) for line in lines[1:]]
    except (ValueError, IndexError) as error:
        raise LaunchError("Ghostty returned an invalid terminal snapshot.") from error

def settle(script, application):
    # Ghostty's saved windows restore asynchronously; bound settling rather than retrying launches.
    previous = None
    stable_since = time.monotonic()
    deadline = stable_since + 10
    while time.monotonic() < deadline:
        current = snapshot(script, application)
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
        end = terminator(4)
        executable = os.fsdecode(bytes(data[4:end]))
        offset = end + 1
        while argc and data[offset] == 0:
            offset += 1
        argv = []
        for _ in range(argc):
            end = terminator(offset)
            argv.append(os.fsdecode(bytes(data[offset:end])))
            offset = end + 1
        return Process(executable, argv)
    except (IndexError, ValueError, struct.error) as error:
        raise LaunchError("Invalid OS process argument data; refusing to guess process identity.") from error


def process_gone(pid, error):
    if error in (errno.ESRCH, errno.EINVAL):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        except PermissionError:
            pass
    return False


def process_arguments(pid):
    # KERN_PROCARGS2 preserves argv boundaries; never decode its trailing environment.
    libc = ctypes.CDLL(None, use_errno=True)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    size = ctypes.c_size_t()
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
        error = ctypes.get_errno()
        if process_gone(pid, error):
            return None
        raise LaunchError(f"Cannot inspect process {pid}: {os.strerror(error)}; refusing to guess identity.")
    data = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, data, ctypes.byref(size), None, 0) != 0:
        error = ctypes.get_errno()
        if process_gone(pid, error):
            return None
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
            process = process_arguments(pid) if all(word in hint for word in ("hai", "proxy", "start")) else None
            rows[pid] = (int(fields[1]), fields[2], process)
    return rows


def script_interpreter(path):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    except OSError as error:
        if error.errno in (errno.ENOENT, errno.EACCES, errno.ENOTDIR, errno.ELOOP):
            return []
        raise
    try:
        mode = os.fstat(fd).st_mode
        if not stat.S_ISREG(mode) or not mode & 0o111:
            return []
        # XNU's IMG_SHSIZE is 512; only space/tab split tokens, and #/LF end the line.
        header = os.read(fd, 512)
    finally:
        os.close(fd)
    if not header.startswith(b"#!"):
        return []
    ends = [position for marker in (b"#", b"\n") if (position := header.find(marker, 2)) >= 0]
    if not ends:
        return []
    line = header[2:min(ends)].strip(b" \t")
    return [os.fsdecode(token) for token in line.replace(b"\t", b" ").split(b" ") if token]


def is_proxy(process):
    if process is None:
        return False
    executable, argv = process
    if Path(executable).name == "hai" and len(argv) >= 3 and argv[1:3] == ["proxy", "start"]:
        return True
    # argv[0] is caller-controlled; interpreter identity must match the OS executable.
    for index in range(1, len(argv) - 2):
        script = Path(argv[index])
        if script.name != "hai" or argv[index + 1:index + 3] != ["proxy", "start"]:
            continue
        interpreter = script_interpreter(script)
        via_env = interpreter and Path(interpreter[0]).name == "env"
        if via_env:
            interpreter = interpreter[1:]
            if interpreter and interpreter[0] == "-S":
                interpreter = interpreter[1:]
        if not interpreter:
            continue
        requested = interpreter[0]
        matches = (Path(executable).name == requested if via_env and "/" not in requested
                   else os.path.realpath(executable) == os.path.realpath(requested))
        if (not matches and sys.platform == "darwin"
                and (via_env and requested == "sh" or os.path.realpath(requested) == os.path.realpath("/bin/sh"))):
            # Darwin's /bin/sh dispatches to the system selector, with /bin/bash as fallback.
            try:
                selected = os.readlink("/private/var/select/sh")
            except OSError:
                selected = "/bin/bash"
            if selected not in ("/bin/bash", "/bin/dash", "/bin/zsh"):
                selected = "/bin/bash"
            matches = os.path.realpath(executable) in (os.path.realpath(selected), os.path.realpath("/bin/bash"))
        if matches and argv[1:index] == interpreter[1:] and (via_env or argv[0] == requested):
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


def ghostty_status(applications):
    # Native bundle lookup is launch-free; the configured app directory is the sole fallback.
    query = '''ObjC.import('AppKit');
        function run(argv) {
            const bundle = 'com.mitchellh.ghostty';
            const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(bundle);
            const running = apps.count > 0;
            let url = running ? apps.objectAtIndex(0).bundleURL
                              : $.NSWorkspace.sharedWorkspace.URLForApplicationWithBundleIdentifier(bundle);
            if (!ObjC.unwrap(url) && argv[0]) {
                const names = $.NSFileManager.defaultManager.contentsOfDirectoryAtPathError(argv[0], null);
                if (ObjC.unwrap(names)) {
                    for (let i = 0; i < names.count; i++) {
                        const name = ObjC.unwrap(names.objectAtIndex(i));
                        if (!name.endsWith('.app')) continue;
                        const candidate = $.NSBundle.bundleWithPath(argv[0] + '/' + name);
                        if (ObjC.unwrap(candidate) && ObjC.unwrap(candidate.bundleIdentifier) === bundle) {
                            url = candidate.bundleURL;
                            break;
                        }
                    }
                }
            }
            return JSON.stringify({path: ObjC.unwrap(url) ? ObjC.unwrap(url.path) : null, running: running});
        }'''
    result = run(["/usr/bin/osascript", "-l", "JavaScript", "-e", query, applications])
    if result.returncode:
        raise LaunchError("Cannot discover Ghostty: " + result.stderr.strip())
    try:
        status = json.loads(result.stdout)
        application = status["path"]
        if (application is not None and (not isinstance(application, str) or not application.startswith("/"))
                or type(status["running"]) is not bool):
            raise ValueError("Invalid app status")
        return application, status["running"]
    except (ValueError, KeyError, TypeError) as error:
        raise LaunchError("Cannot discover Ghostty: invalid application status.") from error


def default_route_available():
    # `route` exits 0 even with no route; a populated interface line is the real signal.
    for query in (["default"], ["-inet6", "default"]):
        try:
            result = run(["/sbin/route", "-n", "get"] + query)
        except LaunchError:
            continue
        if any(line.split(":", 1)[1].strip()
               for line in result.stdout.splitlines()
               if line.strip().startswith("interface:")):
            return True
    return False


def wait_for_default_route(timeout=60, interval=1):
    # Bound the wait for initial routing rather than retrying; a route does not prove HAI can reach SAP.
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if default_route_available():
            return
        time.sleep(interval)
    raise LaunchError("No default route yet; HAI was not started. Run hai-proxy-ghostty again once the network is connected.")


def launch(script, applications=""):
    application, running = ghostty_status(applications)
    if application is None:
        raise LaunchError("Ghostty.app is missing; install Ghostty 1.4 or newer before running hai-proxy-ghostty.")
    resolved = None
    # A tell to a stopped app launches it; reject an outside proxy before that side effect.
    if not running:
        inspect_outside(processes())
        resolved = resolve_hai()
    terminals = settle(script, application)
    rows = processes()
    if terminals:
        automation(script, application, "focus")
        if owns_proxy(terminals, rows):
            print("Focused the existing HAI Proxy tab (proxy process on its terminal).")
            return
        raise LaunchError("Focused the existing HAI Proxy tab, but no HAI proxy process is on its terminal. "
                          "Inspect the retained diagnostic; close that tab explicitly before restarting.")
    inspect_outside(rows)
    binary, path = resolved if resolved is not None else resolve_hai()
    # The GUI application's PATH is not the login shell's PATH.
    command = shlex.join([binary, "proxy", "start"])
    wait_for_default_route()
    inspect_outside(processes())
    outcome = automation(script, application, "create", command, path)
    if outcome == "existing":
        raise LaunchError("Focused a restored HAI Proxy tab; no command was sent. Inspect it before restarting.")
    # Do not claim server health from a title or probe authenticated HTTP endpoints.
    print("Created HAI Proxy tab; startup and any failure remain visible in Ghostty.")


def main(script, applications=""):
    state = Path.home() / "Library/Caches/hai-proxy-ghostty"
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    # A persistent inode with a kernel lock has no stale-PID recovery race.
    with (state / "launcher.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        launch(script, applications)


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]), sys.argv[2])
    except (LaunchError, OSError) as error:
        print(f"hai-proxy-ghostty: {error}", file=sys.stderr)
        sys.exit(1)

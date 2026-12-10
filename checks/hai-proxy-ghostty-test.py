import importlib.util
import multiprocessing
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

SOURCE = Path(sys.argv.pop(1))
spec = importlib.util.spec_from_file_location("hai_launcher", SOURCE)
launcher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(launcher)


class LauncherTests(unittest.TestCase):
    def setUp(self):
        running = patch.object(launcher, "ghostty_running", return_value=True)
        running.start()
        self.addCleanup(running.stop)

    def test_owned_tab_focuses_without_resolving_or_injecting(self):
        rows = {12: (1, "ttys012", ["/bin/zsh"]), 13: (12, "ttys012", ["/some/path/hai", "proxy", "start"])}
        with patch.object(launcher.Path, "is_dir", return_value=True), \
             patch.object(launcher, "settle", return_value=[("owned", "12", "/dev/ttys012")]), \
             patch.object(launcher, "processes", return_value=rows), \
             patch.object(launcher, "automation") as automation, \
             patch.object(launcher, "resolve_hai") as resolve:
            launcher.launch("script")
        automation.assert_called_once_with("script", "focus")
        resolve.assert_not_called()

    def test_title_without_matching_pid_and_tty_keeps_diagnostic(self):
        rows = {99: (1, "ttys099", ["hai", "proxy", "start"])}
        with patch.object(launcher.Path, "is_dir", return_value=True), \
             patch.object(launcher, "settle", return_value=[("owned", "12", "/dev/ttys012")]), \
             patch.object(launcher, "processes", return_value=rows), \
             patch.object(launcher, "automation") as automation:
            with self.assertRaisesRegex(launcher.LaunchError, "retained diagnostic"):
                launcher.launch("script")
        automation.assert_called_once_with("script", "focus")
        self.assertFalse(launcher.owns_proxy([("owned", "12", "/dev/ttys099")], rows))

    def test_outside_proxy_and_unknown_listener_are_not_replaced(self):
        cases = [({40: (1, "??", ["hai", "proxy", "start"])}, "p40\n", "outside"),
                 ({40: (1, "??", ["hai", "proxy", "start"])}, "", "outside"),
                 ({40: (1, "??", ["unrelated"])}, "p40\n", "unknown listener")]
        for rows, output, message in cases:
            with self.subTest(message=message, output=output), \
                 patch.object(launcher, "run", return_value=subprocess.CompletedProcess([], 0, output, "")):
                with self.assertRaisesRegex(launcher.LaunchError, message):
                    launcher.inspect_outside(rows)

    def test_missing_hai_or_shell_function_is_not_a_surface_command(self):
        for output in ["HAI_GHOSTTY_EXEC=\nHAI_GHOSTTY_PATH=/bin\n",
                       "HAI_GHOSTTY_EXEC=hai\nHAI_GHOSTTY_PATH=/bin\n"]:
            with patch.object(launcher, "run", return_value=subprocess.CompletedProcess([], 0, output, "")):
                with self.assertRaisesRegex(launcher.LaunchError, "login PATH"):
                    launcher.resolve_hai()

    def test_missing_ghostty_never_runs_automation(self):
        with patch.object(launcher.Path, "is_dir", return_value=False), \
             patch.object(launcher, "automation") as automation:
            with self.assertRaisesRegex(launcher.LaunchError, "Ghostty.app is missing"):
                launcher.launch("script")
        automation.assert_not_called()

    def test_tcc_denial_gives_manual_recovery(self):
        with patch.object(launcher, "run", return_value=subprocess.CompletedProcess([], 1, "", "Not authorized (-1743)")):
            with self.assertRaisesRegex(launcher.LaunchError, "Privacy & Security > Automation"):
                launcher.automation("script", "snapshot")

    def test_creation_quotes_absolute_binary_and_carries_login_path(self):
        with patch.object(launcher.Path, "is_dir", return_value=True), \
             patch.object(launcher, "settle", return_value=[]), \
             patch.object(launcher, "processes", return_value={}), \
             patch.object(launcher, "inspect_outside"), \
             patch.object(launcher, "resolve_hai", return_value=("/a path/it's/hai", "/login/bin:/bin")), \
             patch.object(launcher, "automation", return_value="created") as automation:
            launcher.launch("script")
        _, operation, command, path = automation.call_args.args
        self.assertEqual(operation, "create")
        self.assertEqual(shlex.split(command), ["/a path/it's/hai", "proxy", "start"])
        self.assertEqual(path, "/login/bin:/bin")

    def test_restored_tab_is_not_reported_as_a_new_proxy(self):
        with patch.object(launcher.Path, "is_dir", return_value=True), \
             patch.object(launcher, "settle", return_value=[]), \
             patch.object(launcher, "processes", return_value={}), \
             patch.object(launcher, "inspect_outside"), \
             patch.object(launcher, "resolve_hai", return_value=("/bin/hai", "/bin")), \
             patch.object(launcher, "automation", return_value="existing"):
            with self.assertRaisesRegex(launcher.LaunchError, "no command was sent"):
                launcher.launch("script")

    def test_concurrent_invocations_create_only_one_owned_surface(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tab = root / "owned-tab"
            def invoke():
                def automate(script, operation, *args):
                    if operation == "create":
                        time.sleep(0.05)
                        with (root / "creations").open("a") as result:
                            result.write("created\n")
                        tab.touch()
                        return "created"
                    return "existing"
                def terminals(script):
                    return [("owned", "12", "/dev/ttys012")] if tab.exists() else []
                def rows():
                    return {12: (1, "ttys012", ["/bin/hai", "proxy", "start"])} if tab.exists() else {}
                with patch.object(launcher.Path, "home", return_value=root), \
                     patch.object(launcher.Path, "is_dir", return_value=True), \
                     patch.object(launcher, "automation", side_effect=automate), \
                     patch.object(launcher, "settle", side_effect=terminals), \
                     patch.object(launcher, "processes", side_effect=rows), \
                     patch.object(launcher, "inspect_outside"), \
                     patch.object(launcher, "resolve_hai", return_value=("/bin/hai", "/bin")):
                    launcher.main("script")
            context = multiprocessing.get_context("fork")
            children = [context.Process(target=invoke) for _ in range(4)]
            for child in children:
                child.start()
            for child in children:
                child.join(3)
                self.assertEqual(child.exitcode, 0)
            self.assertEqual((root / "creations").read_text(), "created\n")

    def test_split_proxy_need_not_be_focused_and_dead_pid_is_not_owned(self):
        terminals = [("owned", "0", ""), ("owned", "12", "/dev/ttys012")]
        rows = {12: (1, "ttys012", ["hai", "proxy", "start"])}
        self.assertTrue(launcher.owns_proxy(terminals, rows))
        self.assertFalse(launcher.owns_proxy(terminals, {}))

    def test_restoration_changes_reset_settling_and_unstable_timeout_refuses(self):
        clock = [0.0]
        def advance(seconds):
            clock[0] += seconds
        states = iter([("1:first", []), ("1:replacement", []),
                       ("2:replacement:owned", [("owned", "0", "")])])
        with patch.object(launcher.time, "monotonic", side_effect=lambda: clock[0]), \
             patch.object(launcher.time, "sleep", side_effect=advance), \
             patch.object(launcher, "snapshot", side_effect=lambda script: next(states)):
            self.assertEqual(launcher.settle("script"), [("owned", "0", "")])
        clock[0] = 0.0
        with patch.object(launcher.time, "monotonic", side_effect=lambda: clock[0]), \
             patch.object(launcher.time, "sleep", side_effect=advance), \
             patch.object(launcher, "snapshot", side_effect=lambda script: (str(clock[0]), [])):
            with self.assertRaisesRegex(launcher.LaunchError, "still restoring"):
                launcher.settle("script")

    def test_kernel_argv_preserves_spaces_apostrophes_and_ignores_environment(self):
        argv = ["/a path/it's/hai", "proxy", "start", "--port", "6655"]
        raw = launcher.struct.pack("=i", len(argv)) + b"/executable\0\0\0" + b"\0".join(os.fsencode(arg) for arg in argv) + b"\0SECRET=not-an-argument\0"
        self.assertEqual(launcher.decode_process_arguments(raw), argv)
        self.assertTrue(launcher.is_proxy(argv))
        self.assertFalse(launcher.is_proxy(["/bin/echo", *argv]))
        for invalid in [b"", launcher.struct.pack("=i", 1) + b"/exe\0\0unterminated"]:
            with self.assertRaisesRegex(launcher.LaunchError, "Invalid OS"):
                launcher.decode_process_arguments(invalid)

    def test_executable_hai_script_is_owned_but_echoing_its_path_is_not(self):
        with tempfile.TemporaryDirectory(prefix="hai path '") as directory:
            binary = Path(directory) / "hai"
            binary.write_text("#!/bin/sh\nexit 0\n")
            binary.chmod(0o700)
            self.assertTrue(launcher.is_proxy(["/bin/sh", str(binary), "proxy", "start"]))
            self.assertFalse(launcher.is_proxy(["/bin/echo", str(binary), "proxy", "start"]))
            literal_interpreter = "/fixture/it's\\sh"
            binary.write_text("#!" + literal_interpreter + "\nexit 0\n")
            self.assertTrue(launcher.is_proxy([literal_interpreter, str(binary), "proxy", "start"]))
            self.assertFalse(launcher.is_proxy(["/bin/sh", str(binary), "proxy", "start"]))

    def test_outside_proxy_does_not_open_a_stopped_ghostty(self):
        rows = {40: (1, "??", ["/bin/hai", "proxy", "start"])}
        with patch.object(launcher.Path, "is_dir", return_value=True), \
             patch.object(launcher, "ghostty_running", return_value=False), \
             patch.object(launcher, "processes", return_value=rows), \
             patch.object(launcher, "run", return_value=subprocess.CompletedProcess([], 0, "p40\n", "")), \
             patch.object(launcher, "automation") as automation:
            with self.assertRaisesRegex(launcher.LaunchError, "outside"):
                launcher.launch("script")
        automation.assert_not_called()

    def test_vanished_process_is_gone_but_permission_error_refuses(self):
        with patch.object(launcher.ctypes, "CDLL") as library:
            library.return_value.sysctl.return_value = -1
            with patch.object(launcher.ctypes, "get_errno", return_value=launcher.errno.ESRCH):
                self.assertEqual(launcher.process_arguments(123), [])
            for error in (launcher.errno.EPERM, launcher.errno.EINVAL):
                with patch.object(launcher.ctypes, "get_errno", return_value=error):
                    with self.assertRaisesRegex(launcher.LaunchError, "Cannot inspect process"):
                        launcher.process_arguments(123)



def smoke():
    script = SOURCE.with_suffix(".applescript")
    name = f"HAI Proxy Fixture {os.getpid()}"
    with tempfile.TemporaryDirectory(prefix="hai ghostty fixture '") as directory:
        root = Path(directory)
        binary = root / "hai"
        marker = root / "started"
        release = root / "release"
        binary.write_text("#!/bin/sh\nprintf '%s\\n' \"$*\" \"$PATH\" \"$$\" \"$(tty)\" >> "
                          + shlex.quote(str(marker)) + "\nprintf 'Owned HAI fixture; no real HAI invoked.\\n'\n"
                          + "while [ ! -f " + shlex.quote(str(release)) + " ]; do sleep 0.1; done\nexit 17\n")
        binary.chmod(0o700)
        def apple(operation, *args):
            result = subprocess.run(["/usr/bin/osascript", str(script), operation, name, *args],
                                    text=True, capture_output=True, timeout=20)
            if result.returncode:
                raise RuntimeError(result.stderr.strip())
            return result.stdout.strip()
        try:
            self_command = shlex.join([str(binary), "proxy", "start"])
            assert apple("create", self_command, "/usr/bin:/bin") == "created"
            deadline = time.monotonic() + 4
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(0.1)
            details = marker.read_text().splitlines()
            other_window = '''on run argv
                tell application "Ghostty"
                    set surfaceConfig to new surface configuration
                    set command of surfaceConfig to "/bin/sleep 1"
                    set wait after command of surfaceConfig to true
                    set w to new window with configuration surfaceConfig
                    set name override of selected tab of w to (item 1 of argv) & " second window"
                    activate window w
                end tell
            end run'''
            result = subprocess.run(["/usr/bin/osascript", "-e", other_window, name], capture_output=True, text=True, timeout=20)
            assert result.returncode == 0, result.stderr
            assert details[:2] == ["proxy start", "/usr/bin:/bin"], details
            first = apple("snapshot")
            assert apple("create", self_command, "/usr/bin:/bin") == "existing"
            second = apple("snapshot")
            self_first = [line.split("\t")[::2] for line in first.splitlines()[1:]]
            self_second = [line.split("\t")[::2] for line in second.splitlines()[1:]]
            assert first.splitlines()[0] == second.splitlines()[0] and self_first == self_second, (first, second)
            owned = first.splitlines()[1:]
            assert len(owned) == 1, owned
            _, pid, tty = owned[0].split("\t")
            assert int(pid) > 0 and tty == details[3], (owned, details)
            actual_argv = launcher.process_arguments(int(details[2]))
            assert actual_argv[1:] == [str(binary), "proxy", "start"], actual_argv
            assert launcher.is_proxy(actual_argv), actual_argv
            metadata = subprocess.run(["/bin/ps", "-p", details[2] + "," + pid, "-o", "pid=,ppid=,tty="],
                                      text=True, capture_output=True, timeout=5)
            assert metadata.returncode == 0, metadata.stderr
            rows = {}
            for row in metadata.stdout.splitlines():
                process_pid, parent_pid, process_tty = row.split()
                rows[int(process_pid)] = (int(parent_pid), process_tty,
                                          actual_argv if process_pid == details[2] else [])
            assert launcher.owns_proxy([tuple(owned[0].split("\t"))], rows), (owned, rows)
            release.touch()
            deadline = time.monotonic() + 5
            while subprocess.run(["/bin/ps", "-p", details[2]], capture_output=True).returncode == 0:
                assert time.monotonic() < deadline, "Fixture process did not exit."
                time.sleep(0.1)
            assert apple("create", self_command, "/usr/bin:/bin") == "existing"
            assert marker.read_text().splitlines() == details
            assert len(apple("snapshot").splitlines()[1:]) == 1
            print("Ghostty fixture: command/quoting/PATH/PID/TTY verified; repeat preserved one tab.")
        finally:
            release.touch()
            # Only close the uniquely named fixture, never a user's HAI tab.
            cleanup = '''on run argv
                tell application "Ghostty"
                    set windowIDs to id of every window
                    repeat with windowID in windowIDs
                        set w to window id (windowID as text)
                        set tabIDs to id of every tab of w
                        repeat with tabID in tabIDs
                            set t to tab id (tabID as text) of w
                            if name override of t is item 1 of argv or name override of t is (item 1 of argv) & " second window" then close tab t
                        end repeat
                    end repeat
                end tell
            end run'''
            result = subprocess.run(["/usr/bin/osascript", "-e", cleanup, name], capture_output=True, text=True, timeout=20)
            if result.returncode:
                print("Fixture cleanup failed: " + result.stderr.strip(), file=sys.stderr)


if __name__ == "__main__":
    if "--ghostty-smoke" in sys.argv:
        smoke()
    else:
        unittest.main()

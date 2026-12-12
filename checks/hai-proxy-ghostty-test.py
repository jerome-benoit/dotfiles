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
SCRIPT = Path(sys.argv.pop(1))
spec = importlib.util.spec_from_file_location("hai_launcher", SOURCE)
launcher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(launcher)


def process(executable, *argv):
    return launcher.Process(executable, list(argv) if argv else [executable])


def join_children(children):
    try:
        for child in children:
            child.join(3)
            if child.exitcode != 0:
                raise AssertionError(f"Fixture child failed or timed out: {child.exitcode}")
    finally:
        for child in children:
            if child.is_alive():
                child.terminate()
            child.join(1)


class LauncherTests(unittest.TestCase):
    def setUp(self):
        status = patch.object(launcher, "ghostty_status", return_value=("/fixture/Ghostty.app", True))
        status.start()
        self.addCleanup(status.stop)

    def test_owned_tab_focuses_without_resolving_or_injecting(self):
        rows = {12: (1, "ttys012", None),
                13: (12, "ttys012", process("/some/path/hai", "hai", "proxy", "start"))}
        with patch.object(launcher, "settle", return_value=[("owned", "12", "/dev/ttys012")]), \
             patch.object(launcher, "processes", return_value=rows), \
             patch.object(launcher, "automation") as automation, \
             patch.object(launcher, "resolve_hai") as resolve, \
             patch.object(launcher, "wait_for_default_route") as gate:
            launcher.launch("script")
        automation.assert_called_once_with("script", "/fixture/Ghostty.app", "focus")
        resolve.assert_not_called()
        gate.assert_not_called()

    def test_title_without_matching_pid_and_tty_keeps_diagnostic(self):
        rows = {99: (1, "ttys099", process("/bin/hai", "hai", "proxy", "start"))}
        with patch.object(launcher, "settle", return_value=[("owned", "12", "/dev/ttys012")]), \
             patch.object(launcher, "processes", return_value=rows), \
             patch.object(launcher, "automation") as automation:
            with self.assertRaisesRegex(launcher.LaunchError, "retained diagnostic"):
                launcher.launch("script")
        automation.assert_called_once_with("script", "/fixture/Ghostty.app", "focus")
        self.assertFalse(launcher.owns_proxy([("owned", "12", "/dev/ttys099")], rows))

    def test_outside_proxy_and_unknown_listener_are_not_replaced(self):
        proxy = process("/bin/hai", "hai", "proxy", "start")
        cases = [({40: (1, "??", proxy)}, "p40\n", "outside"),
                 ({40: (1, "??", proxy)}, "", "outside"),
                 ({40: (1, "??", None)}, "p40\n", "unknown listener")]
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
        with patch.object(launcher, "ghostty_status", return_value=(None, False)), \
             patch.object(launcher, "automation") as automation:
            with self.assertRaisesRegex(launcher.LaunchError, "Ghostty.app is missing"):
                launcher.launch("script")
        automation.assert_not_called()

    def test_tcc_denial_gives_manual_recovery(self):
        with patch.object(launcher, "run", return_value=subprocess.CompletedProcess([], 1, "", "Not authorized (-1743)")):
            with self.assertRaisesRegex(launcher.LaunchError, "Privacy & Security > Automation"):
                launcher.automation(SCRIPT, "/fixture/Ghostty.app", "snapshot")

    def test_creation_quotes_absolute_binary_and_carries_login_path(self):
        with patch.object(launcher, "settle", return_value=[]), \
             patch.object(launcher, "processes", return_value={}), \
             patch.object(launcher, "inspect_outside"), \
             patch.object(launcher, "resolve_hai", return_value=("/a path/it's/hai", "/login/bin:/bin")), \
             patch.object(launcher, "automation", return_value="created") as automation, \
             patch.object(launcher, "wait_for_default_route",
                          side_effect=lambda: automation.assert_not_called()) as gate:
            launcher.launch("script")
        _, application, operation, command, path = automation.call_args.args
        self.assertEqual(operation, "create")
        self.assertEqual(shlex.split(command), ["/a path/it's/hai", "proxy", "start"])
        self.assertEqual(path, "/login/bin:/bin")
        gate.assert_called_once()

    def test_restored_tab_is_not_reported_as_a_new_proxy(self):
        with patch.object(launcher, "settle", return_value=[]), \
             patch.object(launcher, "processes", return_value={}), \
             patch.object(launcher, "inspect_outside"), \
             patch.object(launcher, "resolve_hai", return_value=("/bin/hai", "/bin")), \
             patch.object(launcher, "wait_for_default_route"), \
             patch.object(launcher, "automation", return_value="existing"):
            with self.assertRaisesRegex(launcher.LaunchError, "no command was sent"):
                launcher.launch("script")

    def test_concurrent_invocations_create_only_one_owned_surface(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tab = root / "owned-tab"
            def invoke():
                def automate(script, application, operation, *args):
                    if operation == "create":
                        time.sleep(0.05)
                        with (root / "creations").open("a") as result:
                            result.write("created\n")
                        tab.touch()
                        return "created"
                    return "existing"
                def terminals(script, application):
                    return [("owned", "12", "/dev/ttys012")] if tab.exists() else []
                def rows():
                    return {12: (1, "ttys012", process("/bin/hai", "hai", "proxy", "start"))} if tab.exists() else {}
                with patch.object(launcher.Path, "home", return_value=root), \
                     patch.object(launcher, "automation", side_effect=automate), \
                     patch.object(launcher, "settle", side_effect=terminals), \
                     patch.object(launcher, "processes", side_effect=rows), \
                     patch.object(launcher, "inspect_outside"), \
                     patch.object(launcher, "resolve_hai", return_value=("/bin/hai", "/bin")), \
                     patch.object(launcher, "wait_for_default_route"):
                    launcher.main("script")
            context = multiprocessing.get_context("fork")
            children = [context.Process(target=invoke) for _ in range(4)]
            for child in children:
                child.start()
            join_children(children)
            self.assertEqual((root / "creations").read_text(), "created\n")

    def test_split_proxy_need_not_be_focused_and_dead_pid_is_not_owned(self):
        terminals = [("owned", "0", ""), ("owned", "12", "/dev/ttys012")]
        rows = {12: (1, "ttys012", process("/bin/hai", "hai", "proxy", "start"))}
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
             patch.object(launcher, "snapshot", side_effect=lambda script, application: next(states)):
            self.assertEqual(launcher.settle("script", "/fixture/Ghostty.app"), [("owned", "0", "")])
        clock[0] = 0.0
        with patch.object(launcher.time, "monotonic", side_effect=lambda: clock[0]), \
             patch.object(launcher.time, "sleep", side_effect=advance), \
             patch.object(launcher, "snapshot", side_effect=lambda script, application: (str(clock[0]), [])):
            with self.assertRaisesRegex(launcher.LaunchError, "still restoring"):
                launcher.settle("script", "/fixture/Ghostty.app")

    def test_default_route_needs_a_populated_interface_line(self):
        up = subprocess.CompletedProcess([], 0, "   route to: default\n      interface: utun4\n          flags: <UP,GATEWAY>\n", "")
        down = subprocess.CompletedProcess([], 0, "", "route: writing to routing socket: not in table")
        with patch.object(launcher, "run", return_value=up):
            self.assertTrue(launcher.default_route_available())
        with patch.object(launcher, "run", return_value=down):
            self.assertFalse(launcher.default_route_available())
        blank = subprocess.CompletedProcess([], 0, "   route to: default\n      interface:\n", "")
        with patch.object(launcher, "run", return_value=blank):
            self.assertFalse(launcher.default_route_available())
        with patch.object(launcher, "run", side_effect=launcher.LaunchError("Timed out")):
            self.assertFalse(launcher.default_route_available())
        # IPv4 has no route but IPv6 does: the -inet6 fallback must still report a route.
        with patch.object(launcher, "run", side_effect=[down, up]) as probe:
            self.assertTrue(launcher.default_route_available())
        self.assertEqual([call.args[0] for call in probe.call_args_list],
                         [["/sbin/route", "-n", "get", "default"],
                          ["/sbin/route", "-n", "get", "-inet6", "default"]])

    def test_wait_for_default_route_bounds_and_reports(self):
        clock = [0.0]
        def advance(seconds):
            clock[0] += seconds
        with patch.object(launcher, "default_route_available", return_value=True), \
             patch.object(launcher.time, "monotonic", side_effect=lambda: clock[0]), \
             patch.object(launcher.time, "sleep", side_effect=advance):
            launcher.wait_for_default_route(timeout=60, interval=1)
        self.assertEqual(clock[0], 0.0)
        clock[0] = 0.0
        states = iter([False, False, True])
        with patch.object(launcher, "default_route_available", side_effect=lambda: next(states)), \
             patch.object(launcher.time, "monotonic", side_effect=lambda: clock[0]), \
             patch.object(launcher.time, "sleep", side_effect=advance):
            launcher.wait_for_default_route(timeout=60, interval=1)
        self.assertEqual(clock[0], 2.0)
        clock[0] = 0.0
        with patch.object(launcher, "default_route_available", return_value=False), \
             patch.object(launcher.time, "monotonic", side_effect=lambda: clock[0]), \
             patch.object(launcher.time, "sleep", side_effect=advance):
            with self.assertRaisesRegex(launcher.LaunchError, "No default route"):
                launcher.wait_for_default_route(timeout=3, interval=1)

    def test_kernel_identity_preserves_arguments_and_never_decodes_environment(self):
        executable = "/a path/it's/hai"
        argv = ["caller-supplied-name", "proxy", "start", "--port", "6655"]
        raw = launcher.struct.pack("=i", len(argv)) + os.fsencode(executable) + b"\0\0\0" + b"\0".join(os.fsencode(arg) for arg in argv) + b"\0SECRET=not-an-argument\0"
        with patch.object(launcher.os, "fsdecode", wraps=os.fsdecode) as decode:
            actual = launcher.decode_process_arguments(raw)
        self.assertEqual(actual, launcher.Process(executable, argv))
        self.assertTrue(launcher.is_proxy(actual))
        self.assertFalse(any(b"SECRET" in call.args[0] for call in decode.call_args_list))
        spoof = launcher.Process("/usr/bin/yes", [executable, "proxy", "start"])
        self.assertFalse(launcher.is_proxy(spoof))
        for invalid in [b"", launcher.struct.pack("=i", -1) + b"/exe\0",
                        launcher.struct.pack("=i", 1) + b"/exe\0\0unterminated"]:
            with self.assertRaisesRegex(launcher.LaunchError, "Invalid OS"):
                launcher.decode_process_arguments(invalid)

    def test_script_identity_uses_os_interpreter_not_spoofed_argv0(self):
        with tempfile.TemporaryDirectory(prefix="hai path '") as directory:
            binary = Path(directory) / "hai"
            binary.write_text("#!/bin/sh\nexit 0\n")
            binary.chmod(0o700)
            self.assertTrue(launcher.is_proxy(process("/bin/sh", "/bin/sh", str(binary), "proxy", "start")))
            self.assertFalse(launcher.is_proxy(process("/bin/echo", "/bin/sh", str(binary), "proxy", "start")))
            self.assertFalse(launcher.is_proxy(process("/bin/echo", "/bin/echo", str(binary), "proxy", "start")))
            literal = "/fixture/it's\\sh"
            binary.write_text("#!" + literal + "\nexit 0\n")
            self.assertTrue(launcher.is_proxy(process(literal, literal, str(binary), "proxy", "start")))

    def test_kernel_shebang_comments_tabs_and_non_whitespace(self):
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "hai"
            cases = [(b"#!\t/bin/sh\t-e # ignored comment\n", ["/bin/sh", "-e"]),
                     (b"#!/bin/sh#comment\n", ["/bin/sh"]),
                     (b"#!/bin/sh\r\n", ["/bin/sh\r"]),
                     (b"#!/bin/sh\v-e\n", ["/bin/sh\v-e"])]
            for header, prefix in cases:
                binary.write_bytes(header + b"exit 0\n")
                binary.chmod(0o700)
                with self.subTest(header=header):
                    self.assertTrue(launcher.is_proxy(process(prefix[0], *prefix, str(binary), "proxy", "start")))
                    self.assertFalse(launcher.is_proxy(process("/bin/echo", *prefix, str(binary), "proxy", "start")))
            binary.write_bytes(b"#!/bin/sh " + b"x" * 512 + b"\n")
            self.assertFalse(launcher.is_proxy(process("/bin/sh", "/bin/sh", str(binary), "proxy", "start")))

    def test_env_wrappers_keep_interpreter_flags_and_reject_spoofed_image(self):
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "hai"
            for header, prefix in [("#!/usr/bin/env sh\n", ["sh"]),
                                   ("#!/usr/bin/env -S sh -e\n", ["sh", "-e"]),
                                   ("#!/usr/bin/env /bin/sh\n", ["/bin/sh"])]:
                binary.write_text(header + "exit 0\n")
                binary.chmod(0o700)
                with self.subTest(header=header):
                    self.assertTrue(launcher.is_proxy(process("/bin/sh", *prefix, str(binary), "proxy", "start")))
                    self.assertFalse(launcher.is_proxy(process("/usr/bin/yes", *prefix, str(binary), "proxy", "start")))

    def test_fifo_and_replaced_path_never_block_or_read_unverified_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary = root / "hai"
            os.mkfifo(binary, 0o700)
            candidate = process("/bin/sh", "/bin/sh", str(binary), "proxy", "start")
            def inspect():
                if launcher.is_proxy(candidate):
                    raise AssertionError("A FIFO cannot be an executable HAI script")
            child = multiprocessing.get_context("fork").Process(target=inspect)
            child.start()
            join_children([child])
            binary.unlink()
            binary.write_text("#!/bin/sh\n")
            binary.chmod(0o600)
            with patch.object(launcher.os, "read", wraps=os.read) as read:
                self.assertFalse(launcher.is_proxy(candidate))
            read.assert_not_called()
            binary.chmod(0o700)
            original_open = os.open
            opened = []
            def replace_after_open(path, flags):
                fd = original_open(path, flags)
                opened.append(fd)
                binary.unlink()
                os.mkfifo(binary, 0o700)
                return fd
            with patch.object(launcher.os, "open", side_effect=replace_after_open):
                self.assertTrue(launcher.is_proxy(candidate))
            with self.assertRaises(OSError):
                os.fstat(opened[0])

    def test_outside_proxy_does_not_open_a_stopped_ghostty(self):
        rows = {40: (1, "??", process("/bin/hai", "hai", "proxy", "start"))}
        with patch.object(launcher, "ghostty_status", return_value=("/fixture/Ghostty.app", False)), \
             patch.object(launcher, "processes", return_value=rows), \
             patch.object(launcher, "run", return_value=subprocess.CompletedProcess([], 0, "p40\n", "")), \
             patch.object(launcher, "automation") as automation:
            with self.assertRaisesRegex(launcher.LaunchError, "outside"):
                launcher.launch("script")
        automation.assert_not_called()

    def test_sysctl_failures_ignore_only_confirmed_gone_on_either_call(self):
        for failed_call in (1, 2):
            for error in (launcher.errno.ESRCH, launcher.errno.EINVAL, launcher.errno.EPERM):
                for state in ("gone", "alive", "denied"):
                    calls = [0]
                    def sysctl(mib, length, data, size, new, new_length):
                        calls[0] += 1
                        size._obj.value = 64
                        return -1 if calls[0] == failed_call else 0
                    effect = {"gone": ProcessLookupError(), "alive": None, "denied": PermissionError()}[state]
                    with self.subTest(call=failed_call, error=error, state=state), \
                         patch.object(launcher.ctypes, "CDLL") as library, \
                         patch.object(launcher.ctypes, "get_errno", return_value=error), \
                         patch.object(launcher.os, "kill", side_effect=effect):
                        library.return_value.sysctl.side_effect = sysctl
                        if state == "gone" and error in (launcher.errno.ESRCH, launcher.errno.EINVAL):
                            self.assertIsNone(launcher.process_arguments(123))
                        else:
                            with self.assertRaisesRegex(launcher.LaunchError, "Cannot inspect process"):
                                launcher.process_arguments(123)
                        self.assertEqual(calls[0], failed_call)

    def test_system_sh_dispatch_requires_actual_supported_os_image(self):
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "hai"
            alias = Path(directory) / "system-sh"
            alias.symlink_to("/bin/sh")
            original_readlink = os.readlink
            cases = [("/bin/bash", "/bin/bash", True), ("/bin/dash", "/bin/dash", True),
                     ("/bin/zsh", "/bin/zsh", True), ("/bin/dash", "/bin/bash", True),
                     ("/bin/zsh", "/usr/bin/yes", False), ("/bin/bash", "/bin/dash", False),
                     ("/unrecognized", "/bin/bash", True), ("/unrecognized", "/bin/zsh", False),
                     (FileNotFoundError(), "/bin/bash", True), (PermissionError(), "/bin/bash", True)]
            for header, prefix in [("#!/bin/sh # kernel comment\n", ["/bin/sh"]),
                                   ("#!/usr/bin/env sh\n", ["sh"]),
                                   ("#!/usr/bin/env -S sh -e\n", ["sh", "-e"]),
                                   (f"#!{alias}\n", [str(alias)])]:
                binary.write_text(header + "exit 0\n")
                binary.chmod(0o700)
                for selector, executable, expected in cases:
                    def readlink(path, *args, **kwargs):
                        if path != "/private/var/select/sh":
                            return original_readlink(path, *args, **kwargs)
                        if isinstance(selector, OSError):
                            raise selector
                        return selector
                    with self.subTest(header=header, selector=selector, executable=executable), \
                         patch.object(launcher.sys, "platform", "darwin"), \
                         patch.object(launcher.os, "readlink", side_effect=readlink), \
                         patch.object(launcher.os.path, "realpath", side_effect=lambda path: "/bin/sh" if str(path) == str(alias) else str(path)):
                        candidate = process(executable, *prefix, str(binary), "proxy", "start")
                        self.assertEqual(launcher.is_proxy(candidate), expected)
            binary.write_text("#!/custom/bin/sh\nexit 0\n")
            with patch.object(launcher.sys, "platform", "darwin"):
                self.assertFalse(launcher.is_proxy(process("/bin/bash", "/custom/bin/sh", str(binary), "proxy", "start")))


@unittest.skipUnless(sys.platform == "darwin", "KERN_PROCARGS2 is Darwin-only")
class NativeIdentityTests(unittest.TestCase):
    def test_native_spoofed_argv0_cannot_become_an_owned_proxy(self):
        with tempfile.TemporaryDirectory(prefix="HAI-identity-fixture-") as directory:
            binary = Path(directory) / "hai"
            child = subprocess.Popen([str(binary), "proxy", "start", directory], executable="/usr/bin/yes",
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                actual = launcher.process_arguments(child.pid)
                self.assertEqual(actual.argv[:3], [str(binary), "proxy", "start"])
                rows = {child.pid: (1, "fixture", actual)}
                self.assertFalse(launcher.owns_proxy([("fixture", str(child.pid), "/dev/fixture")], rows))
                with patch.object(launcher, "run", return_value=subprocess.CompletedProcess([], 1, "", "")):
                    launcher.inspect_outside(rows)
            finally:
                child.terminate()
                child.wait(timeout=3)


@unittest.skipUnless(sys.platform == "darwin", "NSBundle discovery is Darwin-only")
class NativeDiscoveryTests(unittest.TestCase):
    def test_unregistered_custom_bundle_reaches_launcher_and_native_owners_take_precedence(self):
        with tempfile.TemporaryDirectory(prefix="HAI-app-discovery-fixture-") as directory:
            root = Path(directory)
            custom = root / "renamed fixture.app"
            (custom / "Contents").mkdir(parents=True)
            (custom / "Contents/Info.plist").write_text('''<?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                <plist version="1.0"><dict>
                <key>CFBundleIdentifier</key><string>com.mitchellh.ghostty</string>
                <key>CFBundleExecutable</key><string>ghostty</string>
                <key>CFBundlePackageType</key><string>APPL</string>
                </dict></plist>''')
            wrong = root / "wrong.app"
            (wrong / "Contents").mkdir(parents=True)
            (wrong / "Contents/Info.plist").write_text(
                '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>fixture.unrelated</string></dict></plist>')
            for running, registered, selected in [(None, None, str(custom)),
                                                   ("/custom/running.app", "/custom/default.app", "/custom/running.app"),
                                                   (None, "/custom/default.app", "/custom/default.app")]:
                def native_query(argv):
                    # Mock only running/registered app metadata; NSBundle and directory inspection are real.
                    import json
                    running_json, registered_json = json.dumps(running), json.dumps(registered)
                    source = '''ObjC.import('AppKit');
                        function run(argv) {
                            const native = $;
                            const nil = native.NSWorkspace.sharedWorkspace.URLForApplicationWithBundleIdentifier('HAI.fixture.unregistered');
                            return (function($) { QUERY; return run(argv); })({
                                NSRunningApplication: {runningApplicationsWithBundleIdentifier: function() {
                                    return {count: RUNNING ? 1 : 0, objectAtIndex: function() {
                                        return {bundleURL: native.NSURL.fileURLWithPath(RUNNING)};
                                    }};
                                }},
                                NSWorkspace: {sharedWorkspace: {URLForApplicationWithBundleIdentifier: function() {
                                    return REGISTERED ? native.NSURL.fileURLWithPath(REGISTERED) : nil;
                                }}},
                                NSFileManager: native.NSFileManager, NSBundle: native.NSBundle
                            });
                        }'''.replace("QUERY", argv[4]).replace("RUNNING", running_json).replace("REGISTERED", registered_json)
                    return subprocess.run([*argv[:4], source, *argv[5:]], text=True, capture_output=True, timeout=5)
                with self.subTest(running=running, registered=registered), \
                     patch.object(launcher, "run", side_effect=native_query), \
                     patch.object(launcher, "settle", return_value=[]), \
                     patch.object(launcher, "processes", return_value={}), \
                     patch.object(launcher, "inspect_outside"), \
                     patch.object(launcher, "resolve_hai", return_value=("/fixture/hai", "/bin")), \
                     patch.object(launcher, "wait_for_default_route"), \
                     patch.object(launcher, "automation", return_value="created") as automate:
                    launcher.launch("script", str(root))
                automate.assert_called_once_with("script", selected, "create", "/fixture/hai proxy start", "/bin")
            (custom / "Contents/Info.plist").unlink()
            with patch.object(launcher, "run", side_effect=native_query), \
                 patch.object(launcher, "automation") as automate:
                registered = None
                with self.assertRaisesRegex(launcher.LaunchError, "Ghostty.app is missing"):
                    launcher.launch("script", str(root))
            automate.assert_not_called()


def smoke():
    script = SCRIPT
    name = f"HAI Proxy Fixture {os.getpid()}"
    with tempfile.TemporaryDirectory(prefix="hai ghostty fixture '") as directory:
        root = Path(directory)
        binary, marker, release = root / "hai", root / "started", root / "release"
        binary.write_text("#!/bin/sh # kernel comment fixture\nprintf '%s\\n' \"$*\" \"$PATH\" \"$$\" \"$(tty)\" >> "
                          + shlex.quote(str(marker)) + "\nprintf 'Owned HAI fixture; no real HAI invoked.\\n'\n"
                          + "remaining=300; while [ ! -f " + shlex.quote(str(release))
                          + " ] && [ \"$remaining\" -gt 0 ]; do remaining=$((remaining - 1)); sleep 0.1; done\nexit 17\n")
        binary.chmod(0o700)
        actual_automation = launcher.automation
        application, _ = launcher.ghostty_status("")
        literal = '"' + application.replace("\\", "\\\\").replace('"', '\\"') + '"'
        def apple(script_path, application, operation, *args):
            def fixture_run(argv):
                argv = [name if arg == "HAI Proxy" else arg for arg in argv]
                return subprocess.run(argv, text=True, capture_output=True, timeout=20)
            with patch.object(launcher, "run", side_effect=fixture_run):
                return actual_automation(script_path, application, operation, *args)
        def fixture_rows():
            if not marker.exists():
                return {}
            details = marker.read_text().splitlines()
            snapshot = apple(script, application, "snapshot")
            owned = snapshot.splitlines()[1:]
            if not owned:
                return {}
            _, terminal_pid, _ = owned[0].split("\t")
            metadata = subprocess.run(["/bin/ps", "-p", details[2] + "," + terminal_pid, "-o", "pid=,ppid=,tty="],
                                      text=True, capture_output=True, timeout=5)
            rows = {}
            for row in metadata.stdout.splitlines():
                pid, parent, tty = row.split()
                identity = launcher.process_arguments(int(pid)) if pid == details[2] else None
                rows[int(pid)] = (int(parent), tty, identity)
            return rows
        def create_fixture_window(label):
            source = '''on run argv
                tell application id "com.mitchellh.ghostty"
                    set surfaceConfig to new surface configuration
                    set command of surfaceConfig to "/bin/sleep 1"
                    set wait after command of surfaceConfig to true
                    set w to new window with configuration surfaceConfig
                    set name override of selected tab of w to item 1 of argv
                    activate window w
                end tell
            end run'''.replace('application id "com.mitchellh.ghostty"', "application " + literal)
            result = subprocess.run(["/usr/bin/osascript", "-e", source, label], capture_output=True, text=True, timeout=20)
            assert result.returncode == 0, result.stderr
        try:
            with patch.object(launcher.Path, "home", return_value=root), \
                 patch.object(launcher, "automation", side_effect=apple), \
                 patch.object(launcher, "resolve_hai", return_value=(str(binary), "/usr/bin:/bin")), \
                 patch.object(launcher, "processes", side_effect=fixture_rows), \
                 patch.object(launcher, "inspect_outside"):
                create_fixture_window(name.lower())
                assert not apple(script, application, "snapshot").splitlines()[1:]
                launcher.main(script)
                deadline = time.monotonic() + 4
                while not marker.exists() and time.monotonic() < deadline:
                    time.sleep(0.1)
                details = marker.read_text().splitlines()
                assert details[:2] == ["proxy start", "/usr/bin:/bin"], details
                first = apple(script, application, "snapshot")
                owned = first.splitlines()[1:]
                assert len(owned) == 1, owned
                _, pid, tty = owned[0].split("\t")
                assert int(pid) > 0 and tty == details[3], (owned, details)
                actual = launcher.process_arguments(int(details[2]))
                assert actual.argv[1:] == [str(binary), "proxy", "start"], actual
                assert launcher.is_proxy(actual), actual
                assert launcher.owns_proxy([tuple(owned[0].split("\t"))], fixture_rows())
                create_fixture_window(name + " second window")
                before_repeat = apple(script, application, "snapshot")
                launcher.main(script)
                assert apple(script, application, "snapshot") == before_repeat
                assert marker.read_text().splitlines() == details
                release.touch()
                deadline = time.monotonic() + 5
                while subprocess.run(["/bin/ps", "-p", details[2]], capture_output=True, timeout=3).returncode == 0:
                    assert time.monotonic() < deadline, "Fixture process did not exit."
                    time.sleep(0.1)
                try:
                    launcher.main(script)
                except launcher.LaunchError as error:
                    assert "retained diagnostic" in str(error), error
                else:
                    raise AssertionError("The exited fixture must retain its failure tab, not restart.")
                assert marker.read_text().splitlines() == details
                assert len(apple(script, application, "snapshot").splitlines()[1:]) == 1
                print("Ghostty fixture: exact-case marker and full locked launcher create/focus/failed-tab verified; no real HAI inspected.")
        finally:
            release.touch()
            cleanup = '''on run argv
                tell application id "com.mitchellh.ghostty"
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
            cleanup = cleanup.replace('application id "com.mitchellh.ghostty"', "application " + literal)
            result = subprocess.run(["/usr/bin/osascript", "-e", cleanup, name], capture_output=True, text=True, timeout=20)
            if result.returncode:
                print("Fixture cleanup failed: " + result.stderr.strip(), file=sys.stderr)


if __name__ == "__main__":
    if "--ghostty-smoke" in sys.argv:
        smoke()
    else:
        unittest.main()

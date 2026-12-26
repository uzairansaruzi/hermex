"""Run with: python3 -m unittest discover -s scripts/tests -v"""

from contextlib import redirect_stdout
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "test-sim"
loader = importlib.machinery.SourceFileLoader("test_sim_runner", str(SCRIPT))
spec = importlib.util.spec_from_loader(loader.name, loader)
runner = importlib.util.module_from_spec(spec)
loader.exec_module(runner)


class SimulatorRunnerTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.home = Path(self.temporary.name)
        self.device = dict(name="iPhone 17", udid="SIM-A", state="Booted",
                           isAvailable=True, runtime="com.apple.CoreSimulator.SimRuntime.iOS-27-0")
        self.commands = []
        self.exit_code = 0
        self.failed = 0
        self.boot_failed = False
        self.hung_runs = 0
        self.stalled_runs = 0
        self.lost_launches = 0
        self.xcodebuild_timeout = False
        self.xcodebuild_runs = 0
        self.timeouts = []
        self.app_installed = True
        self.lookup_status = 0
        self.terminate_status = 3
        self.timeout_operation = None
        self.ran_tests = {"BotLiveActivityTests": ["testA()"], "X": ["testA()"]}
        # CI runs these on Linux, which has no hw.memsize; default to a large Mac.
        self.host_bytes = 32 * 1024 ** 3

    def fake_run(self, command, output, timeout, lock_fds=(), stalled=None):
        self.commands.append(command)
        self.timeouts.append(timeout)
        if command[:3] == ["xcrun", "simctl", self.timeout_operation]:
            raise subprocess.TimeoutExpired(command, timeout)
        if command[:4] == ["xcrun", "simctl", "list", "devices"]:
            output.write_text(json.dumps({"devices": {self.device["runtime"]: [self.device]}}))
        elif command[:3] == ["xcrun", "simctl", "bootstatus"]:
            return int(self.boot_failed)
        elif command[:3] == ["xcrun", "simctl", "shutdown"]:
            self.device["state"] = "Shutdown"
        elif command[:3] == ["xcrun", "simctl", "boot"]:
            self.device["state"] = "Booted"
        elif command[:3] == ["xcrun", "simctl", "get_app_container"]:
            return self.lookup_status if self.app_installed else 2
        elif command[:3] == ["xcrun", "simctl", "terminate"]:
            if not self.app_installed:
                raise subprocess.TimeoutExpired(command, timeout)
            return self.terminate_status
        elif command[0] == "sysctl":
            output.write_text("vm.swapusage: total = 2048.00M  used = 1024.00M\n")
        elif command[0] == "xcodebuild":
            Path(command[command.index("-resultBundlePath") + 1]).mkdir()
            output.write_text("test log\n")
            self.xcodebuild_runs += 1
            self.build_lock_fds = lock_fds
            if self.xcodebuild_timeout:
                raise subprocess.TimeoutExpired(command, timeout)
            if self.xcodebuild_runs <= self.stalled_runs:
                raise runner.HandshakeStall
            return 65 if self.is_hung_run() or self.is_lost_launch() else self.exit_code
        elif command[:5] == ["xcrun", "xcresulttool", "get", "test-results", "tests"]:
            suites = [dict(nodeType="Test Suite", name=suite, children=[
                dict(nodeType="Test Case", name=case, nodeIdentifier=suite + "/" + case)
                for case in cases]) for suite, cases in self.ran_tests.items()]
            output.write_text(json.dumps({"testNodes": [dict(nodeType="Test Plan", children=[
                dict(nodeType="Unit test bundle", name="HermesMobileTests", children=suites)])]}))
        elif command[:3] == ["xcrun", "xcresulttool", "get"]:
            if self.is_hung_run():
                summary = dict(passedTests=0, failedTests=1, skippedTests=0, testFailures=[
                    dict(failureText=runner.RUNNER_HANG + ".")])
            elif self.is_lost_launch():
                summary = dict(passedTests=0, failedTests=1, skippedTests=0, testFailures=[
                    dict(failureText=runner.LAUNCH_FAILURE + ". (Underlying Error: Simulator device failed to launch "
                                     "com.uzairansar.hermesmobile. No such process.)")])
            else:
                summary = dict(passedTests=5, failedTests=self.failed,
                               skippedTests=1, testFailures=[])
            output.write_text(json.dumps(summary))
        else:
            self.fail("Unexpected command: " + str(command))
        return 0

    def is_hung_run(self):
        return self.xcodebuild_runs <= self.hung_runs

    def is_lost_launch(self):
        return self.xcodebuild_runs <= self.lost_launches

    def invoke(self, checkout="one/hermex", extra=(), output=None):
        with patch.object(runner, "__file__", str(self.home / checkout / "scripts/test-sim")), \
                patch.object(runner.Path, "home", return_value=self.home), \
                patch.object(runner, "run", side_effect=self.fake_run), \
                patch.object(runner, "host_memory", return_value=self.host_bytes), \
                patch.object(sys, "argv", ["test-sim", "SIM-A", *extra]), \
                redirect_stdout(output or io.StringIO()):
            return runner.main()

    def test_serial_signed_build_and_focused_selection(self):
        self.assertEqual(self.invoke(extra=("--only", "HermesMobileTests/BotLiveActivityTests")), 0)
        command = next(c for c in self.commands if c[0] == "xcodebuild")
        self.assertIn("platform=iOS Simulator,id=SIM-A", command)
        self.assertEqual(command[command.index("-parallel-testing-enabled") + 1], "NO")
        self.assertEqual(command[command.index("-collect-test-diagnostics") + 1], "never")
        self.assertIn("-only-testing:HermesMobileTests/BotLiveActivityTests", command)
        self.assertFalse(any("CODE_SIGNING_ALLOWED" in c for c in command))
        self.assertNotIn("-retry-tests-on-failure", command)
        self.assertNotIn("-test-iterations", command)

    def test_running_app_is_terminated_before_tests(self):
        # The fake reports "not running"; the run must still pass.
        self.assertEqual(self.invoke(), 0)
        terminate = ["xcrun", "simctl", "terminate", "SIM-A", runner.APP_BUNDLE_ID]
        self.assertLess(self.commands.index(terminate),
                        next(i for i, c in enumerate(self.commands) if c[0] == "xcodebuild"))

    def test_absent_app_skips_termination_and_runs_tests(self):
        self.app_installed = False
        self.assertEqual(self.invoke(), 0, "An absent app must not prevent XCTest from running")
        self.assertFalse(any(c[:3] == ["xcrun", "simctl", "terminate"] for c in self.commands))
        self.assertEqual(self.xcodebuild_runs, 1)

    def test_lookup_error_stops_without_termination_or_tests(self):
        self.lookup_status = 1
        self.device["state"] = "Shutdown"
        self.assertEqual(self.invoke(), 2)
        self.assertFalse(any(c[:3] == ["xcrun", "simctl", "terminate"] for c in self.commands))
        self.assertEqual(self.xcodebuild_runs, 0)
        self.assertEqual(self.device["state"], "Booted", "Left up for sim-doctor")

    def test_preparation_uses_remaining_test_budget_after_lookup(self):
        now = [100.0]
        fake_run = self.fake_run

        def elapsed_lookup(command, output, timeout, lock_fds=(), stalled=None):
            status = fake_run(command, output, timeout, lock_fds)
            if command[:3] == ["xcrun", "simctl", "get_app_container"]:
                now[0] += 4
            return status

        with patch.object(runner.time, "monotonic", side_effect=lambda: now[0]), \
                patch.object(self, "fake_run", side_effect=elapsed_lookup):
            self.assertEqual(self.invoke(extra=("--test-timeout", "10")), 0)
        lookup = next(i for i, c in enumerate(self.commands)
                      if c[:3] == ["xcrun", "simctl", "get_app_container"])
        terminate = next(i for i, c in enumerate(self.commands)
                         if c[:3] == ["xcrun", "simctl", "terminate"])
        build = next(i for i, c in enumerate(self.commands) if c[0] == "xcodebuild")
        self.assertEqual(self.timeouts[lookup], 10)
        self.assertEqual(self.timeouts[terminate], 6)
        self.assertEqual(self.timeouts[build], 6)

    def test_installed_app_is_checked_then_terminated_on_the_assigned_device(self):
        self.terminate_status = 0
        with patch.object(runner, "APP_BUNDLE_ID", "com.example.hermex.local"):
            self.assertEqual(self.invoke(), 0)
        check = ["xcrun", "simctl", "get_app_container", "SIM-A", "com.example.hermex.local"]
        terminate = ["xcrun", "simctl", "terminate", "SIM-A", "com.example.hermex.local"]
        self.assertLess(self.commands.index(check), self.commands.index(terminate))
        self.assertLess(self.commands.index(terminate),
                        next(i for i, c in enumerate(self.commands) if c[0] == "xcodebuild"))

    def test_exhausted_lookup_budget_stops_before_termination_or_tests(self):
        for installed in (True, False):
            with self.subTest(installed=installed):
                self.app_installed = installed
                self.commands.clear()
                now = [100.0]
                fake_run = self.fake_run

                def exhausted_lookup(command, output, timeout, lock_fds=(), stalled=None):
                    status = fake_run(command, output, timeout, lock_fds)
                    if command[:3] == ["xcrun", "simctl", "get_app_container"]:
                        now[0] += 10
                    return status

                with patch.object(runner.time, "monotonic", side_effect=lambda: now[0]), \
                        patch.object(self, "fake_run", side_effect=exhausted_lookup):
                    self.assertEqual(self.invoke(extra=("--test-timeout", "10")), 124)
                self.assertFalse(any(c[:3] == ["xcrun", "simctl", "terminate"]
                                     for c in self.commands))
                self.assertEqual(self.xcodebuild_runs, 0)

    def test_installation_check_and_termination_are_bounded(self):
        for boot_timeout, expected in ((120, 25), (10, 10)):
            with self.subTest(boot_timeout=boot_timeout):
                self.commands.clear()
                self.timeouts.clear()
                self.assertEqual(self.invoke(extra=("--boot-timeout", str(boot_timeout))), 0)
                for operation in ("get_app_container", "terminate"):
                    index = next(i for i, c in enumerate(self.commands)
                                 if c[:3] == ["xcrun", "simctl", operation])
                    self.assertEqual(self.timeouts[index], expected)

    def test_installation_check_timeout_stops_without_termination_or_tests(self):
        self.timeout_operation = "get_app_container"
        self.device["state"] = "Shutdown"
        self.assertEqual(self.invoke(), 124)
        self.assertFalse(any(c[:3] == ["xcrun", "simctl", "terminate"] for c in self.commands))
        self.assertEqual(self.xcodebuild_runs, 0)
        self.assertEqual(self.device["state"], "Booted", "Left up for sim-doctor")

    def test_installed_app_termination_timeout_stops_without_tests(self):
        self.timeout_operation = "terminate"
        self.assertEqual(self.invoke(), 124)
        self.assertEqual(self.xcodebuild_runs, 0)

    def test_same_basename_worktrees_have_distinct_build_directories(self):
        self.assertEqual(self.invoke("one/hermex"), 0)
        self.assertEqual(self.invoke("two/hermex"), 0)
        paths = [c[c.index("-derivedDataPath") + 1] for c in self.commands if c[0] == "xcodebuild"]
        self.assertNotEqual(paths[0], paths[1])

    def test_builds_where_xcodebuildmcp_builds(self):
        config = (SCRIPT.parents[1] / ".xcodebuildmcp/config.yaml").read_text()
        shared = next(line.split(":", 1)[1].strip().strip('"') for line in config.splitlines()
                      if line.strip().startswith("derivedDataPath:"))
        self.assertEqual(self.invoke(), 0)
        command = next(c for c in self.commands if c[0] == "xcodebuild")
        self.assertEqual(Path(command[command.index("-derivedDataPath") + 1]),
                         (self.home / "one/hermex").resolve() / shared)

    def test_ambiguous_names_require_udid(self):
        second = dict(self.device, udid="SIM-B")
        with self.assertRaisesRegex(runner.RunnerError, "Ambiguous"):
            runner.select_device([self.device, second], "iPhone 17")
        self.assertEqual(runner.select_device([self.device, second], "SIM-B"), second)

    def assigned(self, checkout, entries):
        root = self.home / checkout
        root.mkdir(exist_ok=True)
        return runner.assign(entries, root, self.home / "locks", f"PID 1: {root} (--assign)")["udid"]

    def simulator(self, udid, model, runtime, **changes):
        prefix = "com.apple.CoreSimulator."
        return dict(dict(name=model.replace("-", " "), udid=udid, state="Shutdown", isAvailable=True,
                         deviceTypeIdentifier=prefix + "SimDeviceType." + model,
                         runtime=prefix + "SimRuntime." + runtime), **changes)

    def test_assign_gives_each_checkout_its_own_idle_iphone_on_the_preferred_runtime(self):
        entries = [
            self.simulator("OLD", "iPhone-17e", "iOS-27-2"),
            self.simulator("NEWER", "iPhone-17e", "iOS-27-4"),
            self.simulator("DUO", "iPhone-Duo", "iOS-27-3"),
            self.simulator("IPAD", "iPad-A16", "iOS-27-3"),
            self.simulator("CUSTOM", "iPhone-17", "iOS-27-3", name="Screenshots"),
            self.simulator("BOOTED", "iPhone-18-Pro", "iOS-27-3", state="Booted"),
            self.simulator("LOCKED", "iPhone-Air", "iOS-27-3"),
            self.simulator("SAME-NAME", "iPhone-17e", "iOS-27-3"),
        ]
        with runner.lock(self.home / "locks/LOCKED.lock", "a run in progress"):
            self.assertEqual(self.assigned("one", entries), "SAME-NAME")
            self.assertEqual(self.assigned("two", entries), "NEWER", "Falls back to the newest other runtime")
            self.assertEqual(self.assigned("one", entries), "SAME-NAME", "A checkout keeps its simulator")
            self.assertEqual(self.assigned("three", entries), "OLD")
            with self.assertRaises(runner.RunnerError):
                self.assigned("four", entries)

    def test_assign_respects_an_explicit_udid_until_its_checkout_goes_quiet(self):
        entries = [self.simulator("SIM-A", "iPhone-17", "iOS-27-2"),
                   self.simulator("SIM-B", "iPhone-17", "iOS-27-3")]
        explicit = self.home / "one"
        claim = self.home / "locks/SIM-B.lock"
        explicit.mkdir()
        with runner.lock(claim, f"PID 1: {explicit} (SIM-B)"):
            pass
        self.assertEqual(self.assigned("two", entries), "SIM-A")
        ipad = self.simulator("IPAD", "iPad-A16", "iOS-27-3")
        with runner.lock(self.home / "locks/IPAD.lock", f"PID 1: {explicit} (IPAD)"):
            pass
        self.assertEqual(self.assigned("one", [ipad, *entries]), "SIM-B", "An iPad run keeps the assigned iPhone")
        a_minute_ago = runner.time.time() - 60
        os.utime(claim, (a_minute_ago, a_minute_ago))
        with runner.lock(self.home / "locks/SIM-A.lock", f"PID 1: {explicit} (SIM-A)"):
            pass
        self.assertEqual(self.assigned("one", entries), "SIM-A", "The latest explicit iPhone wins")
        self.assertEqual(self.assigned("three", entries), "SIM-B", "Switching devices frees the first")
        claim = self.home / "locks/SIM-A.lock"
        idle = runner.time.time() - runner.CLAIM_SECONDS - 60
        os.utime(claim, (idle, idle))
        self.assertEqual(self.assigned("four", entries), "SIM-A")

    def test_boot_failure_does_not_start_tests_or_retry(self):
        self.boot_failed = True
        self.assertEqual(self.invoke(), 2)
        self.assertFalse(any(c[0] == "xcodebuild" for c in self.commands))
        self.assertEqual(sum(c[:3] == ["xcrun", "simctl", "bootstatus"] for c in self.commands), 1)

    def test_run_leaves_the_simulator_the_way_it_found_it(self):
        for state, extra, failed, expected in (("Shutdown", (), 0, "Shutdown"),
                                               ("Shutdown", (), 1, "Shutdown"),
                                               ("Booted", (), 0, "Booted"),
                                               ("Shutdown", ("--keep-booted",), 0, "Booted")):
            with self.subTest(state=state, extra=extra, failed=failed):
                self.device["state"] = state
                self.exit_code, self.failed = (65, 1) if failed else (0, 0)
                self.assertEqual(self.invoke(extra=extra), failed)
                self.assertEqual(self.device["state"], expected)

    def test_failed_shutdown_keeps_the_test_result(self):
        self.device["state"] = "Shutdown"
        self.timeout_operation = "shutdown"
        self.assertEqual(self.invoke(), 0)

    def test_test_failure_is_returned_without_retry(self):
        self.exit_code = 65
        self.failed = 1
        self.assertEqual(self.invoke(), 1)
        self.assertEqual(sum(c[0] == "xcodebuild" for c in self.commands), 1)

    def test_runner_hang_is_retried_once_with_its_own_result_bundle(self):
        self.hung_runs = 1
        self.assertEqual(self.invoke(), 0)
        runs = [i for i, c in enumerate(self.commands) if c[0] == "xcodebuild"]
        self.assertEqual(len(runs), 2)
        results = [self.commands[i][self.commands[i].index("-resultBundlePath") + 1] for i in runs]
        self.assertNotEqual(results[0], results[1])
        terminate = ["xcrun", "simctl", "terminate", "SIM-A", runner.APP_BUNDLE_ID]
        self.assertEqual(self.commands[runs[1] - 1], terminate)

    def test_runner_hang_reboots_only_the_assigned_simulator_before_the_retry(self):
        self.hung_runs = 1
        self.assertEqual(self.invoke(), 0)
        runs = [i for i, c in enumerate(self.commands) if c[0] == "xcodebuild"]
        between = self.commands[runs[0] + 1:runs[1]]
        shutdown = between.index(["xcrun", "simctl", "shutdown", "SIM-A"])
        # Boot follows shutdown directly, under one boot-lock hold.
        self.assertEqual(between[shutdown + 1], ["xcrun", "simctl", "boot", "SIM-A"])
        self.assertIn(["xcrun", "simctl", "bootstatus", "SIM-A", "-b"], between)

    def test_reboot_before_the_retry_stays_inside_the_test_deadline(self):
        self.hung_runs = 1
        self.assertEqual(self.invoke(extra=("--test-timeout", "10")), 0)
        shutdown = self.commands.index(["xcrun", "simctl", "shutdown", "SIM-A"])
        self.assertLessEqual(self.timeouts[shutdown], 10)

    def test_repeat_runs_iterations_in_one_launch_until_failure(self):
        self.assertEqual(self.invoke(extra=("--only", "HermesMobileTests/X", "--repeat", "20")), 0)
        runs = [c for c in self.commands if c[0] == "xcodebuild"]
        self.assertEqual(len(runs), 1)
        self.assertEqual(runs[0][runs[0].index("-test-iterations") + 1], "20")
        self.assertIn("-run-tests-until-failure", runs[0])

    def test_terminate_gives_up_well_before_the_boot_timeout(self):
        self.assertEqual(self.invoke(), 0)
        terminate = next(i for i, c in enumerate(self.commands) if c[:3] == ["xcrun", "simctl", "terminate"])
        self.assertEqual(self.timeouts[terminate], runner.TERMINATE_TIMEOUT)

    def test_repeated_runner_hang_stops_after_one_retry(self):
        self.hung_runs = 2
        self.device["state"] = "Shutdown"
        self.assertEqual(self.invoke(), 1)
        self.assertEqual(sum(c[0] == "xcodebuild" for c in self.commands), 2)
        self.assertEqual(self.device["state"], "Booted", "Left up for sim-doctor")

    def test_a_lost_app_launch_is_retried_once_without_a_reboot(self):
        for lost, expected in ((1, 0), (2, 1)):
            with self.subTest(lost=lost):
                self.lost_launches, self.xcodebuild_runs, self.commands = lost, 0, []
                self.assertEqual(self.invoke(), expected)
                self.assertEqual(sum(c[0] == "xcodebuild" for c in self.commands), 2)
                self.assertNotIn(["xcrun", "simctl", "shutdown", "SIM-A"], self.commands)

    def test_silent_handshake_retries_without_waiting_for_xcodebuild(self):
        self.stalled_runs = 1
        self.assertEqual(self.invoke(), 0)
        self.assertEqual(sum(c[0] == "xcodebuild" for c in self.commands), 2)

    def test_handshake_watch_fires_only_on_a_silent_test_launch(self):
        log = self.home / "test.log"
        old = runner.time.time() - runner.HANDSHAKE_SILENCE - 1
        launched = ("CodeSign /w/HermesMobile.app (in target 'HermesMobile' from project 'HermesMobile')\n\n"
                    "PruneExplicitPrecompiledModules /w/.build/DerivedData/SDKExplicitPrecompiledModules\n\n")
        for text, mtime, expected in ((launched, old, True),
                                      ("quiet compile step\n", old, False),
                                      (launched + "Test Suite 'Selected tests' started\n", old, False),
                                      (launched, None, False)):
            with self.subTest(text=text, silent=mtime is not None):
                log.write_text(text)
                if mtime is not None:
                    os.utime(log, (mtime, mtime))
                self.assertEqual(runner.handshake_watch()(log), expected)

    def test_small_host_always_shuts_its_simulator_down(self):
        self.host_bytes = 16 * 1024 ** 3
        for case, extra, expected in (("already booted", (), "Shutdown"),
                                      ("hung twice", (), "Shutdown"),
                                      ("timed out", (), "Shutdown"),
                                      ("never became ready", (), "Shutdown"),
                                      ("keep booted", ("--keep-booted",), "Booted")):
            with self.subTest(case=case):
                self.device["state"] = "Shutdown" if case == "never became ready" else "Booted"
                self.xcodebuild_runs = 0
                self.hung_runs = 2 if case == "hung twice" else 0
                self.xcodebuild_timeout = case == "timed out"
                self.timeout_operation = "bootstatus" if case == "never became ready" else None
                self.invoke(extra=extra)
                self.assertEqual(self.device["state"], expected)

    def test_a_selection_that_ran_no_tests_is_not_a_pass(self):
        # BotPendingRequestTests.swift holds BotPendingRequestParsingTests, so the file
        # name selects nothing while the other selection still passes.
        selection = ("--only", "HermesMobileTests/BotLiveActivityTests",
                     "--only", "HermesMobileTests/BotPendingRequestTests")
        output = io.StringIO()
        code = self.invoke(extra=selection, output=output)
        self.assertEqual(code, 2)
        self.assertIn("HermesMobileTests/BotPendingRequestTests", output.getvalue())
        for selected in ("HermesMobileTests", "HermesMobileTests/BotLiveActivityTests",
                         "HermesMobileTests/BotLiveActivityTests/testA",
                         "HermesMobileTests/BotLiveActivityTests/testA()"):
            with self.subTest(selected=selected):
                self.assertEqual(self.invoke(extra=("--only", selected)), 0)

    def test_failed_results_cannot_be_reported_as_success(self):
        self.failed = 1
        self.assertEqual(self.invoke(), 2)

    def test_simulator_locks_allow_other_devices_and_release_after_failure(self):
        first, second = self.home / "SIM-A.lock", self.home / "SIM-B.lock"
        with self.assertRaisesRegex(RuntimeError, "simulated failure"):
            with runner.lock(first, "first worktree"):
                with self.assertRaisesRegex(runner.RunnerError, "first worktree"):
                    with runner.lock(first, "second worktree"):
                        self.fail("Two owners entered the same simulator")
                with runner.lock(second, "second worktree"):
                    raise RuntimeError("simulated failure")
        with runner.lock(first, "next run"), runner.lock(second, "next run"):
            pass

    def test_small_host_runs_one_build_at_a_time_across_devices(self):
        held = self.home / "Library/Caches/HermexSimulatorLocks/host-build.lock"
        with runner.lock(held, "another device's run"), patch.object(runner, "HOST_LOCK_WAIT", 0):
            self.host_bytes = 16 * 1024 ** 3
            self.assertNotEqual(self.invoke(), 0)
            self.assertEqual(self.xcodebuild_runs, 0)
            self.host_bytes = 32 * 1024 ** 3
            self.assertEqual(self.invoke(), 0)
            self.assertEqual(len(self.build_lock_fds), 2, "A large Mac skips the host lock")
        self.host_bytes = 16 * 1024 ** 3
        self.assertEqual(self.invoke(), 0)
        self.assertEqual(len(self.build_lock_fds), 3, "The build holds the host lock once it is free")

    def test_child_keeps_lock_until_it_exits(self):
        path = self.home / "SIM-A.lock"
        with runner.lock(path, "active child") as fd:
            child = subprocess.Popen([sys.executable, "-c", "import sys; sys.stdin.read()"],
                                     stdin=subprocess.PIPE, pass_fds=(fd,))
        try:
            with self.assertRaises(runner.RunnerError):
                with runner.lock(path, "competitor"):
                    self.fail("Inherited lock released early")
        finally:
            child.communicate(timeout=5)
        with runner.lock(path, "after child exit"):
            pass

    def test_timeout_stops_the_spawned_process(self):
        with patch.object(runner.subprocess, "Popen", wraps=subprocess.Popen) as spawn:
            with self.assertRaises(subprocess.TimeoutExpired):
                runner.run([sys.executable, "-c", "import signal; signal.pause()"],
                           self.home / "timeout.log", timeout=0.1)
            self.assertEqual(spawn.call_count, 1)
        # run() reaps its child before propagating the timeout.

    def check_descendant_cleanup(self, interruption):
        path = self.home / "descendant.lock"
        read_fd, write_fd = os.pipe()
        spawned = []
        original_popen = subprocess.Popen
        unrelated = original_popen([sys.executable, "-c", "import sys; sys.stdin.read()"],
                                   stdin=subprocess.PIPE)
        # Only the grandchild announces readiness, after inheriting the lock
        # and installing SIGTERM resistance. EOF proves all pipe owners exited.
        command = [sys.executable, "-c", """
import os, signal, sys
if os.fork() == 0:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    os.write(int(sys.argv[1]), b'R')
while True:
    signal.pause()
""", str(write_fd)]

        def spawn(*args, **kwargs):
            process = original_popen(*args, **kwargs)
            spawned.append(process)
            original_wait = process.wait
            os.close(write_fd)

            def wait_for_ready(timeout=None):
                process.wait = original_wait
                self.assertTrue(select.select([read_fd], [], [], 5)[0], "Child did not start")
                self.assertEqual(os.read(read_fd, 1), b"R")
                raise interruption

            process.wait = wait_for_ready
            return process

        try:
            with runner.lock(path, "test hierarchy") as lock_fd:
                with patch.object(runner.subprocess, "Popen", side_effect=spawn):
                    with self.assertRaises(type(interruption)):
                        runner.run(command, self.home / "descendant.log", 30,
                                   lock_fds=(lock_fd, write_fd))
            self.assertTrue(select.select([read_fd], [], [], 5)[0], "Descendant survived cleanup")
            self.assertEqual(os.read(read_fd, 1), b"")
            with runner.lock(path, "next test run"):
                pass
            self.assertIsNotNone(spawned[0].returncode)
            self.assertIsNone(unrelated.poll(), "Cleanup touched an unrelated job")
        finally:
            for process in spawned:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
            if not spawned:
                os.close(write_fd)
            os.close(read_fd)
            unrelated.communicate(timeout=5)

    def test_timeout_stops_descendants_and_releases_their_lock(self):
        self.check_descendant_cleanup(subprocess.TimeoutExpired("test process", 30))

    def test_interruption_stops_descendants_and_releases_their_lock(self):
        self.check_descendant_cleanup(KeyboardInterrupt())

    def test_prunes_old_run_directories_keeping_newest_ten(self):
        root = (self.home / "one/hermex").resolve()
        key = runner.hashlib.sha256(str(root).encode()).hexdigest()[:16]
        runs = self.home / "Library/Developer/Xcode/DerivedData" / ("hermex-tests-" + key) / "runs"
        runs.mkdir(parents=True)
        existing = [f"202601{day:02d}-120000-old" for day in range(1, 13)]
        for name in existing:
            (runs / name).mkdir()
        self.assertEqual(self.invoke(), 0)
        remaining = sorted(entry.name for entry in runs.iterdir() if entry.is_dir())
        self.assertEqual(len(remaining), runner.KEEP_RUNS)
        for dropped in existing[:3]:
            self.assertNotIn(dropped, remaining)
        for kept in existing[3:]:
            self.assertIn(kept, remaining)


if __name__ == "__main__":
    unittest.main()

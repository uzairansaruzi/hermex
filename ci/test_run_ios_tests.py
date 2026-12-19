import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import report_test_results as report
import run_ios_tests as runner


class RunIOSTestsUnitTests(unittest.TestCase):
    def test_infra_retry_reason_distinguishes_infra_from_real_test_failures(self):
        self.assertIsNone(
            runner.infra_retry_reason(0, None, "Lost connection to testmanagerd")
        )
        self.assertIsNone(runner.infra_retry_reason(124, "budget", ""))
        self.assertIsNone(
            runner.infra_retry_reason(
                65,
                "idle",
                "Test Case '-[Foo testBar]' failed (180.0s).\nLost connection to testmanagerd\n",
            )
        )
        self.assertIsNone(
            runner.infra_retry_reason(
                65,
                None,
                "Executed 10 tests, with 1 failure (0 unexpected)",
            )
        )
        self.assertIsNotNone(
            runner.infra_retry_reason(124, "idle", "Writing result bundle\n")
        )
        lockdown = 'unable to connect to "com.apple.instruments.deviceservice.lockdown" - timed out'
        self.assertIn("lockdown", runner.infra_retry_reason(65, None, lockdown))
        hung = "The test runner hung before establishing connection.\n"
        self.assertIn("test runner hung", runner.infra_retry_reason(65, None, hung).lower())

    def test_run_attempt_keeps_progressing_process_alive_and_logs_stall_to_report_log(self):
        with tempfile.TemporaryDirectory() as directory:
            logs = Path(directory)
            test_log = logs / "tests.log"
            progress = (
                "import os, time\n"
                "assert os.environ.get('NSUnbufferedIO') == 'YES'\n"
                "print(\"Test Suite 'All tests' started at 2026-12-18\", flush=True)\n"
                "for i in range(4):\n"
                "    print(f'step {i}', flush=True)\n"
                "    time.sleep(0.12)\n"
            )
            result = runner.run_attempt(
                [sys.executable, "-c", progress],
                test_log,
                time.monotonic() + 10,
                idle_timeout=0.35,
            )
            self.assertEqual((result.exit_code, result.stall), (0, None))
            self.assertIn("step 3", test_log.read_text(encoding="utf-8"))

            test_log.write_text("", encoding="utf-8")
            stall_cmd = [
                sys.executable,
                "-c",
                "import time; print('Writing result bundle', flush=True); time.sleep(30)",
            ]
            stalled = runner.run_attempt(
                stall_cmd,
                test_log,
                time.monotonic() + 10,
                idle_timeout=0.25,
            )
            self.assertEqual((stalled.exit_code, stalled.stall), (124, "idle"))
            self.assertIn(
                "STALL: no output",
                report.render({"TEST_OUTCOME": "failure"}, logs),
            )

            test_log.write_text("", encoding="utf-8")
            eof_stall_cmd = [
                sys.executable,
                "-c",
                "import os, time; os.close(1); os.close(2); time.sleep(30)",
            ]
            eof_stalled = runner.run_attempt(
                eof_stall_cmd,
                test_log,
                time.monotonic() + 10,
                idle_timeout=0.25,
            )
            self.assertEqual((eof_stalled.exit_code, eof_stalled.stall), (124, "idle"))

    def test_run_attempt_kills_process_group_on_descendant_and_output_error(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            pid_file = tmp / "child.pid"
            spawn = (
                "import subprocess, sys\n"
                "p = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)'])\n"
                f"open({str(pid_file)!r}, 'w').write(str(p.pid))\n"
            )
            result = runner.run_attempt(
                [sys.executable, "-c", spawn],
                tmp / "t1.log",
                time.monotonic() + 10,
                idle_timeout=5,
            )
            self.assertEqual((result.exit_code, result.stall), (0, None))
            with self.assertRaises(ProcessLookupError):
                os.kill(int(pid_file.read_text(encoding="utf-8")), 0)

            pid_file2 = tmp / "proc.pid"
            long_cmd = (
                "import os, time\n"
                f"open({str(pid_file2)!r}, 'w').write(str(os.getpid()))\n"
                "print('hi', flush=True)\n"
                "time.sleep(30)\n"
            )
            with patch.object(sys.stdout, "write", side_effect=BrokenPipeError("broken stdout")):
                with self.assertRaises(BrokenPipeError):
                    runner.run_attempt(
                        [sys.executable, "-c", long_cmd],
                        tmp / "t2.log",
                        time.monotonic() + 10,
                        idle_timeout=5,
                    )
            with self.assertRaises(ProcessLookupError):
                os.kill(int(pid_file2.read_text(encoding="utf-8")), 0)

    def test_shutdown_simulator_waits_for_state_and_falls_back_to_shutdown_all_and_erase(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            shutdown_json = json.dumps({"devices": {"iOS": [{"udid": "U1", "state": "Shutdown"}]}})
            booted_json = json.dumps({"devices": {"iOS": [{"udid": "U1", "state": "Booted"}]}})

            states = [
                subprocess.CompletedProcess([], 0, booted_json, ""),
                subprocess.CompletedProcess([], 0, shutdown_json, ""),
            ]
            with (
                patch.object(runner, "run_bounded", return_value=149),
                patch.object(subprocess, "run", side_effect=states),
            ):
                self.assertTrue(runner.shutdown_simulator("U1", tmp / "s1.log", wait_timeout=0))

            commands = []

            def fake_bounded(cmd, _log_path, _timeout):
                commands.append(cmd)
                if cmd == ["xcrun", "simctl", "shutdown", "U1"]:
                    raise subprocess.TimeoutExpired(cmd, 1)
                return 0

            with (
                patch.object(runner, "run_bounded", side_effect=fake_bounded),
                patch.object(runner, "simulator_state", return_value="Shutting Down"),
            ):
                self.assertTrue(
                    runner.shutdown_simulator(
                        "U1",
                        tmp / "s2.log",
                        wait_timeout=0,
                        erase_on_fallback=True,
                    )
                )
            self.assertEqual(
                commands,
                [
                    ["xcrun", "simctl", "shutdown", "U1"],
                    ["xcrun", "simctl", "shutdown", "all"],
                    ["xcrun", "simctl", "erase", "U1"],
                ],
            )

            with (
                patch.object(
                    runner,
                    "run_bounded",
                    side_effect=subprocess.TimeoutExpired("simctl", 1),
                ),
                patch.object(runner, "simulator_state", return_value="Booted"),
            ):
                self.assertFalse(runner.shutdown_simulator("U1", tmp / "s3.log", wait_timeout=0))

            with (
                patch.object(runner, "run_bounded") as mock_bounded,
                patch.object(runner, "simulator_state", return_value="Booted"),
            ):
                self.assertFalse(
                    runner.shutdown_simulator(
                        "U1",
                        tmp / "s4.log",
                        deadline=time.monotonic() - 1,
                    )
                )
                mock_bounded.assert_not_called()

            env = {
                "PROJECT_PATH": "P",
                "SCHEME": "S",
                "DERIVED_DATA_PATH": str(tmp),
                "SIMULATOR_UDID": "U1",
                "CI_LOG_DIR": str(tmp / "logs"),
                "RESULT_BUNDLE_PATH": str(tmp / "R.xcresult"),
            }
            with (
                patch.object(runner, "boot_simulator", return_value=3),
                patch.object(
                    runner,
                    "run_attempt",
                    return_value=runner.AttemptResult(0, None, 10, 20),
                ),
                patch.object(runner, "shutdown_simulator", return_value=False),
            ):
                self.assertEqual(runner.main(env), 1)
            self.assertIn(
                "failed to shut down",
                (tmp / "logs" / "tests.log").read_text(encoding="utf-8"),
            )

    def test_main_retries_once_even_if_pre_retry_shutdown_fails_and_skips_retry_on_test_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            products = tmp / "dd" / "Build" / "Products"
            products.mkdir(parents=True)
            xctestrun = products / "HermesMobile.xctestrun"
            xctestrun.write_text("plist", encoding="utf-8")
            env = {
                "PROJECT_PATH": "HermesMobile.xcodeproj",
                "SCHEME": "HermesMobile",
                "DERIVED_DATA_PATH": str(tmp / "dd"),
                "SIMULATOR_UDID": "UDID-1",
                "CI_LOG_DIR": str(tmp / "logs"),
                "RESULT_BUNDLE_PATH": str(tmp / "R.xcresult"),
                "GITHUB_STEP_SUMMARY": str(tmp / "summary.md"),
            }
            cmd = runner.build_command(env, "UDID-1", tmp / "R.xcresult")
            self.assertIn("-xctestrun", cmd)
            self.assertIn(str(xctestrun), cmd)
            self.assertIn("-enableCodeCoverage", cmd)

            attempts = [
                runner.AttemptResult(124, "idle", 360, 0),
                runner.AttemptResult(0, None, 20, 120),
            ]

            def fake_run(_cmd, log_path, *_args, **_kwargs):
                result = attempts.pop(0)
                with log_path.open("a", encoding="utf-8") as log:
                    if result.stall:
                        log.write("STALL: no output\n")
                    else:
                        log.write("Test Suite 'All tests' passed.\n")
                return result

            shutdown_results = [False, True]
            with (
                patch.object(runner, "boot_simulator", return_value=4) as mock_boot,
                patch.object(runner, "run_attempt", side_effect=fake_run),
                patch.object(
                    runner,
                    "shutdown_simulator",
                    side_effect=shutdown_results,
                ) as mock_shutdown,
            ):
                self.assertEqual(runner.main(env), 0)
            self.assertEqual((mock_boot.call_count, mock_shutdown.call_count), (2, 2))
            self.assertIn(
                "INFRA RETRY:",
                (tmp / "logs" / "tests-attempt1.log").read_text(encoding="utf-8"),
            )
            self.assertIn(
                "INFRA RETRY:",
                (tmp / "logs" / "tests.log").read_text(encoding="utf-8"),
            )

            def fake_test_failure(_cmd, log_path, *_args, **_kwargs):
                log_path.write_text("Test Case '-[A testB]' failed (0.1s).\n", encoding="utf-8")
                return runner.AttemptResult(65, None, 15, 30)

            with (
                patch.object(runner, "boot_simulator", return_value=2) as mock_boot2,
                patch.object(runner, "run_attempt", side_effect=fake_test_failure) as mock_run2,
                patch.object(runner, "shutdown_simulator", return_value=True),
            ):
                self.assertEqual(runner.main(env), 65)
            self.assertEqual((mock_boot2.call_count, mock_run2.call_count), (1, 1))


if __name__ == "__main__":
    unittest.main()

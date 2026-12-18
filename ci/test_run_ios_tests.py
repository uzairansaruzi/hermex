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
        self.assertIsNone(runner.infra_retry_reason(0, None, "Lost connection to testmanagerd"))
        self.assertIsNone(runner.infra_retry_reason(124, "budget", ""))
        self.assertIsNone(runner.infra_retry_reason(65, "idle", "Test Case '-[Foo testBar]' failed (180.0s).\nLost connection to testmanagerd\n"))
        self.assertIsNone(runner.infra_retry_reason(65, None, "Executed 10 tests, with 1 failure (0 unexpected)"))
        self.assertIsNotNone(runner.infra_retry_reason(124, "idle", "Writing result bundle\n"))
        self.assertIn("lockdown", runner.infra_retry_reason(65, None, 'unable to connect to "com.apple.instruments.deviceservice.lockdown" - timed out'))
        self.assertIn("test runner hung", runner.infra_retry_reason(65, None, "The test runner hung before establishing connection.\n").lower())

    def test_run_attempt_keeps_progressing_process_alive_and_logs_stall_to_report_log(self):
        with tempfile.TemporaryDirectory() as directory:
            logs = Path(directory)
            test_log = logs / "tests.log"
            progress = "import os, time\nassert os.environ.get('NSUnbufferedIO') == 'YES'\nfor i in range(4):\n    print(f'step {i}', flush=True); time.sleep(0.12)\n"
            self.assertEqual(runner.run_attempt([sys.executable, "-c", progress], test_log, time.monotonic() + 10, idle_timeout=0.35), (0, None))
            self.assertIn("step 3", test_log.read_text(encoding="utf-8"))

            test_log.write_text("", encoding="utf-8")
            stall_cmd = [sys.executable, "-c", "import time; print('Writing result bundle', flush=True); time.sleep(30)"]
            self.assertEqual(runner.run_attempt(stall_cmd, test_log, time.monotonic() + 10, idle_timeout=0.25), (124, "idle"))
            self.assertIn("STALL: no output", report.render({"TEST_OUTCOME": "failure"}, logs))

    def test_run_attempt_kills_process_group_on_descendant_and_output_error(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            pid_file = tmp / "child.pid"
            spawn = f"import subprocess, sys\np = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)'])\nopen({str(pid_file)!r}, 'w').write(str(p.pid))\n"
            self.assertEqual(runner.run_attempt([sys.executable, "-c", spawn], tmp / "t1.log", time.monotonic() + 10, idle_timeout=5), (0, None))
            with self.assertRaises(ProcessLookupError):
                os.kill(int(pid_file.read_text(encoding="utf-8")), 0)

            pid_file2 = tmp / "proc.pid"
            long_cmd = f"import os, time\nopen({str(pid_file2)!r}, 'w').write(str(os.getpid()))\nprint('hi', flush=True); time.sleep(30)\n"
            with patch.object(sys.stdout, "write", side_effect=BrokenPipeError("broken stdout")):
                with self.assertRaises(BrokenPipeError):
                    runner.run_attempt([sys.executable, "-c", long_cmd], tmp / "t2.log", time.monotonic() + 10, idle_timeout=5)
            with self.assertRaises(ProcessLookupError):
                os.kill(int(pid_file2.read_text(encoding="utf-8")), 0)

    def test_shutdown_simulator_checks_state_and_main_fails_on_unrecoverable_shutdown(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            shutdown_json = json.dumps({"devices": {"iOS": [{"udid": "U1", "state": "Shutdown"}]}})
            booted_json = json.dumps({"devices": {"iOS": [{"udid": "U1", "state": "Booted"}]}})
            with patch.object(runner, "run_bounded", return_value=149), patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0, shutdown_json, "")):
                self.assertTrue(runner.shutdown_simulator("U1", tmp / "s1.log"))
            with patch.object(runner, "run_bounded", side_effect=subprocess.TimeoutExpired("simctl", 1)), patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0, booted_json, "")):
                self.assertFalse(runner.shutdown_simulator("U1", tmp / "s2.log"))

            env = {"PROJECT_PATH": "P", "SCHEME": "S", "DERIVED_DATA_PATH": str(tmp), "SIMULATOR_UDID": "U1", "CI_LOG_DIR": str(tmp / "logs"), "RESULT_BUNDLE_PATH": str(tmp / "R.xcresult")}
            with patch.object(runner, "boot_simulator", return_value=3), patch.object(runner, "run_attempt", return_value=(0, None)), patch.object(runner, "shutdown_simulator", return_value=False):
                self.assertEqual(runner.main(env), 1)
            self.assertIn("failed to shut down", (tmp / "logs" / "tests.log").read_text(encoding="utf-8"))

    def test_main_retries_once_preserving_diag_uses_xctestrun_and_skips_retry_on_test_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            products = tmp / "dd" / "Build" / "Products"
            products.mkdir(parents=True)
            xctestrun = products / "HermesMobile.xctestrun"
            xctestrun.write_text("plist", encoding="utf-8")
            env = {
                "PROJECT_PATH": "HermesMobile.xcodeproj", "SCHEME": "HermesMobile", "DERIVED_DATA_PATH": str(tmp / "dd"),
                "SIMULATOR_UDID": "UDID-1", "CI_LOG_DIR": str(tmp / "logs"), "RESULT_BUNDLE_PATH": str(tmp / "R.xcresult"),
                "GITHUB_STEP_SUMMARY": str(tmp / "summary.md"),
            }
            cmd = runner.build_command(env, "UDID-1", tmp / "R.xcresult")
            self.assertIn("-xctestrun", cmd)
            self.assertIn(str(xctestrun), cmd)
            self.assertIn("-enableCodeCoverage", cmd)

            attempts = [(124, "idle"), (65, None)]
            def fake_run(_cmd, log_path, *_a, **_k):
                code, stall = attempts.pop(0)
                with log_path.open("a", encoding="utf-8") as log:
                    log.write("STALL: no output\n" if stall else "Test Case '-[Foo testBar]' failed (1.0 seconds).\n")
                return code, stall

            with patch.object(runner, "boot_simulator", return_value=4) as mock_boot, patch.object(runner, "run_attempt", side_effect=fake_run), patch.object(runner, "shutdown_simulator", return_value=True) as mock_shutdown:
                self.assertEqual(runner.main(env), 65)
            self.assertEqual((mock_boot.call_count, mock_shutdown.call_count), (2, 2))
            self.assertIn("INFRA RETRY:", (tmp / "logs" / "tests-attempt1.log").read_text(encoding="utf-8"))
            self.assertIn("INFRA RETRY:", (tmp / "logs" / "tests.log").read_text(encoding="utf-8"))

            with patch.object(runner, "boot_simulator", return_value=2) as mock_boot2, patch.object(runner, "run_attempt", side_effect=lambda _c, p, *_a, **_k: (p.write_text("Test Case '-[A testB]' failed (0.1s).\n"), (65, None))[1]) as mock_run2, patch.object(runner, "shutdown_simulator", return_value=True):
                self.assertEqual(runner.main(env), 65)
            self.assertEqual((mock_boot2.call_count, mock_run2.call_count), (1, 1))


if __name__ == "__main__":
    unittest.main()

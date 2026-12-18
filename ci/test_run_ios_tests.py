import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import run_ios_tests as runner


class RunIOSTestsUnitTests(unittest.TestCase):
    def test_tracker_detects_test_start_failure_and_infra_markers(self):
        tracker = runner.OutputTracker()
        tracker.feed("Testing started\n")
        self.assertTrue(tracker.testing_started)
        self.assertFalse(tracker.saw_test_failure)
        self.assertIsNone(tracker.saw_infra_marker)

        tracker.feed("Test case 'FooTests.testBar()' passed on 'iPhone 17' (0.01s)\n")
        self.assertFalse(tracker.saw_test_failure)

        tracker.feed("Test case 'FooTests.testBaz()' failed on 'iPhone 17' (180.000 seconds)\n")
        self.assertTrue(tracker.saw_test_failure)

    def test_infra_retry_refuses_to_retry_real_test_failures(self):
        failed_case = runner.AttemptResult(
            exit_code=65, testing_started=True, saw_test_failure=True,
            saw_infra_marker="Lost connection to testmanagerd", stall="idle",
        )
        self.assertIsNone(runner.infra_retry_reason(failed_case, None))

        failed_summary = {"passedTests": 100, "failedTests": 1, "testFailures": [
            {"testName": "HermesChatRequestTests.testAThemeApplyStoresTheAccentSwatch()",
             "failureText": "Exceeded timeout of 2 seconds"}
        ]}
        self.assertIsNone(runner.infra_retry_reason(
            runner.AttemptResult(exit_code=65, testing_started=True), failed_summary
        ))

        timed_out_test_summary = {"passedTests": 50, "failedTests": 1, "testFailures": [
            {"testName": "HermesHomeSplitRoutingTests.testCachedToLiveFirstPageKeepsTheOpenChat()",
             "failureText": "Test exceeded execution time allowance of 3 minutes"}
        ]}
        self.assertIsNone(runner.infra_retry_reason(
            runner.AttemptResult(exit_code=65, testing_started=True), timed_out_test_summary
        ))

        budget_exhausted = runner.AttemptResult(exit_code=124, testing_started=True, stall="budget")
        self.assertIsNone(runner.infra_retry_reason(budget_exhausted, None))

    def test_infra_retry_allows_handshake_stall_lockdown_and_zero_test_hang(self):
        handshake = runner.AttemptResult(exit_code=124, testing_started=False, stall="handshake")
        self.assertIn("handshake", runner.infra_retry_reason(handshake, None))

        idle = runner.AttemptResult(exit_code=124, testing_started=True, stall="idle")
        self.assertIn("silent", runner.infra_retry_reason(idle, None))

        lockdown = runner.AttemptResult(
            exit_code=65, testing_started=False,
            saw_infra_marker='unable to connect to "com.apple.instruments.deviceservice.lockdown"',
        )
        self.assertIn("lockdown", runner.infra_retry_reason(lockdown, None))

        zero_test_hang = {"passedTests": 0, "failedTests": 1, "testFailures": [
            {"testName": "HermesMobileTests",
             "failureText": "The test runner hung before establishing connection."}
        ]}
        self.assertIsNotNone(runner.infra_retry_reason(
            runner.AttemptResult(exit_code=65, testing_started=False), zero_test_hang
        ))

    def test_run_attempt_streams_unbuffered_output_and_aborts_on_handshake_stall(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "tests.log"
            script = "import time; print('Writing result bundle', flush=True); time.sleep(30)"
            result = runner.run_attempt(
                [sys.executable, "-c", script],
                log,
                deadline=time.monotonic() + 10,
                handshake_timeout=0.3,
                idle_timeout=5.0,
                poll_interval=0.05,
            )
            self.assertEqual(result.stall, "handshake")
            self.assertEqual(result.exit_code, 124)
            self.assertFalse(result.testing_started)
            self.assertIn("Writing result bundle", log.read_text(encoding="utf-8"))

    def test_run_attempt_aborts_on_mid_run_idle_stall(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "tests.log"
            script = "import time; print('Testing started', flush=True); time.sleep(30)"
            result = runner.run_attempt(
                [sys.executable, "-c", script],
                log,
                deadline=time.monotonic() + 10,
                handshake_timeout=5.0,
                idle_timeout=0.3,
                poll_interval=0.05,
            )
            self.assertEqual(result.stall, "idle")
            self.assertEqual(result.exit_code, 124)
            self.assertTrue(result.testing_started)

    def test_main_retries_once_on_handshake_stall_and_always_shuts_down(self):
        with tempfile.TemporaryDirectory() as directory:
            logs = Path(directory) / "logs"
            bundle = Path(directory) / "TestResults.xcresult"
            summary_md = Path(directory) / "summary.md"
            env = {
                "PROJECT_PATH": "HermesMobile.xcodeproj",
                "SCHEME": "HermesMobile",
                "DERIVED_DATA_PATH": "DerivedData",
                "SIMULATOR_UDID": "UDID-1",
                "CI_LOG_DIR": str(logs),
                "RESULT_BUNDLE_PATH": str(bundle),
                "GITHUB_STEP_SUMMARY": str(summary_md),
            }
            attempts = [
                runner.AttemptResult(exit_code=124, testing_started=False, stall="handshake", elapsed_seconds=12),
                runner.AttemptResult(exit_code=0, testing_started=True, elapsed_seconds=40),
            ]
            shutdowns = []

            def fake_run_attempt(cmd, log_path, *args, **kwargs):
                log_path.write_text(f"attempt {len(attempts)}\n", encoding="utf-8")
                return attempts.pop(0)

            with (
                patch.object(runner, "boot_simulator", return_value=5) as mock_boot,
                patch.object(runner, "run_attempt", side_effect=fake_run_attempt),
                patch.object(runner, "read_xcresult_summary", return_value=None),
                patch.object(runner, "shutdown_simulator", side_effect=lambda u, p, *a: shutdowns.append(p.name) or True),
            ):
                code = runner.main(env)

            self.assertEqual(code, 0)
            self.assertEqual(mock_boot.call_count, 2)
            self.assertIn("reboot-shutdown.log", shutdowns)
            self.assertIn("shutdown-after.log", shutdowns)
            self.assertTrue((logs / "tests-attempt1.log").exists())
            summary_text = summary_md.read_text(encoding="utf-8")
            self.assertIn("Infra retry triggered", summary_text)
            self.assertIn("Simulator boot: 10s", summary_text)

    def test_main_does_not_retry_real_test_failure_and_still_shuts_down(self):
        with tempfile.TemporaryDirectory() as directory:
            logs = Path(directory) / "logs"
            bundle = Path(directory) / "TestResults.xcresult"
            env = {
                "PROJECT_PATH": "HermesMobile.xcodeproj",
                "SCHEME": "HermesMobile",
                "DERIVED_DATA_PATH": "DerivedData",
                "SIMULATOR_UDID": "UDID-1",
                "CI_LOG_DIR": str(logs),
                "RESULT_BUNDLE_PATH": str(bundle),
            }
            shutdowns = []
            with (
                patch.object(runner, "boot_simulator", return_value=4) as mock_boot,
                patch.object(
                    runner,
                    "run_attempt",
                    return_value=runner.AttemptResult(exit_code=65, testing_started=True, saw_test_failure=True),
                ) as mock_run,
                patch.object(runner, "read_xcresult_summary", return_value={"passedTests": 10, "failedTests": 1}),
                patch.object(runner, "shutdown_simulator", side_effect=lambda u, p, *a: shutdowns.append(p.name) or True),
            ):
                code = runner.main(env)

            self.assertEqual(code, 65)
            self.assertEqual(mock_boot.call_count, 1)
            self.assertEqual(mock_run.call_count, 1)
            self.assertEqual(shutdowns, ["shutdown-after.log"])


if __name__ == "__main__":
    unittest.main()

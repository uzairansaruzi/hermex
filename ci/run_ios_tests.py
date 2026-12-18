#!/usr/bin/env python3
"""Boot the CI simulator, run XCTest serially with stall detection, and clean up.

This replaces piping xcodebuild through tee in pr-ci.yml:
- Boots and waits for the selected simulator after build-for-testing, then runs
  serially (-parallel-testing-enabled NO) to avoid Xcode's slow clone + lockdown
  timeout.
- Streams xcodebuild via a PTY so output is line-buffered and every running test
  is visible right up to a stall.
- Runs xcodebuild in an isolated process group and always terminates its group
  and shuts down the simulator before exiting, preventing orphaned xcodebuild /
  DTServiceHub processes from thrashing subsequent steps or crashing artifact
  uploads.
- Retries at most once ONLY on clearly identified infrastructure failures
  (boot failure, pre-test handshake stall, testmanagerd/lockdown hang, or
  mid-run simulator silence past the per-test timeout) with zero test assertion
  failures. Any failing test case stops without retry.
"""

import codecs
from contextlib import suppress
from dataclasses import dataclass
import errno
import json
import os
from pathlib import Path
import pty
import re
import select
import shutil
import signal
import subprocess
import sys
import time


RUNNER_HANG_MARKERS = (
    "The test runner hung before establishing connection",
    'unable to connect to "com.apple.instruments.deviceservice.lockdown"',
    "Lost connection to testmanagerd",
    "CoreSimulatorService connection became invalid",
    "Failed to establish communication with the test runner",
    "DTXProxyChannel",
    "Timed out while enabling automation mode",
    "Cannot connect to simulator",
    "Early unexpected exit",
)

TEST_STARTED_RE = re.compile(r"Testing started|Test [Ss]uite '")
TEST_FAILED_RE = re.compile(r"Test [Cc]ase '[^']+' failed(?:\s|\()")

DEFAULT_BOOT_TIMEOUT = 180
DEFAULT_HANDSHAKE_TIMEOUT = 240
DEFAULT_IDLE_TIMEOUT = 300
DEFAULT_TOTAL_BUDGET = 1320
MIN_RETRY_BUDGET = 300
SHUTDOWN_TIMEOUT = 30
POLL_INTERVAL = 5.0


@dataclass
class AttemptResult:
    exit_code: int
    testing_started: bool = False
    saw_test_failure: bool = False
    saw_infra_marker: str | None = None
    stall: str | None = None
    elapsed_seconds: int = 0


class OutputTracker:
    def __init__(self):
        self.testing_started = False
        self.saw_test_failure = False
        self.saw_infra_marker: str | None = None
        self._buffer = ""

    def feed(self, text: str):
        self._buffer += text
        while "\n" in self._buffer:
            line, self._buffer = self._buffer.split("\n", 1)
            self._inspect(line)

    def flush(self):
        if self._buffer:
            self._inspect(self._buffer)
            self._buffer = ""

    def _inspect(self, line: str):
        if TEST_STARTED_RE.search(line):
            self.testing_started = True
        if TEST_FAILED_RE.search(line):
            self.saw_test_failure = True
        if self.saw_infra_marker is None:
            for marker in RUNNER_HANG_MARKERS:
                if marker in line:
                    self.saw_infra_marker = marker
                    break


def kill_process_group(pid: int, proc: subprocess.Popen):
    with suppress(ProcessLookupError, PermissionError):
        os.killpg(pid, signal.SIGTERM)
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        pass
    finally:
        with suppress(ProcessLookupError, PermissionError):
            os.killpg(pid, signal.SIGKILL)
        with suppress(OSError):
            proc.wait(timeout=5)


def run_bounded(command: list[str], log_path: Path, timeout: float) -> int:
    with log_path.open("w", encoding="utf-8") as log:
        proc = subprocess.Popen(
            command,
            stdin=subprocess.DEVNULL,
            stdout=log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        try:
            return proc.wait(timeout=max(1.0, timeout))
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            kill_process_group(proc.pid, proc)
            raise


def shutdown_simulator(udid: str, log_path: Path, timeout: float = SHUTDOWN_TIMEOUT) -> bool:
    try:
        return run_bounded(["xcrun", "simctl", "shutdown", udid], log_path, timeout) == 0
    except (subprocess.TimeoutExpired, OSError):
        return False


def boot_simulator(udid: str, logs: Path, boot_timeout: float, deadline: float, suffix: str = "") -> int:
    start = time.monotonic()
    for boot_attempt in (1, 2):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise subprocess.TimeoutExpired("simctl bootstatus", 0)
        step_timeout = min(boot_timeout, remaining)
        log_path = logs / f"boot{suffix}-{boot_attempt}.log"
        print(f"Booting simulator {udid} (attempt {boot_attempt}, limit {int(step_timeout)}s)…", flush=True)
        try:
            code = run_bounded(["xcrun", "simctl", "bootstatus", udid, "-b"], log_path, step_timeout)
        except subprocess.TimeoutExpired:
            code = 124
        if code == 0:
            elapsed = int(time.monotonic() - start)
            print(f"Simulator {udid} booted and ready in {elapsed}s.", flush=True)
            return elapsed
        print(f"Simulator boot attempt {boot_attempt} failed (exit {code}); shutting down.", flush=True)
        shutdown_simulator(udid, logs / f"boot-shutdown{suffix}-{boot_attempt}.log")
        if boot_attempt == 2:
            raise RuntimeError(f"Simulator {udid} failed to boot after 2 attempts; see {log_path}")
    raise RuntimeError(f"Simulator {udid} failed to boot")


def build_xcodebuild_command(env: dict[str, str], udid: str, result_bundle: Path) -> list[str]:
    return [
        "xcodebuild",
        "test-without-building",
        "-project", env["PROJECT_PATH"],
        "-scheme", env["SCHEME"],
        "-destination", f"platform=iOS Simulator,id={udid}",
        "-destination-timeout", "60",
        "-derivedDataPath", env["DERIVED_DATA_PATH"],
        "-resultBundlePath", str(result_bundle),
        "-disableAutomaticPackageResolution",
        "-parallel-testing-enabled", "NO",
        "-maximum-concurrent-test-simulator-destinations", "1",
        "-test-timeouts-enabled", "YES",
        "-default-test-execution-time-allowance", str(env.get("TEST_ALLOWANCE_SECONDS", "180")),
        "-collect-test-diagnostics", "never",
        "CODE_SIGNING_ALLOWED=NO",
    ]


def run_attempt(
    command: list[str],
    log_path: Path,
    deadline: float,
    handshake_timeout: float,
    idle_timeout: float,
    poll_interval: float = POLL_INTERVAL,
) -> AttemptResult:
    tracker = OutputTracker()
    decoder = codecs.getincrementaldecoder("utf-8")(errors="replace")
    attempt_start = time.monotonic()
    last_output_at = attempt_start
    stall: str | None = None

    master_fd, slave_fd = pty.openpty()
    try:
        with log_path.open("w", encoding="utf-8") as log:
            proc = subprocess.Popen(
                command,
                stdin=subprocess.DEVNULL,
                stdout=slave_fd,
                stderr=slave_fd,
                start_new_session=True,
                close_fds=True,
            )
            os.close(slave_fd)
            slave_fd = -1

            def emit(raw: bytes):
                nonlocal last_output_at
                last_output_at = time.monotonic()
                chunk = decoder.decode(raw).replace("\r\n", "\n").replace("\r", "\n")
                if chunk:
                    log.write(chunk)
                    log.flush()
                    sys.stdout.write(chunk)
                    sys.stdout.flush()
                    tracker.feed(chunk)

            try:
                while True:
                    now = time.monotonic()
                    if now >= deadline:
                        stall = "budget"
                        print("\nSTOP: total test budget reached; terminating xcodebuild.", flush=True)
                        kill_process_group(proc.pid, proc)
                        break
                    if not tracker.testing_started and (now - attempt_start) >= handshake_timeout:
                        stall = "handshake"
                        print(
                            f"\nSTALL: no test suite started within {int(handshake_timeout)}s; "
                            "terminating xcodebuild.",
                            flush=True,
                        )
                        kill_process_group(proc.pid, proc)
                        break
                    if tracker.testing_started and (now - last_output_at) >= idle_timeout:
                        stall = "idle"
                        print(
                            f"\nSTALL: no test output for {int(idle_timeout)}s; "
                            "terminating xcodebuild.",
                            flush=True,
                        )
                        kill_process_group(proc.pid, proc)
                        break

                    wait_for = min(poll_interval, max(0.05, deadline - now))
                    ready, _, _ = select.select([master_fd], [], [], wait_for)
                    if ready:
                        try:
                            data = os.read(master_fd, 4096)
                        except OSError as error:
                            if error.errno == errno.EIO:
                                data = b""
                            else:
                                raise
                        if data:
                            emit(data)
                            continue
                        if proc.poll() is not None:
                            break
                    elif proc.poll() is not None:
                        while True:
                            r, _, _ = select.select([master_fd], [], [], 0.1)
                            if not r:
                                break
                            try:
                                data = os.read(master_fd, 4096)
                            except OSError:
                                break
                            if not data:
                                break
                            emit(data)
                        break
            except KeyboardInterrupt:
                kill_process_group(proc.pid, proc)
                raise
            finally:
                tail = decoder.decode(b"", final=True)
                if tail:
                    log.write(tail)
                    log.flush()
                    sys.stdout.write(tail)
                    sys.stdout.flush()
                    tracker.feed(tail)
                tracker.flush()

            exit_code = proc.wait()
    finally:
        if slave_fd >= 0:
            with suppress(OSError):
                os.close(slave_fd)
        with suppress(OSError):
            os.close(master_fd)

    elapsed = int(time.monotonic() - attempt_start)
    return AttemptResult(
        exit_code=124 if stall else exit_code,
        testing_started=tracker.testing_started,
        saw_test_failure=tracker.saw_test_failure,
        saw_infra_marker=tracker.saw_infra_marker,
        stall=stall,
        elapsed_seconds=elapsed,
    )


def read_xcresult_summary(bundle: Path) -> dict | None:
    if not bundle.exists():
        return None
    try:
        result = subprocess.run(
            ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle), "--compact"],
            capture_output=True,
            text=True,
            timeout=30,
            check=True,
        )
        return json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def summary_has_real_test_failure(summary: dict | None) -> bool:
    if not summary:
        return False
    failed = summary.get("failedTests", 0) or 0
    if failed <= 0:
        return False
    passed = summary.get("passedTests", 0) or 0
    if passed > 0:
        return True
    failures = summary.get("testFailures", [])
    if not failures:
        return True
    return not all(
        any(marker in str(failure.get("failureText", "")) for marker in RUNNER_HANG_MARKERS)
        for failure in failures
    )


def infra_retry_reason(result: AttemptResult, summary: dict | None) -> str | None:
    """Return a non-empty reason only for clearly identified infrastructure failures.

    Real test failures — including a single test exceeding its 180 s allowance —
    never return a retry reason.
    """
    if result.exit_code == 0:
        return None
    if result.stall == "budget":
        return None
    if result.saw_test_failure or summary_has_real_test_failure(summary):
        return None
    if result.stall == "handshake":
        return "test runner handshake stalled before any suite started"
    if result.stall == "idle":
        return "simulator/testmanagerd went silent past the per-test timeout"
    if result.saw_infra_marker:
        return f"simulator/runner infrastructure error ({result.saw_infra_marker})"
    if summary and (summary.get("failedTests", 0) or 0) > 0 and not (summary.get("passedTests", 0) or 0):
        return "test runner hung before establishing connection"
    return None


def append_summary(lines: list[str], env: dict[str, str]):
    destination = env.get("GITHUB_STEP_SUMMARY")
    if not destination:
        return
    with open(destination, "a", encoding="utf-8") as output:
        for line in lines:
            output.write(line + "\n")


def main(env: dict[str, str] | None = None) -> int:
    env = dict(os.environ if env is None else env)
    udid = env["SIMULATOR_UDID"]
    logs = Path(env.get("CI_LOG_DIR", "ci-logs"))
    logs.mkdir(parents=True, exist_ok=True)
    result_bundle = Path(env.get("RESULT_BUNDLE_PATH", "TestResults.xcresult"))

    boot_timeout = int(env.get("SIMULATOR_BOOT_TIMEOUT_SECONDS", DEFAULT_BOOT_TIMEOUT))
    handshake_timeout = int(env.get("TEST_HANDSHAKE_TIMEOUT_SECONDS", DEFAULT_HANDSHAKE_TIMEOUT))
    idle_timeout = int(env.get("TEST_IDLE_TIMEOUT_SECONDS", DEFAULT_IDLE_TIMEOUT))
    total_budget = int(env.get("TEST_TOTAL_BUDGET_SECONDS", DEFAULT_TOTAL_BUDGET))

    start_time = time.monotonic()
    deadline = start_time + total_budget
    summary_lines: list[str] = []
    boot_total = 0

    try:
        try:
            boot_total += boot_simulator(udid, logs, boot_timeout, deadline, suffix="-1")
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            print(f"FAIL: {error}", flush=True)
            summary_lines.append(f"- Simulator boot: failed after {int(time.monotonic() - start_time)}s")
            return 1

        command = build_xcodebuild_command(env, udid, result_bundle)
        test_log = logs / "tests.log"
        result: AttemptResult | None = None

        for attempt in (1, 2):
            if result_bundle.exists():
                shutil.rmtree(result_bundle, ignore_errors=True)
            print(f"Running xcodebuild test-without-building (attempt {attempt}, serial on {udid})…", flush=True)
            result = run_attempt(command, test_log, deadline, handshake_timeout, idle_timeout)
            if result.exit_code == 0:
                break
            xc_summary = read_xcresult_summary(result_bundle)
            reason = infra_retry_reason(result, xc_summary)
            remaining = deadline - time.monotonic()
            if attempt == 1 and reason and remaining >= MIN_RETRY_BUDGET:
                print(
                    f"INFRA RETRY: {reason}. Rebooting simulator {udid} and retrying once "
                    f"({int(remaining)}s remaining in budget).",
                    flush=True,
                )
                summary_lines.append(f"- Infra retry triggered after attempt 1 ({result.elapsed_seconds}s): {reason}")
                if test_log.exists():
                    shutil.copyfile(test_log, logs / "tests-attempt1.log")
                shutdown_simulator(udid, logs / "reboot-shutdown.log")
                try:
                    boot_total += boot_simulator(udid, logs, boot_timeout, deadline, suffix="-retry")
                except (RuntimeError, subprocess.TimeoutExpired) as error:
                    print(f"FAIL: simulator reboot before retry failed: {error}", flush=True)
                    return 1
                continue
            if reason and attempt == 1:
                print(
                    f"FAIL: {reason}, but only {int(remaining)}s remain in budget (< {MIN_RETRY_BUDGET}s); "
                    "not retrying.",
                    flush=True,
                )
            break

        total_elapsed = int(time.monotonic() - start_time)
        test_elapsed = max(0, total_elapsed - boot_total)
        summary_lines.insert(0, f"- Simulator boot: {boot_total}s")
        summary_lines.insert(1, f"- Tests (serial, prebooted): {test_elapsed}s")
        return 0 if result and result.exit_code == 0 else (result.exit_code if result else 1)
    except KeyboardInterrupt:
        print("STOP: interrupted; cleaned up xcodebuild and shutting down simulator.", flush=True)
        return 130
    finally:
        shutdown_simulator(udid, logs / "shutdown-after.log")
        if summary_lines:
            append_summary(summary_lines, env)


if __name__ == "__main__":
    def handle_sigterm(signum, frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, handle_sigterm)
    sys.exit(main())

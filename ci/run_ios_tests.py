#!/usr/bin/env python3
"""Boot the CI simulator, run XCTest serially, and clean up processes and simulator."""

from contextlib import suppress
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import subprocess
import sys
import time

INFRA_MARKERS = (
    "The test runner hung before establishing connection",
    'unable to connect to "com.apple.instruments.deviceservice.lockdown"',
    "Lost connection to testmanagerd",
    "CoreSimulatorService connection became invalid",
    "Failed to establish communication with the test runner",
    "DTXProxyChannel",
    "Timed out while enabling automation mode",
)
TEST_FAILED_RE = re.compile(
    r"Test [Cc]ase '[^']+' failed(?:\s|\()|with [1-9]\d* failures?"
)
TEST_SUITE_STARTED_RE = re.compile(r"Test Suite '[^']+' started\b")

BOOT_TIMEOUT = 180
IDLE_TIMEOUT = 360
TOTAL_BUDGET = 1320
MIN_RETRY_BUDGET = 300
SHUTDOWN_TIMEOUT = 75
SHUTDOWN_WAIT_TIMEOUT = 20
SHUTDOWN_ALL_TIMEOUT = 45
ERASE_TIMEOUT = 45
CLEANUP_BUDGET = 150


@dataclass(frozen=True)
class AttemptResult:
    exit_code: int
    stall: str | None
    pre_test_seconds: int
    test_seconds: int


def handle_sigterm(_signum, _frame):
    raise KeyboardInterrupt()


def log_diag(log_path: Path, message: str) -> None:
    print(message, flush=True)
    with log_path.open("a", encoding="utf-8") as log:
        log.write(message + "\n")


def kill_group(proc: subprocess.Popen) -> None:
    for sig in (signal.SIGTERM, signal.SIGKILL):
        with suppress(ProcessLookupError, PermissionError):
            os.killpg(proc.pid, sig)
        if proc.poll() is None:
            with suppress(OSError, subprocess.TimeoutExpired):
                proc.wait(timeout=5)
    for _ in range(40):
        with suppress(ProcessLookupError, PermissionError):
            os.killpg(proc.pid, 0)
            time.sleep(0.05)
            continue
        return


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
        finally:
            kill_group(proc)


def simulator_state(udid: str) -> str | None:
    try:
        result = subprocess.run(
            ["xcrun", "simctl", "list", "devices", "--json"],
            capture_output=True,
            text=True,
            timeout=15,
            check=True,
        )
        devices = json.loads(result.stdout).get("devices", {})
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    for group in devices.values():
        for device in group:
            if device.get("udid") == udid:
                return device.get("state")
    return None


def wait_for_shutdown(
    udid: str,
    timeout: float = SHUTDOWN_WAIT_TIMEOUT,
    poll_interval: float = 1.0,
) -> bool:
    deadline = time.monotonic() + max(0.0, timeout)
    while True:
        if simulator_state(udid) == "Shutdown":
            return True
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return False
        time.sleep(min(poll_interval, remaining))


def _erase_simulator(udid: str, log_path: Path, deadline: float) -> None:
    remaining = deadline - time.monotonic()
    if remaining <= 1.0:
        print(f"WARN: Skipping simctl erase for {udid}; cleanup budget exhausted.", flush=True)
        return
    erase_log = log_path.with_name(f"{log_path.stem}-erase{log_path.suffix}")
    try:
        code = run_bounded(
            ["xcrun", "simctl", "erase", udid],
            erase_log,
            min(ERASE_TIMEOUT, remaining),
        )
        if code != 0:
            print(f"WARN: simctl erase for {udid} exited with code {code}.", flush=True)
    except (subprocess.TimeoutExpired, OSError) as error:
        print(f"WARN: simctl erase for {udid} failed: {error}.", flush=True)


def shutdown_simulator(
    udid: str,
    log_path: Path,
    timeout: float = SHUTDOWN_TIMEOUT,
    *,
    wait_timeout: float = SHUTDOWN_WAIT_TIMEOUT,
    allow_fallback: bool = True,
    erase_on_fallback: bool = False,
    deadline: float | None = None,
) -> bool:
    if simulator_state(udid) == "Shutdown":
        return True

    cleanup_deadline = time.monotonic() + CLEANUP_BUDGET if deadline is None else deadline
    remaining = cleanup_deadline - time.monotonic()
    if remaining <= 0:
        return simulator_state(udid) == "Shutdown"

    with suppress(subprocess.TimeoutExpired, OSError):
        if run_bounded(
            ["xcrun", "simctl", "shutdown", udid],
            log_path,
            min(timeout, remaining),
        ) == 0:
            return True
    remaining = cleanup_deadline - time.monotonic()
    if wait_for_shutdown(udid, timeout=min(wait_timeout, max(0.0, remaining))):
        return True

    if not allow_fallback:
        return False

    remaining = cleanup_deadline - time.monotonic()
    if remaining <= 1.0:
        return simulator_state(udid) == "Shutdown"

    fallback_log = log_path.with_name(f"{log_path.stem}-all{log_path.suffix}")
    with suppress(subprocess.TimeoutExpired, OSError):
        if (
            run_bounded(
                ["xcrun", "simctl", "shutdown", "all"],
                fallback_log,
                min(SHUTDOWN_ALL_TIMEOUT, remaining),
            )
            == 0
        ):
            if erase_on_fallback:
                _erase_simulator(udid, log_path, cleanup_deadline)
            return True

    remaining = cleanup_deadline - time.monotonic()
    if wait_for_shutdown(udid, timeout=min(wait_timeout, max(0.0, remaining))):
        if erase_on_fallback:
            _erase_simulator(udid, log_path, cleanup_deadline)
        return True

    return False


def boot_simulator(udid: str, logs: Path, deadline: float, prefix: str = "boot") -> int:
    start = time.monotonic()
    for attempt in (1, 2):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RuntimeError(f"Simulator {udid} boot exceeded total budget")
        print(f"Booting simulator {udid} ({prefix} attempt {attempt})…", flush=True)
        with suppress(subprocess.TimeoutExpired):
            exit_code = run_bounded(
                ["xcrun", "simctl", "bootstatus", udid, "-b"],
                logs / f"{prefix}-{attempt}.log",
                min(BOOT_TIMEOUT, remaining),
            )
            if exit_code == 0:
                return int(time.monotonic() - start)
        if attempt == 1:
            if not shutdown_simulator(
                udid,
                logs / f"{prefix}-shutdown-{attempt}.log",
                erase_on_fallback=True,
                deadline=min(deadline, time.monotonic() + CLEANUP_BUDGET),
            ):
                print(
                    f"WARN: Simulator {udid} did not shut down cleanly after {prefix} attempt 1; retrying boot.",
                    flush=True,
                )
    raise RuntimeError(f"Simulator {udid} failed to boot after 2 attempts")


def build_command(env: dict[str, str], udid: str, bundle: Path) -> list[str]:
    products_dir = Path(env["DERIVED_DATA_PATH"]) / "Build" / "Products"
    xctestruns = sorted(products_dir.glob("*.xctestrun"))
    if xctestruns:
        head = ["-xctestrun", str(xctestruns[0])]
    else:
        head = [
            "-project",
            env["PROJECT_PATH"],
            "-scheme",
            env["SCHEME"],
            "-derivedDataPath",
            env["DERIVED_DATA_PATH"],
            "-disableAutomaticPackageResolution",
        ]
    cmd = [
        "xcodebuild",
        "test-without-building",
        *head,
        "-destination",
        f"platform=iOS Simulator,id={udid}",
        "-destination-timeout",
        "60",
        "-resultBundlePath",
        str(bundle),
        "-parallel-testing-enabled",
        "NO",
        "-test-timeouts-enabled",
        "YES",
        "-default-test-execution-time-allowance",
        env.get("TEST_ALLOWANCE_SECONDS", "180"),
        "-collect-test-diagnostics",
        "never",
        "-enableCodeCoverage",
        "NO",
    ]
    if not xctestruns:
        cmd.append("CODE_SIGNING_ALLOWED=NO")
    return cmd


def run_attempt(
    command: list[str],
    log_path: Path,
    deadline: float,
    idle_timeout: float = IDLE_TIMEOUT,
    env: dict[str, str] | None = None,
) -> AttemptResult:
    start = time.monotonic()
    last_output = start
    first_suite_at: float | None = None
    stall: str | None = None
    line_tail = ""
    child_env = {**(os.environ if env is None else env), "NSUnbufferedIO": "YES"}

    with log_path.open("a", encoding="utf-8") as log:
        proc = subprocess.Popen(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            bufsize=0,
            start_new_session=True,
            env=child_env,
        )
        assert proc.stdout is not None
        try:
            while stall is None:
                now = time.monotonic()
                if now >= deadline:
                    stall = "budget"
                    chunk = "STOP: total test budget reached; terminating xcodebuild.\n"
                elif now - last_output >= idle_timeout:
                    stall = "idle"
                    chunk = f"STALL: no output for {int(idle_timeout)}s; terminating xcodebuild.\n"
                else:
                    wait = max(
                        0.05,
                        min(1.0, deadline - now, idle_timeout - (now - last_output)),
                    )
                    ready, _, _ = select.select([proc.stdout], [], [], wait)
                    if not ready:
                        if proc.poll() is not None:
                            break
                        continue
                    data = os.read(proc.stdout.fileno(), 4096)
                    if not data:
                        break
                    last_output = time.monotonic()
                    chunk = data.decode("utf-8", errors="replace")
                    if first_suite_at is None:
                        combined = line_tail + chunk
                        if TEST_SUITE_STARTED_RE.search(combined):
                            first_suite_at = last_output
                        line_tail = combined[-256:]
                for stream in (log, sys.stdout):
                    stream.write(chunk)
                    stream.flush()
            if stall is not None:
                exit_code = 124
            else:
                now = time.monotonic()
                budget_left = deadline - now
                idle_left = idle_timeout - (now - last_output)
                wait_limit = max(0.05, min(budget_left, idle_left))
                try:
                    exit_code = proc.wait(timeout=wait_limit)
                except subprocess.TimeoutExpired:
                    now = time.monotonic()
                    stall = "budget" if now >= deadline else "idle"
                    chunk = (
                        "STOP: total test budget reached; terminating xcodebuild.\n"
                        if stall == "budget"
                        else f"STALL: no output for {int(idle_timeout)}s; terminating xcodebuild.\n"
                    )
                    for stream in (log, sys.stdout):
                        stream.write(chunk)
                        stream.flush()
                    exit_code = 124
        finally:
            with suppress(OSError):
                proc.stdout.close()
            kill_group(proc)

    end = time.monotonic()
    if first_suite_at is None:
        pre_test_seconds = max(0, int(end - start))
        test_seconds = 0
    else:
        pre_test_seconds = max(0, int(first_suite_at - start))
        test_seconds = max(0, int(end - first_suite_at))
    return AttemptResult(exit_code, stall, pre_test_seconds, test_seconds)


def infra_retry_reason(exit_code: int, stall: str | None, log_text: str) -> str | None:
    if exit_code == 0 or stall == "budget" or TEST_FAILED_RE.search(log_text):
        return None
    if stall == "idle":
        return "xcodebuild produced no output before idle cutoff"
    for marker in INFRA_MARKERS:
        if marker in log_text:
            return f"simulator/runner infrastructure error ({marker})"
    return None


def main(env: dict[str, str] | None = None) -> int:
    env = dict(os.environ if env is None else env)
    udid = env["SIMULATOR_UDID"]
    logs = Path(env.get("CI_LOG_DIR", "ci-logs"))
    logs.mkdir(parents=True, exist_ok=True)
    test_log = logs / "tests.log"
    bundle = Path(env.get("RESULT_BUNDLE_PATH", "TestResults.xcresult"))

    deadline = time.monotonic() + TOTAL_BUDGET
    summary: list[str] = []
    boot_total = 0
    pre_test_total = 0
    tests_total = 0
    exit_code = 1

    try:
        boot_total += boot_simulator(udid, logs, deadline)
        command = build_command(env, udid, bundle)
        retry_note: str | None = None

        for attempt in (1, 2):
            shutil.rmtree(bundle, ignore_errors=True)
            test_log.write_text(f"{retry_note}\n" if retry_note else "", encoding="utf-8")
            print(
                f"Simulator {udid} ready ({boot_total}s boot); running xcodebuild (attempt {attempt})…",
                flush=True,
            )
            result = run_attempt(command, test_log, deadline, env=env)
            exit_code = result.exit_code
            pre_test_total += result.pre_test_seconds
            tests_total += result.test_seconds
            print(
                f"Attempt {attempt} finished (exit {exit_code}; "
                f"pre-test {result.pre_test_seconds}s, tests {result.test_seconds}s).",
                flush=True,
            )

            log_text = test_log.read_text(encoding="utf-8", errors="replace")
            reason = infra_retry_reason(exit_code, result.stall, log_text)
            remaining = deadline - time.monotonic()
            if exit_code == 0 or attempt == 2 or not reason:
                break
            if remaining < MIN_RETRY_BUDGET:
                log_diag(
                    test_log,
                    f"FAIL: {reason}, but only {int(remaining)}s left in budget; not retrying.",
                )
                break

            retry_note = (
                f"INFRA RETRY: {reason}. Rebooting simulator {udid} and retrying once "
                f"({int(remaining)}s left)."
            )
            log_diag(test_log, retry_note)
            summary.append(f"- Infra retry after attempt 1: {reason}")

            if not shutdown_simulator(
                udid,
                logs / "reboot-shutdown.log",
                erase_on_fallback=True,
                deadline=min(deadline, time.monotonic() + CLEANUP_BUDGET),
            ):
                warn_note = (
                    f"WARN: Simulator {udid} did not reach Shutdown cleanly before retry; "
                    "continuing with retry."
                )
                log_diag(test_log, warn_note)
                retry_note = f"{retry_note}\n{warn_note}"
            shutil.copyfile(test_log, logs / "tests-attempt1.log")
            boot_total += boot_simulator(udid, logs, deadline, prefix="retry-boot")

        summary[:0] = [
            f"- Simulator boot: {boot_total}s",
            f"- Pre-test setup: {pre_test_total}s",
            f"- Test execution: {tests_total}s",
        ]
    except KeyboardInterrupt:
        log_diag(test_log, "STOP: interrupted; cleaned up xcodebuild and shutting down simulator.")
        exit_code = 130
    except RuntimeError as error:
        log_diag(test_log, f"FAIL: {error}")
        exit_code = 1
    finally:
        if not shutdown_simulator(
            udid,
            logs / "shutdown-after.log",
            deadline=time.monotonic() + CLEANUP_BUDGET,
        ):
            log_diag(test_log, f"FAIL: simulator {udid} failed to shut down cleanly after tests.")
            exit_code = exit_code or 1
        step_summary = env.get("GITHUB_STEP_SUMMARY")
        if summary and step_summary:
            with open(step_summary, "a", encoding="utf-8") as out:
                out.write("\n".join(summary) + "\n")

    return exit_code


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, handle_sigterm)
    sys.exit(main())

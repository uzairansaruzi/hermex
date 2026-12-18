#!/usr/bin/env python3
"""Boot the CI simulator, run XCTest serially, and clean up processes and simulator."""

from contextlib import suppress
import json, os, re, select, shutil, signal, subprocess, sys, time
from pathlib import Path

INFRA_MARKERS = (
    "The test runner hung before establishing connection", 'unable to connect to "com.apple.instruments.deviceservice.lockdown"',
    "Lost connection to testmanagerd", "CoreSimulatorService connection became invalid",
    "Failed to establish communication with the test runner", "DTXProxyChannel", "Timed out while enabling automation mode",
)
TEST_FAILED_RE = re.compile(r"Test [Cc]ase '[^']+' failed(?:\s|\()|with [1-9]\d* failures?")
BOOT_TIMEOUT, IDLE_TIMEOUT, TOTAL_BUDGET, MIN_RETRY_BUDGET, SHUTDOWN_TIMEOUT = 180, 360, 1320, 300, 30

def log_diag(log_path: Path, message: str):
    print(message, flush=True)
    with log_path.open("a", encoding="utf-8") as log:
        log.write(message + "\n")

def kill_group(proc: subprocess.Popen):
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
        proc = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            return proc.wait(timeout=max(1.0, timeout))
        finally:
            kill_group(proc)

def shutdown_simulator(udid: str, log_path: Path, timeout: float = SHUTDOWN_TIMEOUT) -> bool:
    for _ in (1, 2):
        with suppress(subprocess.TimeoutExpired, OSError):
            if run_bounded(["xcrun", "simctl", "shutdown", udid], log_path, timeout) == 0:
                return True
        with suppress(OSError, subprocess.SubprocessError, ValueError):
            out = subprocess.run(["xcrun", "simctl", "list", "devices", "--json"], capture_output=True, text=True, timeout=15, check=True).stdout
            if any(d.get("udid") == udid and d.get("state") == "Shutdown" for g in json.loads(out).get("devices", {}).values() for d in g):
                return True
    return False

def boot_simulator(udid: str, logs: Path, deadline: float) -> int:
    start = time.monotonic()
    for attempt in (1, 2):
        if (remaining := deadline - time.monotonic()) <= 0:
            raise RuntimeError(f"Simulator {udid} boot exceeded total budget")
        print(f"Booting simulator {udid} (attempt {attempt})…", flush=True)
        with suppress(subprocess.TimeoutExpired):
            if run_bounded(["xcrun", "simctl", "bootstatus", udid, "-b"], logs / f"boot-{attempt}.log", min(BOOT_TIMEOUT, remaining)) == 0:
                return int(time.monotonic() - start)
        if not shutdown_simulator(udid, logs / f"boot-shutdown-{attempt}.log"):
            raise RuntimeError(f"Simulator {udid} failed to shut down after boot attempt {attempt}")
    raise RuntimeError(f"Simulator {udid} failed to boot after 2 attempts")

def build_command(env: dict[str, str], udid: str, bundle: Path) -> list[str]:
    runs = sorted((Path(env["DERIVED_DATA_PATH"]) / "Build" / "Products").glob("*.xctestrun"))
    head = ["-xctestrun", str(runs[0])] if runs else ["-project", env["PROJECT_PATH"], "-scheme", env["SCHEME"], "-derivedDataPath", env["DERIVED_DATA_PATH"], "-disableAutomaticPackageResolution"]
    cmd = ["xcodebuild", "test-without-building", *head, "-destination", f"platform=iOS Simulator,id={udid}", "-destination-timeout", "60", "-resultBundlePath", str(bundle), "-parallel-testing-enabled", "NO", "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", env.get("TEST_ALLOWANCE_SECONDS", "180"), "-collect-test-diagnostics", "never", "-enableCodeCoverage", "NO"]
    return cmd if runs else [*cmd, "CODE_SIGNING_ALLOWED=NO"]

def run_attempt(command: list[str], log_path: Path, deadline: float, idle_timeout: float = IDLE_TIMEOUT, env: dict[str, str] | None = None) -> tuple[int, str | None]:
    last_output, stall = time.monotonic(), None
    with log_path.open("a", encoding="utf-8") as log:
        proc = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=0, start_new_session=True, env={**(os.environ if env is None else env), "NSUnbufferedIO": "YES"})
        assert proc.stdout is not None
        try:
            while not stall:
                now = time.monotonic()
                if now >= deadline or now - last_output >= idle_timeout:
                    stall = "budget" if now >= deadline else "idle"
                    chunk = "STOP: total test budget reached; terminating xcodebuild.\n" if stall == "budget" else f"STALL: no output for {int(idle_timeout)}s; terminating xcodebuild.\n"
                elif not select.select([proc.stdout], [], [], max(0.05, min(1.0, deadline - now, idle_timeout - (now - last_output))))[0]:
                    if proc.poll() is not None:
                        break
                    continue
                elif not (data := os.read(proc.stdout.fileno(), 4096)):
                    break
                else:
                    last_output, chunk = time.monotonic(), data.decode("utf-8", errors="replace")
                for out in (log, sys.stdout):
                    out.write(chunk)
                    out.flush()
            return (124 if stall else proc.wait()), stall
        finally:
            with suppress(OSError):
                proc.stdout.close()
            kill_group(proc)

def infra_retry_reason(exit_code: int, stall: str | None, log_text: str) -> str | None:
    if exit_code == 0 or stall == "budget" or TEST_FAILED_RE.search(log_text):
        return None
    return "xcodebuild produced no output before idle cutoff" if stall == "idle" else next((f"simulator/runner infrastructure error ({m})" for m in INFRA_MARKERS if m in log_text), None)

def main(env: dict[str, str] | None = None) -> int:
    env = dict(os.environ if env is None else env)
    udid, logs = env["SIMULATOR_UDID"], Path(env.get("CI_LOG_DIR", "ci-logs"))
    logs.mkdir(parents=True, exist_ok=True)
    test_log, bundle = logs / "tests.log", Path(env.get("RESULT_BUNDLE_PATH", "TestResults.xcresult"))
    start, deadline, summary, boot_total, exit_code = time.monotonic(), time.monotonic() + TOTAL_BUDGET, [], 0, 1
    try:
        boot_total += boot_simulator(udid, logs, deadline)
        command, retry_note = build_command(env, udid, bundle), None
        for attempt in (1, 2):
            shutil.rmtree(bundle, ignore_errors=True)
            test_log.write_text(f"{retry_note}\n" if retry_note else "", encoding="utf-8")
            print(f"Simulator {udid} ready ({boot_total}s boot); running xcodebuild (attempt {attempt})…", flush=True)
            exit_code, stall = run_attempt(command, test_log, deadline, env=env)
            reason, remaining = infra_retry_reason(exit_code, stall, test_log.read_text(errors="replace")), deadline - time.monotonic()
            if exit_code == 0 or attempt == 2 or not reason:
                break
            if remaining < MIN_RETRY_BUDGET:
                log_diag(test_log, f"FAIL: {reason}, but only {int(remaining)}s left in budget; not retrying.")
                break
            retry_note = f"INFRA RETRY: {reason}. Rebooting simulator {udid} and retrying once ({int(remaining)}s left)."
            log_diag(test_log, retry_note)
            summary.append(f"- Infra retry after attempt 1: {reason}")
            shutil.copyfile(test_log, logs / "tests-attempt1.log")
            if not shutdown_simulator(udid, logs / "reboot-shutdown.log"):
                raise RuntimeError(f"Simulator {udid} failed to shut down before retry")
            boot_total += boot_simulator(udid, logs, deadline)
        summary[:0] = [f"- Simulator boot: {boot_total}s", f"- Tests (serial, prebooted): {max(0, int(time.monotonic() - start) - boot_total)}s"]
    except (RuntimeError, KeyboardInterrupt) as error:
        log_diag(test_log, "STOP: interrupted; cleaned up xcodebuild and shutting down simulator." if isinstance(error, KeyboardInterrupt) else f"FAIL: {error}")
        exit_code = 130 if isinstance(error, KeyboardInterrupt) else 1
    finally:
        if not shutdown_simulator(udid, logs / "shutdown-after.log"):
            log_diag(test_log, f"FAIL: simulator {udid} failed to shut down cleanly after tests.")
            exit_code = exit_code or 1
        if summary and (dest := env.get("GITHUB_STEP_SUMMARY")):
            with open(dest, "a", encoding="utf-8") as out:
                out.write("\n".join(summary) + "\n")
    return exit_code

if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    sys.exit(main())

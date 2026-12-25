#!/usr/bin/env python3
"""Fail when a Swift file has a comment.

Swift source carries no comments: a decision worth recording goes in docs/adr/, and the
rest is said by the code. The one exception is the `// test-wait: <reason>` line that
ci/check_test_waits.py reads for a wait in HermesMobileTests/. One with no reason, or
beside no wait, is a comment like any other.

PR CI runs it in Tooling Tests; locally:

    python3 ci/check_comments.py
"""

import subprocess
import sys
from pathlib import Path

from check_test_waits import findings, line_finder, scan

REPO = Path(__file__).resolve().parent.parent


def comment_lines(source, waits=False):
    """The 1-based line each comment of `source` starts on. With `waits`, the
    `// test-wait: <reason>` line annotating a wait is left out."""
    line_of = line_finder(source)
    annotated = {at for _, _, reason, at in findings(source) if reason} if waits else set()
    return [line_of(start) for start, _ in scan(source)[2]
            if not (source.startswith("//", start) and line_of(start) in annotated)]


def swift_files():
    """Every Swift file git tracks or would track, relative to the repo."""
    listed = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "*.swift"],
                            cwd=REPO, capture_output=True, text=True, check=True).stdout
    return sorted(path for path in listed.split("\0") if path and (REPO / path).is_file())


def main():
    found = [f"{path}:{line}: comment" for path in swift_files()
             for line in comment_lines((REPO / path).read_text(encoding="utf-8"), path.startswith("HermesMobileTests/"))]
    if found:
        print("\n".join(found))
        print("\nSay it in the code, or record the decision in docs/adr/.", file=sys.stderr)
        return 1
    print("No Swift comments.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

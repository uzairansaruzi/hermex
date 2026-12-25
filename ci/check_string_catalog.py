#!/usr/bin/env python3
"""Fail when Localizable.xcstrings doesn't match the UI strings the compiler extracted.

The app, Live Activity widget, and Notification Service Extension build with
SWIFT_EMIT_LOC_STRINGS=YES, so every Swift compile already writes a `.stringsdata`
file listing the localizable keys that source file uses. This reads those files
from an existing build (no extra build) and fails on a `Localizable` key that
HermesMobile/Resources/Localizable.xcstrings lacks, on a catalog key no target
uses, and on a key the catalog lists twice. Empty translations are
LocalizationCatalogTests' job.

PR CI runs it after the build; locally:

    python3 ci/check_string_catalog.py --derived-data <DerivedData path>
"""

import argparse
from collections import Counter
import json
import os
from pathlib import Path
import sys

REPO = Path(__file__).resolve().parent.parent
CATALOG = REPO / "HermesMobile" / "Resources" / "Localizable.xcstrings"
TABLE = "Localizable"
# Targets that bundle Localizable.xcstrings. The share extension bundles no catalog
# and uses English literals (docs/agents/i18n.md), so its keys are not checked.
TARGETS = ("HermesMobile", "HermesLiveActivityWidget", "HermesNotificationService")


def extracted_keys(derived_data, configuration):
    """Map each extracted Localizable key to {(source path, line): {targets}}."""
    build = Path(derived_data) / "Build" / "Intermediates.noindex" / "HermesMobile.build" / configuration
    keys = {}
    for target in TARGETS:
        # One file per source per architecture; the set collapses the duplicates.
        files = sorted(build.glob(f"{target}.build/Objects-normal/*/*.stringsdata"))
        if not files:
            sys.exit(
                f"error: no .stringsdata files for {target} under {build}.\n"
                "Build the HermesMobile scheme into this DerivedData first, or pass the matching "
                "--configuration (for example Release-iphonesimulator)."
            )
        for path in files:
            data = json.loads(path.read_text())
            source = Path(data.get("source", ""))
            # A source deleted since that build leaves its stale .stringsdata behind locally.
            if source.is_absolute() and not source.exists():
                continue
            for entry in data.get("tables", {}).get(TABLE, []):
                line = entry.get("location", {}).get("startingLine", 0)
                keys.setdefault(entry["key"], {}).setdefault((display_path(source), line), set()).add(target)
    return keys


def display_path(source):
    try:
        return source.relative_to(REPO).as_posix()
    except ValueError:
        return source.as_posix()


def main():
    parser = argparse.ArgumentParser(
        description="Fail when Localizable.xcstrings doesn't match the extracted UI strings.",
        epilog="example: python3 ci/check_string_catalog.py --derived-data DerivedData",
    )
    parser.add_argument("--derived-data", required=True, help="DerivedData path of a finished HermesMobile build")
    parser.add_argument("--configuration", default="Debug-iphonesimulator", help="build products directory name (default: %(default)s)")
    parser.add_argument("--catalog", type=Path, default=CATALOG, help="catalog to check against (default: the repo's Localizable.xcstrings)")
    args = parser.parse_args()

    keys = extracted_keys(args.derived_data, args.configuration)
    # Lists of pairs instead of objects: a dict would hide a key's second copy.
    catalog = dict(json.loads(args.catalog.read_text(), object_pairs_hook=list))["strings"]
    known = Counter(key for key, _ in catalog)
    missing = sorted(keys.keys() - known.keys())
    unused = sorted(known.keys() - keys.keys())
    doubled = sorted(key for key, copies in known.items() if copies > 1)
    if missing:
        report_missing(missing, keys)
    if unused:
        report(unused, "that no target uses. Delete these entries")
    if doubled:
        report(doubled, "twice. Delete one copy of each")
    if missing or unused or doubled:
        return 1
    print(f"Localizable.xcstrings matches all {len(keys)} extracted keys from {', '.join(TARGETS)}.")
    return 0


def report(keys, problem):
    print(f"HermesMobile/Resources/Localizable.xcstrings lists {len(keys)} key(s) {problem}:\n")
    for key in keys:
        print(f"  {json.dumps(key, ensure_ascii=False)}")
    print()


def report_missing(missing, keys):
    annotate = os.environ.get("GITHUB_ACTIONS") == "true"
    print(f"{len(missing)} UI string(s) are missing from HermesMobile/Resources/Localizable.xcstrings:\n")
    for key in missing:
        quoted = json.dumps(key, ensure_ascii=False)
        print(f"  {quoted}")
        for (source, line), targets in sorted(keys[key].items()):
            print(f"    {source}:{line}  [{', '.join(sorted(targets))}]")
            if annotate:
                # Workflow commands treat % as an escape; keys like "%@ of %@" need %25.
                message = f"Missing from Localizable.xcstrings: {quoted}".replace("%", "%25")
                print(f"::error file={source},line={line}::{message}")
    print(
        "\nEach key would ship English-only. Fix one of two ways:\n"
        "  - UI copy: add the key to Localizable.xcstrings with a translation for every shipped\n"
        "    language (\"state\" : \"needs_review\"); follow docs/agents/i18n.md > Editing the catalog.\n"
        "  - Debug-only copy (#if DEBUG): stop extraction with Text(verbatim:) or a plain String.\n"
        "Placeholder- or symbol-only keys belong in the catalog with \"shouldTranslate\" : false.\n"
    )


if __name__ == "__main__":
    sys.exit(main())

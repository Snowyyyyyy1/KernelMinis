#!/usr/bin/env python3
"""
[INPUT]: reads OffloadBridge/offload-inventory.csv, CommandCatalog.swift, MIGRATION.md, and OpenMinis NativeOffloads sources
[OUTPUT]: prints exact audit/catalog/migration parity facts and exits nonzero on a mismatch
[POS]: standalone audit parity checker for Execution/OffloadBridge validation; it does not build or invoke commands
[PROTOCOL]: Update this header on change, then check CLAUDE.md
"""

import csv
import re
import sys
from pathlib import Path

OFFLOAD_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = OFFLOAD_DIR.parents[3]
AUDIT = OFFLOAD_DIR / "offload-inventory.csv"
CATALOG = OFFLOAD_DIR.parent / "Sources/OpenMinisExecution/OffloadBridge/CommandCatalog.swift"
MIGRATION = OFFLOAD_DIR / "MIGRATION.md"
NATIVE_OFFLOADS = REPO_ROOT / "src/ios/NativeOffloads"


def parse_catalog(text):
    start = text.index("public static let all")
    array = text[start:]
    entries = []
    pos = 0
    while True:
        index = array.find("OffloadCommandDescriptor(", pos)
        if index < 0:
            break
        body_start = index + len("OffloadCommandDescriptor(")
        depth = 1
        cursor = body_start
        in_string = False
        escaped = False
        while cursor < len(array) and depth:
            char = array[cursor]
            if in_string:
                if escaped:
                    escaped = False
                elif char == "\\":
                    escaped = True
                elif char == '"':
                    in_string = False
            else:
                if char == '"':
                    in_string = True
                elif char == "(":
                    depth += 1
                elif char == ")":
                    depth -= 1
            cursor += 1
        entries.append(array[body_start:cursor - 1])
        pos = cursor
    return entries


def string_field(entry, name):
    match = re.search(r"\b" + re.escape(name) + r':\s*"((?:\\.|[^"\\])*)"', entry)
    return match.group(1) if match else None


def bool_field(entry, name):
    match = re.search(r"\b" + re.escape(name) + r":\s*(true|false)", entry)
    return match.group(1) if match else "false"


def risk_field(entry):
    match = re.search(r"riskLevel:\s*\.(\w+)", entry)
    return match.group(1) if match else None


def parse_descriptors(text):
    parsed = {}
    for entry in parse_catalog(text):
        name = string_field(entry, "name")
        if not name:
            continue
        parsed[name] = {
            "file": string_field(entry, "legacyImplementation"),
            "risk": risk_field(entry),
            "long": bool_field(entry, "isLongRunning"),
            "binary": bool_field(entry, "requiresBinaryStdio"),
            "relative": bool_field(entry, "usesRelativePaths"),
            "session": bool_field(entry, "requiresSessionContext"),
            "path": bool_field(entry, "requiresPathTranslation"),
        }
    return parsed


def yes_no(value):
    return "true" if value == "yes" else "false"


def main():
    with AUDIT.open(newline="") as handle:
        audit_rows = list(csv.DictReader(handle))
    csv_names = [row["command"] for row in audit_rows]
    catalog_text = CATALOG.read_text()
    catalog = parse_descriptors(catalog_text)
    swift_names = re.findall(r'name: "([^"]+)"', catalog_text)

    failures = []
    print("csv_count", len(csv_names))
    print("swift_count", len(swift_names))
    missing_in_swift = sorted(set(csv_names) - set(catalog))
    extra_in_swift = sorted(set(catalog) - set(csv_names))
    duplicate_in_swift = sorted({name for name in swift_names if swift_names.count(name) > 1})
    print("missing_in_swift", missing_in_swift)
    print("extra_in_swift", extra_in_swift)
    print("duplicate_in_swift", duplicate_in_swift)
    if missing_in_swift or extra_in_swift or duplicate_in_swift or len(catalog) != len(csv_names):
        failures.append("catalog command names differ from audit")

    metadata_problems = []
    comparisons = (
        ("file", "implementation_file", "file"),
        ("risk", "risk_level", "risk"),
        ("long", "long_task", "long"),
        ("binary", "binary_stdio", "binary"),
        ("relative", "cwd_relative_path", "relative"),
        ("session", "fs_context_thread_local", "session"),
        ("path", "path_translation", "path"),
    )
    for row in audit_rows:
        parsed = catalog.get(row["command"])
        if not parsed:
            continue
        for label, audit_key, catalog_key in comparisons:
            expected = row[audit_key] if label in {"file", "risk"} else yes_no(row[audit_key])
            actual = parsed[catalog_key]
            if expected != actual:
                metadata_problems.append((row["command"], label, expected, actual))
    print("catalog_entries", len(catalog))
    print("audit_rows", len(audit_rows))
    print("metadata_problems", metadata_problems)
    if metadata_problems:
        failures.append("catalog metadata differs from audit")

    migration_rows = re.findall(r"^\| `([^`]+)` \| `([^`]+)` \|", MIGRATION.read_text(), re.M)
    migration = {command: symbol for command, symbol in migration_rows}
    migration_names = [command for command, _ in migration_rows]
    missing_in_migration = sorted(set(csv_names) - set(migration))
    extra_in_migration = sorted(set(migration) - set(csv_names))
    duplicate_rows = sorted({name for name in migration_names if migration_names.count(name) > 1})
    missing_symbols = []
    source_texts = {path: path.read_text(errors="replace") for path in NATIVE_OFFLOADS.glob("*.m")}
    for command, symbol in migration.items():
        if not any(re.search(r"\b" + re.escape(symbol) + r"\s*\(", text) for text in source_texts.values()):
            missing_symbols.append((command, symbol))
    print("migration_rows", len(migration_rows))
    print("missing_in_migration", missing_in_migration)
    print("extra_in_migration", extra_in_migration)
    print("duplicate_rows", duplicate_rows)
    print("missing_handler_symbols", missing_symbols)
    if missing_in_migration or extra_in_migration or duplicate_rows or missing_symbols or len(migration_rows) != len(csv_names):
        failures.append("migration map differs from audit or source symbols")

    if failures:
        print("FAIL:", "; ".join(failures))
        return 1
    print("PASS: audit/catalog/migration parity")
    return 0


if __name__ == "__main__":
    sys.exit(main())

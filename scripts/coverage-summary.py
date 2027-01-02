#!/usr/bin/env python3
"""Report line coverage from SwiftPM or Bun as Markdown."""

import argparse
import json
import os
from pathlib import Path


def swift_rows(package, report):
    sources = (package / "Sources").resolve()
    files = json.loads(report.read_text(encoding="utf-8"))["data"][0]["files"]
    rows = {}
    for file in files:
        path = (package / file["filename"]).resolve()
        if not path.is_relative_to(sources):
            continue
        parts = path.relative_to(sources).parts
        if len(parts) < 2 or {"Generated", "Fixtures"}.intersection(parts[:-1]):
            continue
        module = parts[0]
        lines = file["summary"]["lines"]
        covered, total = rows.get(module, (0, 0))
        rows[module] = covered + lines["covered"], total + lines["count"]
    return sorted(rows.items())


def lcov_rows(report):
    host = Path(__file__).resolve().parents[1] / "host"
    rows = []
    record = {}
    for line in report.read_text(encoding="utf-8").splitlines():
        tag, _, value = line.partition(":")
        if tag in {"SF", "LF", "LH"}:
            record[tag] = value
        elif line == "end_of_record":
            path = (host / record["SF"]).resolve()
            if not path.is_relative_to(host / "src/generated") and not path.is_relative_to(host / "test"):
                name = path.relative_to(host) if path.is_relative_to(host) else path
                rows.append((name.as_posix(), (int(record["LH"]), int(record["LF"]))))
            record = {}
    if record:
        raise ValueError("LCOV record missing end_of_record")
    return sorted(rows)


def markdown(name, column, rows):
    def row(label, covered, total):
        percentage = f"{covered / total:.2%}" if total else "—"
        return f"| {label} | {covered} | {total} | {percentage} |"

    lines = [f"### {name} line coverage", "", f"| {column} | Covered | Total | Coverage |", "| --- | ---: | ---: | ---: |"]
    lines.extend(row(label, *counts) for label, counts in rows)
    lines.append(row("Total", sum(counts[0] for _, counts in rows), sum(counts[1] for _, counts in rows)))
    return "\n".join(lines) + "\n\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--swift", nargs=3, metavar=("NAME", "PACKAGE_DIR", "CODECOV_JSON"))
    mode.add_argument("--lcov", nargs=2, metavar=("NAME", "LCOV_PATH"))
    args = parser.parse_args()
    report = Path((args.swift or args.lcov)[-1])
    try:
        if args.swift:
            name, package, _ = args.swift
            summary = markdown(name, "Module", swift_rows(Path(package), report))
        else:
            name, _ = args.lcov
            summary = markdown(name, "File", lcov_rows(report))
    except (OSError, ValueError, KeyError, TypeError, IndexError) as error:
        parser.exit(1, f"{report}: {error}\n")
    print(summary, end="")
    if summary_path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with Path(summary_path).open("a", encoding="utf-8") as output:
            output.write(summary)


if __name__ == "__main__":
    main()

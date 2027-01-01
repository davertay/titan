#!/usr/bin/env python3
"""Limit comment length and bare issue references in Swift files.

Usage: lint-comments.py [files ...]   (defaults to every Swift file in the repo)
"""

import re
import subprocess
import sys
from pathlib import Path

MAX_LINES = 3
MAX_PUBLIC_DOC_LINES = 10

EXCLUDED_DIRS = {".build", "build", ".swiftpm", "DerivedData", ".derivedData", "Generated", "archive"}
ALLOW_MARKER = "lint:allow-long-comment"
ALLOW = re.compile(rf"^///?\s*{ALLOW_MARKER}\s+\S")
DIRECTIVE = re.compile(r"^//\s*(MARK:|swift-tools-version|swift-format-ignore)")
ATTRIBUTE = r"@\w+(?:\(.*?\))?"
ATTRIBUTES_ONLY = re.compile(rf"^(?:{ATTRIBUTE}\s*)+$")
PUBLIC_DECLARATION = re.compile(rf"^(?:{ATTRIBUTE}\s+|\w+(?:\(\w+\))?\s+)*?(?:public|open)\s")
STRING_LITERAL = re.compile(r'"(?:\\.|[^"\\])*"')
URL_OR_CODE_SPAN = re.compile(r"https?://\S+|`[^`]*`")
ISSUE_REFERENCE = re.compile(r"#\d+\b")


def swift_files():
    listed = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.swift"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    paths = sorted({Path(name) for name in listed.split("\0") if name})
    return [p for p in paths if p.is_file() and not EXCLUDED_DIRS & set(p.parts)]


def documents_public_api(block, following):
    if not all(line.startswith("///") for line in block):
        return False
    for line in following:
        if not ATTRIBUTES_ONLY.match(line):
            return bool(PUBLIC_DECLARATION.match(line))
    return False


def check_block(block, following):
    counted = [line for line in block if ALLOW_MARKER not in line]
    if any(ALLOW.match(line) for line in block):
        return None
    limit = MAX_PUBLIC_DOC_LINES if documents_public_api(counted, following) else MAX_LINES
    if len(counted) <= limit:
        return None
    return (
        f"comment is {len(counted)} lines, limit is {limit}. Keep only what the code can't show; "
        f"move rationale to the commit, PR or an ADR"
    )


def check(text):
    lines = [line.strip() for line in text.splitlines()]
    problems = []
    block = []
    in_string = False

    for index, line in enumerate(lines + [""]):
        is_comment = not in_string and line.startswith("//")

        if is_comment and not DIRECTIVE.match(line):
            block.append(line)
        elif block:
            problem = check_block(block, lines[index:])
            if problem:
                problems.append((index - len(block) + 1, problem))
            block = []

        if is_comment:
            comment = line
        else:
            _, _, comment = ("", "", "") if in_string else STRING_LITERAL.sub("", line).partition("//")
            if line.count('"""') % 2:
                in_string = not in_string

        if ISSUE_REFERENCE.search(URL_OR_CODE_SPAN.sub("", comment)):
            problems.append((index + 1, "bare issue reference in comment. State the fact instead, or use a full URL"))

    return sorted(problems)


def main():
    paths = [Path(arg) for arg in sys.argv[1:]] or swift_files()
    failed = False
    for path in paths:
        for line, message in check(path.read_text(encoding="utf-8")):
            failed = True
            print(f"{path}:{line}: error: {message}", file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

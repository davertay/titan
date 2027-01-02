#!/usr/bin/env python3
"""Tests for coverage-summary.py. Run them with `make test-scripts`."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("coverage-summary.py")


class CoverageSummaryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.report = self.directory / "report"

    def run_summary(self, *args, summary=""):
        return subprocess.run(
            [SCRIPT, *args, self.report], capture_output=True, text=True,
            env={**os.environ, "GITHUB_STEP_SUMMARY": str(summary)},
        )

    def test_swift_groups_owned_sources_and_excludes_generated_and_fixtures(self):
        package = self.directory / "daemon"
        files = [
            (package / "Sources/HostProtocol/Handshake.swift", 3, 4),
            (Path("Sources/HostProtocol/Messages/Request.swift"), 1, 6),
            (package / "Sources/TitanDaemon/Server.swift", 6, 10),
            (package / "Sources/HostProtocol/Generated/Types.swift", 50, 50),
            (package / "Sources/TitanDaemon/Nested/Fixtures/Sample.swift", 50, 50),
            (package / "Tests/HostProtocolTests/HandshakeTests.swift", 50, 50),
            (package / "Sources/../../core/Sources/Core/State.swift", 50, 50),
        ]
        self.report.write_text(json.dumps({"data": [{"files": [
            {"filename": str(path), "summary": {"lines": {"covered": covered, "count": total}}}
            for path, covered, total in files
        ]}]}), encoding="utf-8")
        result = self.run_summary("--swift", "Daemon (Swift)", package)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            "### Daemon (Swift) line coverage",
            "",
            "| Module | Covered | Total | Coverage |",
            "| --- | ---: | ---: | ---: |",
            "| HostProtocol | 4 | 10 | 40.00% |",
            "| TitanDaemon | 6 | 10 | 60.00% |",
            "| Total | 10 | 20 | 50.00% |",
            "",
        ])

    def test_lcov_excludes_generated_and_tests_and_appends_summary(self):
        files = [
            ("src/session.ts", 3, 4),
            ("src/stderr.ts", 0, 1),
            ("src/generated/host-protocol.ts", 50, 50),
            ("test/fixtures/sample.ts", 50, 50),
            ("test/session.test.ts", 50, 50),
        ]
        self.report.write_text("".join(
            f"TN:\nSF:{path}\nDA:1,1\nLF:{total}\nLH:{covered}\nend_of_record\n"
            for path, covered, total in files
        ), encoding="utf-8")
        summary = self.directory / "summary.md"
        summary.write_text("Existing summary\n\n", encoding="utf-8")
        result = self.run_summary("--lcov", "Host (TypeScript)", summary=summary)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            "### Host (TypeScript) line coverage",
            "",
            "| File | Covered | Total | Coverage |",
            "| --- | ---: | ---: | ---: |",
            "| src/session.ts | 3 | 4 | 75.00% |",
            "| src/stderr.ts | 0 | 1 | 0.00% |",
            "| Total | 3 | 5 | 60.00% |",
            "",
        ])
        self.assertEqual(summary.read_text(encoding="utf-8"), "Existing summary\n\n" + result.stdout)

    def test_empty_reports_show_no_coverage(self):
        for args, content in [
            (("--swift", "Core", self.directory), '{"data":[{"files":[]}]}'),
            (("--lcov", "Host"), ""),
        ]:
            with self.subTest(mode=args[0]):
                self.report.write_text(content, encoding="utf-8")
                result = self.run_summary(*args)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("| Total | 0 | 0 | — |", result.stdout)

    def test_invalid_reports_fail_without_writing_a_summary(self):
        for args, content in [
            (("--swift", "Core", self.directory), "not JSON"),
            (("--lcov", "Host"), "SF:src/session.ts\nLF:4\nLH:3\n"),
        ]:
            with self.subTest(mode=args[0]):
                self.report.write_text(content, encoding="utf-8")
                summary = self.directory / "summary.md"
                result = self.run_summary(*args, summary=summary)
                self.assertEqual(result.returncode, 1)
                self.assertIn(str(self.report), result.stderr)
                self.assertFalse(summary.exists())


if __name__ == "__main__":
    unittest.main()

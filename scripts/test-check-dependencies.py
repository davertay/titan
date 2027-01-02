#!/usr/bin/env python3
"""Tests for check-dependencies.py. Run them with `make test-scripts`."""

import json
import subprocess
import tempfile
import unittest
from pathlib import Path

CHECKER = Path(__file__).with_name("check-dependencies.py").resolve()
WORKSPACE_LOCK = "titan.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"


class DependencyCheckTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for package, requirement in (("core", "exact"), ("daemon", "from"), ("features", "from")):
            self.write_manifest(package, requirement, "1.12.0")
            self.write_lock(f"{package}/Package.resolved", version="1.12.0")
        self.write_lock(WORKSPACE_LOCK, version="1.12.0")
        self.host = {"packageManager": "bun@1.4.5", "devDependencies": {"@types/bun": "1.4.5"}}
        self.write_json("host/package.json", self.host)

    def write(self, path, text):
        destination = self.root / path
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(text, encoding="utf-8")

    def write_json(self, path, content):
        self.write(path, json.dumps(content))

    def write_manifest(self, package, requirement, version, extra=""):
        url = "https://github.com/example/Shared.git" if package == "core" else "https://github.com/example/shared/"
        self.write(
            f"{package}/Package.swift",
            f'''import PackageDescription
let package = Package(name: "{package}", dependencies: [
    .package(
        url: "{url}", // shared with Core
        {requirement}: "{version}"
    ),
    {extra}
])
''',
        )

    def write_lock(self, path, **shared_state):
        self.write_json(path, {"version": 3, "pins": [{"identity": "shared", "state": shared_state}]})

    def check(self, *errors):
        result = subprocess.run([str(CHECKER), "--root", str(self.root)], capture_output=True, text=True)
        self.assertEqual(result.returncode, bool(errors), result.stderr)
        for error in errors:
            self.assertIn(error, result.stderr)
        if not errors:
            self.assertEqual(result.stderr, "")
        self.assertEqual(result.stdout, "")
        return result.stderr

    def test_current_convention_and_url_normalization(self):
        self.check()

    def test_shared_dependency_must_use_from_outside_core(self):
        for package in ("daemon", "features"):
            with self.subTest(package=package):
                self.write_manifest(package, "exact", "1.12.0")
                self.check(f"{package}/Package.swift:", "must use from:")
                self.write_manifest(package, "from", "1.12.0")

    def test_shared_dependency_must_use_exact_in_core(self):
        self.write_manifest("core", "from", "1.12.0")
        self.check("core/Package.swift:", "must use exact:")

    def test_minimum_must_include_core_exact_version(self):
        self.write_manifest("daemon", "from", "1.9.0")
        self.check()
        for minimum in ("1.13.0", "0.12.0", "2.0.0"):
            with self.subTest(minimum=minimum):
                self.write_manifest("daemon", "from", minimum)
                self.check("daemon/Package.swift:", f"from: '{minimum}' does not include core/Package.swift")

    def test_unshared_exact_pin_and_commented_out_requirement(self):
        self.write_manifest(
            "daemon",
            "from",
            "1.12.0",
            '''.package(url: "https://github.com/example/unshared.git", exact: "2.0.0"),
    /* .package(url: "https://github.com/example/shared.git", exact: "1.12.0"), */''',
        )
        path = "daemon/Package.resolved"
        lock = json.loads((self.root / path).read_text(encoding="utf-8"))
        lock["pins"].append({"identity": "unshared", "state": {"version": "2.0.0"}})
        self.write_json(path, lock)
        self.check()

    def test_version_drift_across_locks_including_workspace(self):
        for path in ("daemon/Package.resolved", "features/Package.resolved", WORKSPACE_LOCK):
            with self.subTest(path=path):
                self.write_lock(path, version="1.13.0")
                self.check(
                    f"{path}: shared resolves to version 1.13.0, but core/Package.resolved has version 1.12.0",
                    "Run `make resolve`",
                )
                self.write_lock(path, version="1.12.0")

    def test_version_drift_does_not_also_report_revision_drift(self):
        self.write_lock("core/Package.resolved", version="1.12.0", revision="first")
        for state, actual in (({"version": "1.13.0"}, "version 1.13.0"), ({}, "no version")):
            with self.subTest(state=state):
                self.write_lock(WORKSPACE_LOCK, **state, revision="second")
                errors = self.check(
                    f"{WORKSPACE_LOCK}: shared resolves to {actual}, but core/Package.resolved has version 1.12.0",
                    "raise its from: minimum in daemon/Package.swift or features/Package.swift",
                )
                self.assertEqual(errors.count("error: "), 1)

    def test_revision_drift_without_version(self):
        self.write_lock(WORKSPACE_LOCK, revision="old")
        self.write_lock("features/Package.resolved", revision="new")
        for package in ("core", "daemon"):
            (self.root / package / "Package.resolved").unlink()
        self.check(f"{WORKSPACE_LOCK}: shared resolves to revision old, but features/Package.resolved has revision new")

    def test_revision_drift_with_same_version(self):
        self.write_lock("daemon/Package.resolved", version="1.12.0", revision="first")
        self.write_lock("features/Package.resolved", version="1.12.0", revision="first")
        self.check()
        self.write_lock("features/Package.resolved", version="1.12.0", revision="second")
        self.check(
            "features/Package.resolved: shared resolves to revision second, but daemon/Package.resolved has revision first",
            "Run `make resolve`",
        )

    def test_lock_must_match_exact_pin(self):
        self.write_manifest("core", "exact", "1.13.0")
        self.check("core/Package.resolved: shared is resolved to version 1.12.0", "requires exact: '1.13.0'", "Run `make resolve`")

    def test_missing_locks_are_optional(self):
        for path in self.root.rglob("Package.resolved"):
            path.unlink()
        self.check()

    def test_invalid_lock_has_file_specific_error(self):
        self.write("core/Package.resolved", "{")
        self.check("error: core/Package.resolved:")

    def test_bun_requires_a_pinned_package_manager(self):
        for manager in (None, "npm@1.4.5", "bun@latest", "bun@^1.4.5"):
            with self.subTest(manager=manager):
                self.host.pop("packageManager", None)
                if manager is not None:
                    self.host["packageManager"] = manager
                self.write_json("host/package.json", self.host)
                self.check("host/package.json: packageManager must pin Bun as bun@<version>")

    def test_bun_types_must_equal_pinned_version(self):
        for types in (None, "1.4.4", "^1.4.5"):
            with self.subTest(types=types):
                self.host["devDependencies"] = {} if types is None else {"@types/bun": types}
                self.write_json("host/package.json", self.host)
                self.check("host/package.json: devDependencies @types/bun must equal the pinned Bun version 1.4.5")


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Check Swift package pins and Bun typings without resolving dependencies."""

import argparse
import json
import re
import sys
from pathlib import Path

MANIFESTS = tuple(Path(package, "Package.swift") for package in ("core", "daemon", "features"))
WORKSPACE_LOCK = Path("titan.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
RESOLVE_HINT = (
    "Run `make resolve` to refresh the Swift lockfiles. If a shared test-only dependency still lags, "
    "raise its from: minimum in daemon/Package.swift or features/Package.swift to match core/Package.swift "
    "and run `make resolve` again."
)
SWIFT_COMMENT_OR_STRING = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*.*?\*/', re.DOTALL)
PACKAGE_URL = re.compile(r'\.package\s*\(\s*(?:name\s*:\s*"[^"]+"\s*,\s*)?url\s*:\s*"([^"]+)"\s*,')
PACKAGE_REQUIREMENT = re.compile(r'\s*(\w+)\s*:\s*"([^"]+)"\s*[,)]')
VERSION = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([\w.-]+))?(?:\+[\w.-]+)?")


def read_text(root, path):
    try:
        return (root / path).read_text(encoding="utf-8")
    except (OSError, ValueError) as error:
        raise ValueError(f"{path}: cannot read file: {error}") from error


def read_json(root, path):
    try:
        return json.loads(read_text(root, path))
    except json.JSONDecodeError as error:
        raise ValueError(f"{path}: {error}") from error


def manifest_requirements(root, path):
    text = SWIFT_COMMENT_OR_STRING.sub(
        lambda match: match[0] if match[0].startswith('"') else " ", read_text(root, path)
    )
    requirements = {}
    for package in PACKAGE_URL.finditer(text):
        url = package[1].lower().rstrip("/").removesuffix(".git")
        requirement = PACKAGE_REQUIREMENT.match(text, package.end())
        requirements[url] = requirement.groups() if requirement else (None, None)
    return requirements


def version_key(version):
    match = VERSION.fullmatch(version)
    if not match:
        return None
    major, minor, patch, prerelease = match.groups()
    identifiers = tuple(
        (0, int(part)) if part.isdigit() else (1, part)
        for part in prerelease.split(".")
    ) if prerelease else ()
    return int(major), int(minor), int(patch), prerelease is None, identifiers


def check_shared_requirements(manifests):
    core_path, *other_paths = MANIFESTS
    core = manifests[core_path]
    for path in other_paths:
        for url, (requirement, minimum) in manifests[path].items():
            if url not in core:
                continue
            core_requirement, exact = core[url]
            if core_requirement != "exact":
                yield f"{core_path}: {url} is shared with {path} and must use exact:"
            if requirement != "from":
                yield f"{path}: {url} is shared with {core_path} and must use from:"
            if core_requirement != "exact" or requirement != "from":
                continue
            pinned_version, minimum_version = version_key(exact), version_key(minimum)
            if not pinned_version:
                yield f"{core_path}: {url} exact: must be a semantic version, got {exact!r}"
            if not minimum_version:
                yield f"{path}: {url} from: must be a semantic version, got {minimum!r}"
            if pinned_version and minimum_version and (
                minimum_version[0] != pinned_version[0] or minimum_version > pinned_version
            ):
                yield f"{path}: {url} from: {minimum!r} does not include {core_path} exact: {exact!r}"


def resolved_pins(root, path):
    data = read_json(root, path)
    pins = {}
    try:
        for pin in data["pins"]:
            identity, state = pin["identity"], pin["state"]
            if not isinstance(identity, str):
                raise ValueError("expected a package identity")
            version, revision = state.get("version"), state.get("revision")
            for kind, value in (("version", version), ("revision", revision)):
                if value is not None and (not isinstance(value, str) or not value):
                    raise ValueError(f"{identity}: invalid {kind}")
            if version is None and revision is None:
                raise ValueError(f"{identity}: expected a version or revision")
            pins[identity.lower()] = (version, revision)
    except (AttributeError, KeyError, TypeError, ValueError) as error:
        raise ValueError(f"{path}: invalid resolved pins: {error}") from error
    return pins


def check_resolved(root, manifests):
    seen = {}
    paths = {path.with_suffix(".resolved"): requirements for path, requirements in manifests.items()}
    paths[WORKSPACE_LOCK] = {}
    for path, requirements in paths.items():
        if not (root / path).exists():
            continue
        pins = resolved_pins(root, path)
        for identity, (version, revision) in pins.items():
            first_path, first_version, first_revision = seen.setdefault(identity, (path, version, revision))
            if version != first_version:
                actual = f"version {version}" if version is not None else "no version"
                expected = f"version {first_version}" if first_version is not None else "no version"
                yield f"{path}: {identity} resolves to {actual}, but {first_path} has {expected}"
            elif revision is not None and first_revision is not None and revision != first_revision:
                yield f"{path}: {identity} resolves to revision {revision}, but {first_path} has revision {first_revision}"
            elif first_revision is None and revision is not None:
                seen[identity] = (path, version, revision)
        for url, (requirement, exact) in requirements.items():
            if requirement != "exact":
                continue
            identity = url.rsplit("/", 1)[-1]
            version, revision = pins.get(identity, (None, None))
            if version != exact:
                actual = "missing"
                if version is not None:
                    actual = f"resolved to version {version}"
                elif revision is not None:
                    actual = f"resolved to revision {revision}"
                manifest = path.with_suffix(".swift")
                yield f"{path}: {identity} is {actual}; {manifest} requires exact: {exact!r}"


def check_bun(root):
    path = Path("host/package.json")
    data = read_json(root, path)
    if not isinstance(data, dict):
        raise ValueError(f"{path}: expected a JSON object")
    manager = data.get("packageManager")
    if not isinstance(manager, str) or not manager.startswith("bun@") or not VERSION.fullmatch(manager[4:]):
        yield f"{path}: packageManager must pin Bun as bun@<version>"
        return
    version = manager[4:]
    dev_dependencies = data.get("devDependencies")
    types = dev_dependencies.get("@types/bun") if isinstance(dev_dependencies, dict) else None
    if types != version:
        actual = "missing" if types is None else repr(types)
        yield f"{path}: devDependencies @types/bun must equal the pinned Bun version {version}; got {actual}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    root = parser.parse_args().root
    failed = False
    try:
        manifests = {path: manifest_requirements(root, path) for path in MANIFESTS}
        checks = (
            (check_shared_requirements(manifests), None),
            (check_resolved(root, manifests), RESOLVE_HINT),
            (check_bun(root), None),
        )
        for check, hint in checks:
            has_errors = False
            for problem in check:
                print(f"error: {problem}", file=sys.stderr)
                has_errors = True
            if has_errors and hint:
                print(f"hint: {hint}", file=sys.stderr)
            failed |= has_errors
    except ValueError as error:
        print(f"error: {error}", file=sys.stderr)
        failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())

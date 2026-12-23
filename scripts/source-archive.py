#!/usr/bin/env python3
"""Check the Git index and optionally export those exact bytes, without Git history."""

import argparse
import hashlib
import io
from pathlib import Path, PurePosixPath
import posixpath
import re
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parent.parent
REQUIRED = {
    ".gitattributes", ".gitignore", "CHANGELOG.md", "CODE_OF_CONDUCT.md",
    "CONTRIBUTING.md", "DEPENDENCIES.md", "LICENSE", "LOCALIZATION.md",
    "MacPref.command", "Package.swift", "README.md", "README.zh-CN.md",
    "SECURITY.md", "VALIDATION.md", "VERSION", "Resources/MacPref.entitlements",
    "Sources/MacPrefApp/Launcher.swift", "Sources/MacPrefCore/Domain.swift",
    "Sources/MacPrefHelper/main.swift", "Sources/FixtureBuilder/main.swift",
    "Tests/TestFixtures/Fixtures.swift", "scripts/build.sh", "scripts/test.sh",
    "scripts/source-archive.py", "scripts/verify.sh", ".github/workflows/ci.yml",
}
ALLOWED = re.compile(
    r"(?:Sources|Tests)/(?:[\w.-]+/)*[\w.-]+\.(?:swift|js|strings|stringsdict)"
    r"|Resources/[\w-]+\.lproj/InfoPlist\.strings"
    r"|scripts/[\w-]+\.(?:swift|sh|py)"
    r"|docs/[\w-]+\.md|docs/images/open-with-(?:zh-Hans|en)\.png"
    r"|\.github/(?:ISSUE_TEMPLATE/|workflows/)?[\w-]+\.(?:yml|md)"
)
PRIVATE = re.compile(
    rb"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----"
    rb"|(?:gh[pousr]_|github_pat_|sk-live-|xox[baprs]-)[A-Za-z0-9_-]{20,}"
    rb"|(?:AKIA|ASIA)[A-Z0-9]{16}\b"
    rb"|/Users/(?!example/|\d+/)[A-Za-z0-9_.-]+/"
    rb"|/var/folders/[a-z0-9]{2}/[a-z0-9_-]{12,}"
    rb"|https?://[^/\s]+:[^/\s]+@"
)


def git(*args, data=None):
    return subprocess.run(["git", *args], cwd=ROOT, input=data,
                          stdout=subprocess.PIPE, check=True).stdout


def staged_files():
    if git("diff", "--name-only", "-z") or git("ls-files", "--others", "--exclude-standard", "-z"):
        raise ValueError("Review and stage pending source changes before exporting.")
    entries = {}
    for record in git("ls-files", "--stage", "-z").split(b"\0"):
        if not record:
            continue
        meta, raw = record.split(b"\t", 1)
        mode, oid, stage = meta.split()
        name = raw.decode("utf-8")
        if stage != b"0" or mode not in (b"100644", b"100755"):
            raise ValueError(f"Unexpected link, submodule or unresolved file: {name!r}")
        if name not in REQUIRED and not ALLOWED.fullmatch(name):
            raise ValueError(f"Review unexpected source path: {name!r}")
        if any(part.startswith(".") and part != ".github" for part in PurePosixPath(name).parts[:-1]):
            raise ValueError(f"Hidden source path: {name!r}")
        entries[name] = (oid, int(mode, 8))

    missing = REQUIRED.difference(entries)
    if missing:
        raise ValueError("Missing files: " + ", ".join(sorted(missing)))
    batch = b"".join(oid + b"\n" for oid, _ in entries.values())
    blobs = io.BytesIO(git("cat-file", "--batch", data=batch))
    for name, (oid, mode) in entries.items():
        actual, kind, size = blobs.readline().split()
        content = blobs.read(int(size))
        if actual != oid or kind != b"blob" or len(content) != int(size) or blobs.read(1) != b"\n":
            raise ValueError(f"Could not read staged file: {name}")
        if PRIVATE.search(content):
            raise ValueError(f"Check possible credentials or a local path in {name}")
        if name.endswith(".png"):
            if not content.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError(f"Expected screenshot PNG: {name}")
        else:
            if b"\0" in content:
                raise ValueError(f"Unexpected binary data: {name}")
            text = content.decode("utf-8")
            if name.endswith(".md"):
                for link in re.findall(r"\]\(([^)\s]+)\)", text):
                    path = link.partition("#")[0]
                    if not path or path.startswith(("https://", "http://")):
                        continue
                    dest = (PurePosixPath(name).parent / path).as_posix()
                    dest = posixpath.normpath(dest)
                    if dest not in entries and not any(p.startswith(dest + "/") for p in entries):
                        raise ValueError(f"Missing link target in {name}: {path}")
        yield name, mode, content


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="Create a new source ZIP at this path.")
    args = parser.parse_args()
    files = list(staged_files())
    version = next(data.strip() for name, _, data in files if name == "VERSION")
    if version != b"0.1.0":
        raise ValueError("Expected VERSION 0.1.0")
    print(f"Checked {len(files)} staged source files.")
    if not args.output:
        return
    output = args.output
    if output.suffix != ".zip":
        raise ValueError("Use a .zip file name.")
    output.parent.mkdir(parents=True, exist_ok=True)
    # Fixed timestamps, Unix modes and sorted paths keep repeated exports comparable.
    with zipfile.ZipFile(output, "x") as archive:
        for name, mode, content in sorted(files):
            entry = zipfile.ZipInfo(f"MacPref-{version.decode()}/{name}")
            entry.create_system = 3
            entry.external_attr = mode << 16
            archive.writestr(entry, content, compress_type=zipfile.ZIP_DEFLATED)
    print(f"{hashlib.sha256(output.read_bytes()).hexdigest()}  {output.name}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Source check failed: {error}")

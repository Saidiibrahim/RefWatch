#!/usr/bin/env python3
"""Check explicitly selected Swift files once, outside the app build graph."""

import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def selected_files():
    paths = sys.argv[1:]
    if not paths:
        file_list = os.environ.get("SWIFT_LINT_FILELIST")
        if not file_list:
            sys.exit("Pass Swift source paths or set SWIFT_LINT_FILELIST.")
        paths = Path(file_list).read_text(encoding="utf-8").splitlines()

    result = {}
    for name in paths:
        if not name.strip():
            continue
        path = (ROOT / name).resolve()
        if not path.is_relative_to(ROOT) or path.suffix != ".swift" or not path.is_file():
            sys.exit("Expected existing Swift source files inside this checkout.")
        result[str(path)] = None
    return list(result)


def main():
    paths = selected_files()
    if not paths:
        print("No changed Swift files.")
        return 0

    lint = subprocess.run(
        ["swiftlint", "lint", "--config", ".swiftlint.yml", "--quiet", "--force-exclude", *paths],
        cwd=ROOT, stderr=subprocess.PIPE, text=True,
    )
    # SwiftLint exits 1 for a selection containing only excluded files.
    excluded = lint.stderr.startswith("Error: No lintable files found at paths:") and lint.returncode == 1
    if not excluded:
        sys.stderr.write(lint.stderr)
        if lint.returncode:
            return lint.returncode
    return subprocess.call(["swiftformat", "--lint", "--config", ".swiftformat", *paths], cwd=ROOT)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except OSError as error:
        sys.exit(f"Swift checks could not run: {error.strerror} ({error.filename})")

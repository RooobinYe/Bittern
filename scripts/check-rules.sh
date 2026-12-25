#!/bin/bash
# Deterministic architecture and test-isolation checks for Bittern.
# Runs locally in <1s and in CI without booting Xcode.
set -euo pipefail

cd "$(dirname "$0")/.."

python3 -I - <<'PY'
import pathlib
import re
import sys

ROOT = pathlib.Path(".")
violations: list[str] = []


def strip_comments(source: str) -> str:
    """Replace Swift // and nested /* ... */ comments with spaces, preserving newlines."""
    out: list[str] = []
    i = 0
    n = len(source)
    block_depth = 0
    in_line_comment = False
    in_string = False

    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""

        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                out.append("\n")
            else:
                out.append(" ")
            i += 1
            continue

        if block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                out.append("  ")
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                out.append("  ")
                i += 2
            else:
                out.append("\n" if ch == "\n" else " ")
                i += 1
            continue

        if in_string:
            if ch == "\\" and i + 1 < n:
                out.append(ch)
                out.append(nxt)
                i += 2
            else:
                if ch == '"':
                    in_string = False
                out.append(ch)
                i += 1
            continue

        if ch == "/" and nxt == "/":
            in_line_comment = True
            out.append("  ")
            i += 2
        elif ch == "/" and nxt == "*":
            block_depth = 1
            out.append("  ")
            i += 2
        elif ch == '"':
            in_string = True
            out.append(ch)
            i += 1
        else:
            out.append(ch)
            i += 1

    return "".join(out)


def swift_files(directory: str) -> list[pathlib.Path]:
    base = ROOT / directory
    if not base.exists():
        return []
    return sorted(base.rglob("*.swift"))


def record(path: pathlib.Path, line: int, rule: str, detail: str) -> None:
    violations.append(f"{path.as_posix()}:{line}: [{rule}] {detail}")


# 1. Domain/ may only import Foundation.
IMPORT_RE = re.compile(
    r"^\s*(?:(?:@\w+\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?([A-Za-z_][A-Za-z0-9_]*))"
)
for path in swift_files("Bittern/Domain"):
    cleaned = strip_comments(path.read_text(encoding="utf-8"))
    for lineno, line in enumerate(cleaned.splitlines(), 1):
        match = IMPORT_RE.match(line)
        if match and match.group(1) != "Foundation":
            record(
                path,
                lineno,
                "domain-foundation-only",
                f"Domain/ may only import Foundation (found 'import {match.group(1)}'). Move non-Foundation code out of Domain/.",
            )


# 2. Network clients and LivePortfolioRepository may only be instantiated in App/AppDependencies.swift.
CLIENT_CREATION_RE = re.compile(
    r"\b(SnapTradeClient|TradingViewClient|LogoClient|LivePortfolioRepository)\s*\(|\b(URLSession\.shared)\b"
)
APP_DEPS = pathlib.Path("Bittern/App/AppDependencies.swift")
for path in swift_files("Bittern"):
    if path == APP_DEPS:
        continue
    cleaned = strip_comments(path.read_text(encoding="utf-8"))
    for lineno, line in enumerate(cleaned.splitlines(), 1):
        for match in CLIENT_CREATION_RE.finditer(line):
            symbol = match.group(1) or match.group(2)
            record(
                path,
                lineno,
                "client-creation-boundary",
                f"Do not create/access '{symbol}' outside Bittern/App/AppDependencies.swift. Inject dependencies instead.",
            )


# 3. Features/ must not depend on concrete client/repository implementations.
FEATURES_FORBIDDEN_RE = re.compile(
    r"\b(LivePortfolioRepository|SnapTradeClient|TradingViewClient|LogoClient)\b|\b(URLSession\.shared)\b"
)
for path in swift_files("Bittern/Features"):
    cleaned = strip_comments(path.read_text(encoding="utf-8"))
    for lineno, line in enumerate(cleaned.splitlines(), 1):
        for match in FEATURES_FORBIDDEN_RE.finditer(line):
            symbol = match.group(1) or match.group(2)
            record(
                path,
                lineno,
                "features-layer-boundary",
                f"Features/ must not reference concrete Data type '{symbol}'. Read PortfolioRepository or LogoSource from the SwiftUI environment.",
            )


# 4. Tests must not touch the default Keychain CredentialsStore or global PortfolioCache.
TEST_FORBIDDEN_RE = re.compile(
    r"\bCredentialsStore\s*\(\s*\)|\bKeychainCredentialsStorage\b|\bPortfolioCache\s*\.\s*(?:load|loadAsync|save|flush|clear)\b"
)
for path in swift_files("BitternTests"):
    cleaned = strip_comments(path.read_text(encoding="utf-8"))
    for lineno, line in enumerate(cleaned.splitlines(), 1):
        for match in TEST_FORBIDDEN_RE.finditer(line):
            symbol = match.group(0)
            record(
                path,
                lineno,
                "test-isolation",
                f"Tests must not use '{symbol}'. Inject an in-memory CredentialsStorage or isolated PortfolioCacheWriter instead.",
            )


if violations:
    print("Rule check failed:\n", file=sys.stderr)
    for item in violations:
        print(f"  {item}", file=sys.stderr)
    sys.exit(1)

print("All architecture and test-isolation rules passed.")
PY

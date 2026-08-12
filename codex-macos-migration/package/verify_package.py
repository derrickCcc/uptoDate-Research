#!/usr/bin/env python3
"""Run offline integrity and secret checks for the migration package."""

from __future__ import annotations

import hashlib
import json
import re
import sys
import tomllib
from pathlib import Path


ROOT = Path(__file__).resolve().parent
FORBIDDEN_PARTS = {"auth.json", "sessions", "archived_sessions", "memories", "attachments", "cache", "logs", "sqlite"}
TEXT_SUFFIXES = {".py", ".toml", ".json", ".md", ".yaml", ".yml", ".sh", ".ps1", ".txt"}
SECRET_PATTERNS = {
    "Windows user path": re.compile(r"(?i)C:\\Users\\Smart_Chen"),
    "OpenAI-style key": re.compile(r"\bsk-[A-Za-z0-9_-]{16,}"),
    "assigned API key": re.compile(r"(?i)(?:OPENAI_API_KEY|api[_-]?key)\s*[=:]\s*['\"]?[A-Za-z0-9_-]{8,}"),
    "bearer token": re.compile(r"(?i)Authorization\s*[:=]\s*Bearer\s+[A-Za-z0-9._-]{8,}"),
}


def main() -> None:
    failures: list[str] = []
    files = sorted(path for path in ROOT.rglob("*") if path.is_file() and not path.name.endswith(".pyc"))
    for path in files:
        lower_parts = {part.lower() for part in path.relative_to(ROOT).parts}
        forbidden = lower_parts & FORBIDDEN_PARTS
        if forbidden:
            failures.append(f"forbidden path {path}: {sorted(forbidden)}")
        if path.suffix.lower() in TEXT_SUFFIXES:
            text = path.read_text(encoding="utf-8", errors="ignore")
            for label, pattern in SECRET_PATTERNS.items():
                if pattern.search(text):
                    failures.append(f"{label} found in {path}")

    tomllib.loads((ROOT / "payload" / "config.portable.toml").read_text(encoding="utf-8"))
    json.loads((ROOT / "payload" / "project-addon" / ".codex" / "hooks.json").read_text(encoding="utf-8"))

    manifest_rows = []
    for path in files:
        if path.name == "PACKAGE-SHA256SUMS.txt":
            continue
        manifest_rows.append(f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.relative_to(ROOT).as_posix()}")
    (ROOT / "PACKAGE-SHA256SUMS.txt").write_text("\n".join(manifest_rows) + "\n", encoding="utf-8", newline="\n")

    if failures:
        print("\n".join(failures), file=sys.stderr)
        raise SystemExit(1)
    print(f"Package verification passed: {len(files)} files checked.")


if __name__ == "__main__":
    main()

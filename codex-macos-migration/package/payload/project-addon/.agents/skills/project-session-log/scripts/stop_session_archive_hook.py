#!/usr/bin/env python3
"""Codex Stop hook for project-local session archiving."""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

from archive_session import archive, locate_transcript


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--project-root", type=Path, default=Path(__file__).resolve().parents[4])
    return parser.parse_args()


def respond(message: str) -> None:
    print(json.dumps({"systemMessage": message}, ensure_ascii=False))


def main() -> None:
    if hasattr(sys.stdin, "reconfigure"):
        sys.stdin.reconfigure(encoding="utf-8")
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    try:
        args = parse_args()
        raw = sys.stdin.read().lstrip("\ufeff").strip()
        if not raw:
            raise ValueError("Hook input is empty.")
        hook_input = json.loads(raw)
        if hook_input.get("hook_event_name") != "Stop":
            raise ValueError("Unexpected hook event.")
        session_id = str(hook_input.get("session_id") or "").strip()
        if not session_id:
            raise ValueError("Missing session_id.")
        codex_home = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
        explicit = Path(hook_input["transcript_path"]) if hook_input.get("transcript_path") else None
        transcript = locate_transcript(codex_home, session_id, explicit)
        result = archive(args.project_root, session_id, transcript, codex_home, str(hook_input.get("last_assistant_message") or ""))
        if result["status"] == "healthy":
            respond("会话归档已落盘：" + result["targetFile"])
        else:
            respond("会话归档未确认：" + result["error"])
    except Exception as error:
        respond("会话归档未确认：" + str(error))


if __name__ == "__main__":
    main()

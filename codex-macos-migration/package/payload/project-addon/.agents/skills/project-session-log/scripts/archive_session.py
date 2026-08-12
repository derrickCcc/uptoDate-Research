#!/usr/bin/env python3
"""Archive visible Codex messages into a project-local Markdown timeline."""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path


INJECTED_PREFIXES = ("<environment_context>", "<permissions instructions>", "# AGENTS.md instructions")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--project-root", required=True, type=Path)
    parser.add_argument("--session-id", required=True)
    parser.add_argument("--transcript-path", type=Path)
    parser.add_argument("--codex-home", type=Path, default=Path(os.environ.get("CODEX_HOME", Path.home() / ".codex")))
    parser.add_argument("--last-assistant-message", default="")
    return parser.parse_args()


def read_jsonl(path: Path) -> list[dict]:
    rows = []
    for line in path.read_text(encoding="utf-8-sig", errors="replace").splitlines():
        try:
            value = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(value, dict):
            rows.append(value)
    return rows


def content_text(content: object) -> str:
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return ""
    pieces = []
    for item in content:
        if isinstance(item, dict) and isinstance(item.get("text"), str):
            pieces.append(item["text"])
    return "\n".join(pieces).strip()


def is_visible_user_text(text: str) -> bool:
    stripped = text.lstrip()
    return bool(stripped) and not any(stripped.startswith(prefix) for prefix in INJECTED_PREFIXES)


def load_title(codex_home: Path, session_id: str, messages: list[tuple[str, str]]) -> str:
    index = codex_home / "session_index.jsonl"
    if index.is_file():
        for row in read_jsonl(index):
            if str(row.get("id") or row.get("session_id") or "") == session_id and row.get("title"):
                return str(row["title"]).strip()
    first_user = next((text for role, text in messages if role == "user"), "untitled-session")
    return first_user.splitlines()[0].strip()[:80] or "untitled-session"


def safe_name(title: str) -> str:
    value = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", title).strip(" .")
    return value[:120] or "untitled-session"


def locate_transcript(codex_home: Path, session_id: str, explicit: Path | None) -> Path:
    if explicit and explicit.is_file():
        return explicit.resolve()
    sessions = codex_home / "sessions"
    for path in sessions.rglob("*.jsonl") if sessions.is_dir() else []:
        if session_id in path.name or any(str(row.get("payload", {}).get("id", "")) == session_id for row in read_jsonl(path) if row.get("type") == "session_meta"):
            return path.resolve()
    raise FileNotFoundError(f"找不到会话记录：{session_id}")


def parse_transcript(path: Path) -> tuple[dict, list[tuple[str, str]]]:
    meta: dict = {}
    messages: list[tuple[str, str]] = []
    for row in read_jsonl(path):
        if row.get("type") == "session_meta" and isinstance(row.get("payload"), dict):
            meta = row["payload"]
            continue
        payload = row.get("payload")
        if row.get("type") != "response_item" or not isinstance(payload, dict) or payload.get("type") != "message":
            continue
        role = payload.get("role")
        text = content_text(payload.get("content"))
        if role not in {"user", "assistant"} or not text:
            continue
        if role == "user" and not is_visible_user_text(text):
            continue
        messages.append((role, text))
    if not meta or not messages:
        raise ValueError("会话记录缺少元数据或可见消息。")
    return meta, messages


def existing_target(records: Path, session_id: str) -> Path | None:
    marker = f"- Session ID: {session_id}"
    for path in records.glob("*.md") if records.is_dir() else []:
        if marker in path.read_text(encoding="utf-8", errors="ignore"):
            return path
    return None


def render_markdown(title: str, session_id: str, meta: dict, messages: list[tuple[str, str]]) -> str:
    lines = [f"# {title}", "", "## Session Info", f"- Session ID: {session_id}", f"- Created At: {meta.get('timestamp') or 'Not Recorded'}", f"- Updated At: {datetime.now(timezone.utc).isoformat()}", f"- Working Directory: {meta.get('cwd') or 'Not Recorded'}", "", "## Transcript", ""]
    for number, (role, text) in enumerate(messages, 1):
        lines.extend([f"### Turn {number} - {'You' if role == 'user' else 'Codex'}", "", text.rstrip(), ""])
    return "\n".join(lines).rstrip() + "\n"


def rebuild_timeline(records_root: Path) -> None:
    sessions = records_root / "sessions"
    entries = []
    for path in sorted(sessions.glob("*.md")):
        text = path.read_text(encoding="utf-8", errors="replace")
        title = text.splitlines()[0].removeprefix("# ").strip() if text else path.stem
        created = re.search(r"(?m)^- Created At: (.+)$", text)
        session_id = re.search(r"(?m)^- Session ID: (.+)$", text)
        entries.append((created.group(1) if created else "", title, path.name, session_id.group(1) if session_id else "unknown"))
    lines = ["# 项目会话时间线", "", "> 原文记录位于 `sessions/`；本页按会话创建时间排列。", ""]
    for created, title, filename, session_id in sorted(entries):
        lines.append(f"- [{title}](sessions/{filename.replace(' ', '%20')}) | {created or 'Not Recorded'} | 会话标识：{session_id}")
    (records_root / "README.md").write_text("\n".join(lines).rstrip() + "\n", encoding="utf-8", newline="\n")


def archive(project_root: Path, session_id: str, transcript: Path, codex_home: Path, last_message: str) -> dict:
    meta, messages = parse_transcript(transcript)
    title = load_title(codex_home, session_id, messages)
    records_root = project_root.resolve() / "session-records"
    sessions = records_root / "sessions"
    sessions.mkdir(parents=True, exist_ok=True)
    target = existing_target(sessions, session_id) or sessions / f"{safe_name(title)}.md"
    target.write_text(render_markdown(title, session_id, meta, messages), encoding="utf-8", newline="\n")
    rebuild_timeline(records_root)
    verified = not last_message or last_message in target.read_text(encoding="utf-8")
    return {"status": "healthy" if verified else "unverified", "messageVerified": verified, "targetFile": str(target), "error": "" if verified else "最后一条助手消息未出现在归档中。"}


def main() -> None:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    args = parse_args()
    transcript = locate_transcript(args.codex_home, args.session_id, args.transcript_path)
    result = archive(args.project_root, args.session_id, transcript, args.codex_home, args.last_assistant_message)
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()

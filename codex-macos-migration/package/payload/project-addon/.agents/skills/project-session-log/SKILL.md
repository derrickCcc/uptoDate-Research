---
name: project-session-log
description: Use when recording, reviewing, or rebuilding the chronological conversation history for this project, especially when documenting an AI-assisted research process.
---

# Project Session Log

Keep the project research process traceable by rebuilding records from Codex JSONL transcripts.

Run after an important interaction or when rebuilding the archive manually:

```bash
python3 .agents/skills/project-session-log/scripts/archive_session.py \
  --project-root "$PWD" \
  --session-id "<session-id>"
```

The project's `.codex/hooks.json` runs `stop_session_archive_hook.py` after each main-thread assistant turn. It stores visible user and assistant messages in `session-records/sessions/`, updates `session-records/README.md`, and returns a visible `systemMessage`.

Treat these states literally:

- `已落盘`: the project archive was written and verified;
- `未确认`: no trustworthy archive was produced.

The hook never returns a continuation decision. If Codex reports it as untrusted or skipped, review it in Hook management before claiming per-turn confirmation.

Use the Codex task title as the archive basename. Keep the session ID inside `Session Info`. Preserve visible messages exactly; exclude injected instructions, tool calls, command output, reasoning, and internal events.

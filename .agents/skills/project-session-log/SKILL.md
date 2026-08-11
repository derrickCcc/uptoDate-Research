---
name: project-session-log
description: Use when recording, reviewing, or rebuilding the chronological conversation history for this project, especially when documenting an AI-assisted research process.
---

# Project Session Log

Keep the project research process traceable by rebuilding records from this project's raw `session-records`.

Run after an important interaction and before finishing a session:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .agents/skills/project-session-log/scripts/build-session-log.ps1 `
  -ProjectRoot (Get-Location).Path
```

Read `.project-session/log/timeline.md` when reviewing the research path. Read the linked files in `.project-session/log/sessions/` for the original visible user and assistant messages.

Treat source records as the primary evidence. Do not delete, paraphrase, or merge their original messages. The generated research index may identify goals, decisions, uncertainties, corrections, and next questions, but it must not present a model inference as a recorded fact.

The source archive does not contain tool calls, command output, or internal events. State that limit rather than reconstructing missing activity. A newly finished conversation may appear in `session-records` only after the archive service writes it; run the script again after that happens.

## Per-turn archive confirmation

This project also contains `.codex/hooks.json`. Its `Stop` Hook runs after each main-thread assistant turn and calls:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .agents/skills/project-session-log/scripts/stop-session-archive-hook.ps1
```

The hook writes a title-based archive inside this project's `session-records`, verifies the file, rebuilds the chronological timeline, and returns a visible `systemMessage`. Treat these states literally:

- `已落盘`: the project archive exists and was written successfully;
- `已落盘（全局同步异常）`: the project copy exists, but the optional global synchronizer failed;
- `已落盘（时间线更新异常）`: the project copy exists, but the derived timeline could not be rebuilt;
- `未确认`: no trustworthy project archive was found.

The hook must never return a continuation decision. If Codex reports the hook as untrusted or skipped, do not claim per-turn confirmation; review it in the Hook management UI first.

## Archive naming and routing

Use the Codex task title, sanitized for Windows filenames, as the archive basename. Resolve collisions with numeric suffixes such as `(2)`; never expose a session ID in the basename. Keep the session ID in `Session Info` for traceability. Project membership comes from the active project layer, not only the raw transcript `cwd`.

Keep only visible user messages and visible assistant outputs. Exclude injected project instructions, environment blocks, goal state, tool calls, command output, reasoning, and other internal events. Store the native session creation time as `Created At`; order the timeline by that field, falling back to `Updated At` only for older archives.

Apply the same title-based naming to generated files in `.project-session/log/sessions/` and their timeline links. When migrating older ID-named generated copies, preserve them under `.project-session/legacy-imports/` with a recognizable title instead of deleting them.

---
name: project-session-context
description: Use when starting a new conversation in this project, when a request may depend on earlier project discussions, or when recovering research context from project session archives.
---

# Project Session Context

Before producing a substantive response, collect context only from this project's existing `session-records`.

1. Run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .agents/skills/project-session-context/scripts/collect-session-context.ps1 `
  -ProjectRoot (Get-Location).Path `
  -Prompt '<current user prompt>'
```

2. Read `.project-session/context/current-context.md`. The script returns bounded message-level excerpts and their adjacent question or answer, not entire matching sessions.
3. Synthesize the selected excerpts into historical facts, relevance to the current prompt, conflicts or uncertainty, and open questions before answering. Keep that synthesis separate from current inferences.
4. Review the compact all-session index semantically. If a title is clearly relevant but keyword extraction missed it, open only that project-local source archive and extract the needed messages.
5. Cite the project-local source path when history materially affects the answer. If there is no relevant history, continue without inventing context.

Do not scan any path outside the current project. Do not treat the generated index as a substitute for the raw source files. The script performs deterministic candidate selection; the current agent remains responsible for semantic relevance and synthesis.

At the start of a project session, inspect the latest `Stop` Hook status if it is available. A hook failure or an untrusted hook is a degraded archive state, not proof that no history exists. Use only project-local `session-records` after that check.

Create the tracking documents for this phase using a lean, token-efficient 3-file structure in `Documentation/` so coding agents only ingest the active step on each turn.

Create these three files:

1. `Documentation/ROADMAP.md` (Future Queue)
   - One short header with the Phase name and high-level exit criteria (5 lines max).
   - List all planned tracks and steps as concise checkboxes (1-2 lines per step: ID, name, and 1-sentence goal).
   - Do NOT include background essays, resolved design debates, or baseline tables.

2. `Documentation/ACTIVE.md` (Current Step Only - keep under 80 lines)
   - Populate this with ONLY the very first step we should execute.
   - Include only these sections:
     - Goal (1 sentence definition of done)
     - Constraints (bulleted non-negotiable rules for this step)
     - Scope (exact file paths to read or modify)
     - Tasks (concrete checklist)
     - Verification (exact build/test commands to run)
     - Current State / Blockers (2 lines max)

3. `Documentation/Archived/Roadmap_Phase<N>_Log.md` (Append-Only History)
   - Initialize with a title and a 1-line note that completed steps are appended here as 2-3 line summaries (step ID, commit hash, key metric/result).

Strict formatting rules for all three files:
- Pure ASCII only.
- Never paste raw terminal logs, full reports, or multi-paragraph narratives. Summarize metrics in 1-3 lines.
- Keep `ACTIVE.md` strictly scoped to one step at a time. When a step finishes, its summary moves to the Archive file and `ACTIVE.md` is replaced with the next item from `ROADMAP.md`.
